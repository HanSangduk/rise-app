// 서버 일시 장애 복원력(P80) — 재시도 판정 · 요청 멱등 키 · 복구 감지.
//
// 2026-11-21 GCP 결제가 꺼져 Cloud Run이 모든 요청에 503(HTML)을 돌려줬다. 그때 어드민은
// 그 503을 "전달 경로 고장(transport) — 재시도 금지"로 읽어 자동 재시도도, 복구 뒤 자동
// 재조회도 하지 않았다(탭을 다시 눌러야만 살아났다). 이 파일이 그 판정을 한곳에 모은다.
//
// **순수 로직만 둔다** — React·firebase·import.meta를 import하지 않는다. 그래서
// `admin/tests/resilience.test.ts`가 브라우저·번들러 없이 node로 직접 돈다(어드민엔 시험
// 러너가 없다). ApiError를 instanceof로 보지 않고 모양(status·transport·code)으로 본다.

/** 서버가 싣는 기계 판독 code(계약 v2.40, P80) — util.go·idempotency.go와 글자 단위로 같아야 한다. */
export const IDEMPOTENCY_IN_PROGRESS_CODE = "idempotency_in_progress";
export const TEMPORARILY_UNAVAILABLE_CODE = "temporarily_unavailable";

interface ErrorShape {
  status?: unknown;
  transport?: unknown;
  code?: unknown;
  upstreamDown?: unknown;
}

function shape(e: unknown): ErrorShape | null {
  return e && typeof e === "object" ? (e as ErrorShape) : null;
}

/**
 * 다시 시도하면 결과가 달라질 수 있는 실패인가 — 서버·연결이 **잠깐** 흔들린 경우만 참이다.
 *
 * - status 0: HTTP 응답을 못 받았다(오프라인·DNS·연결 끊김).
 * - 502/503/504: 상류(Cloud Run)가 응답하지 못했다 — 인스턴스 없음·기동 중·시간 초과.
 * - code temporarily_unavailable / idempotency_in_progress: 서버가 "잠시 뒤"라고 명시했다.
 *
 * transport(전달 경로 고장 — Hosting 리라이트 유실·SPA 폴백이 /api를 삼킴)는 **거짓**이다.
 * 배포를 고치기 전까지 결정적으로 실패하므로 재시도는 진단만 늦춘다(api.ts ApiError 주석).
 */
export function isTransientError(e: unknown): boolean {
  const s = shape(e);
  if (!s) return false;
  if (s.transport === true) return false;
  if (s.code === TEMPORARILY_UNAVAILABLE_CODE || s.code === IDEMPOTENCY_IN_PROGRESS_CODE) return true;
  return s.status === 0 || s.status === 502 || s.status === 503 || s.status === 504;
}

/**
 * 조회(query) 재시도 술어 — 종전 main.tsx 술어와 **같은 규칙**을 옮겨 왔다(시험하려고).
 * 4xx·transport는 재시도해도 같다. 그 밖(5xx·status 0·예기치 못한 예외)은 3회까지.
 */
export function shouldRetryQuery(failureCount: number, e: unknown): boolean {
  const s = shape(e);
  if (s && typeof s.status === "number") {
    if (s.transport === true) return false;
    if (s.status >= 400 && s.status < 500) return false;
  }
  return failureCount < 3;
}

/**
 * 변경(mutation) 재시도 술어 — **서버가 받지 않았거나 중복을 막아 주는 것이 확실할 때만** 참.
 *
 * 결제 기록·패스 발급·회원 등록은 비멱등이라, 응답만 잃은 요청을 다시 보내면 이중 기록이 된다.
 * 그래서 status 0(오프라인 — 요청이 서버에 닿았는지 모른다)은 자동 재시도하지 않는다.
 * 대신 대표가 같은 내용을 다시 누르면 같은 Idempotency-Key가 실려(IdempotencyRegistry) 서버가
 * 저장된 응답을 돌려준다.
 *
 * - upstreamDown(Hosting·GFE가 낸 HTML 502/503/504): 컨테이너가 응답을 만들지 못했다.
 *   새 서버(v2.40)는 같은 키를 저장해 두므로 처리 도중 죽었더라도 재시도가 이중 실행되지 않는다.
 *   구서버는 키를 무시한다 — 그래서 deploy-hosting.sh가 **백엔드가 키를 지원하는지 먼저 확인**한다.
 * - idempotency_in_progress: 같은 키의 첫 요청이 아직 처리 중 — 다시 물으면 그 결과를 돌려받는다.
 *
 * **JSON 503 temporarily_unavailable은 재시도하지 않는다**(P80 반박 검토 HIGH). 그 응답은 핸들러가
 * **실행된 뒤** 저장소 일시 오류로 끝났다는 뜻이고, 다중 쓰기 핸들러는 일부를 이미 커밋했을 수 있다
 * (CreateRecurring: 규칙 저장 → 정책 읽기 실패 → 503). 서버는 2xx만 저장하고 실패는 키를 풀어 주므로,
 * 같은 키로 자동 재시도하면 **다시 실행**돼 규칙이 두 개가 된다(재현됨). 사람이 화면을 보고 판단한다.
 */
export function shouldRetryMutation(failureCount: number, e: unknown): boolean {
  if (failureCount >= 3) return false;
  const s = shape(e);
  if (!s) return false;
  if (s.code === IDEMPOTENCY_IN_PROGRESS_CODE) return true;
  return s.upstreamDown === true;
}

/** 재시도 간격 — 1s·2s·4s… 8s 상한(종전 main.tsx retryDelay와 같다). */
export function retryDelayMs(attempt: number): number {
  return Math.min(1_000 * 2 ** attempt, 8_000);
}

// ── 요청 멱등 키 ─────────────────────────────────────────────────────────────

/** 같은 내용을 다시 보낼 때 같은 키를 쓰는 창 — 서버 보관(24h)보다 훨씬 짧게 잡는다. */
export const IDEMPOTENCY_REUSE_MS = 10 * 60_000;

function defaultKey(): string {
  return globalThis.crypto.randomUUID().replace(/-/g, "");
}

/**
 * 사용자 의도 하나 = 키 하나.
 *
 * 응답을 못 받은 요청(일시 장애)의 지문(method·path·body)을 10분 동안 기억해, 대표가 **같은
 * 내용을 다시 누르면 같은 키**를 싣는다 → 첫 요청이 사실 처리됐다면 서버가 그 응답을 그대로
 * 돌려주고(Idempotent-Replayed), 처리되지 않았다면 이번에 처리한다. 성공했거나 서버가 확정적으로
 * 거절(4xx)했으면 잊는다 — 그 뒤 같은 내용을 또 누르는 것은 **의도된 새 요청**이다.
 */
export class IdempotencyRegistry {
  private readonly entries = new Map<string, { key: string; at: number }>();
  private readonly now: () => number;
  private readonly newKey: () => string;
  private readonly reuseMs: number;

  constructor(opts: { now?: () => number; newKey?: () => string; reuseMs?: number } = {}) {
    this.now = opts.now ?? (() => Date.now());
    this.newKey = opts.newKey ?? defaultKey;
    this.reuseMs = opts.reuseMs ?? IDEMPOTENCY_REUSE_MS;
  }

  /** 이 지문에 쓸 키 — 최근 일시 장애로 기억된 키가 있으면 그것, 없으면 새 키. */
  keyFor(fingerprint: string | null): string {
    this.prune();
    if (fingerprint) {
      const hit = this.entries.get(fingerprint);
      if (hit) return hit.key;
    }
    return this.newKey();
  }

  /**
   * 최종 결과를 알린다. transient=true면 기억(다시 누를 때 재사용), 아니면 잊는다.
   *
   * succeeded=true(변경 요청 성공)면 **기억 전부를 비운다**(P80 반박 검토 A→B→A): 응답을 잃은 예약 A가
   * 사실 처리됐고 → 대표가 그걸 취소(B)한 뒤 → 같은 슬롯을 다시 예약(A)하면, 기억된 옛 키가 실려 서버가
   * 옛 성공을 재생한다 — 예약은 없는데 화면은 "됐다"고 말한다. 다른 변경이 성공했다는 건 사용자가 다음
   * 일로 넘어갔다는 뜻이라, 재클릭 중복 방지(바로 다시 누르기)의 목적과도 맞는다.
   */
  settle(fingerprint: string | null, key: string, transient: boolean, succeeded = false): void {
    if (succeeded) {
      this.entries.clear();
      return;
    }
    if (!fingerprint) return;
    if (transient) this.entries.set(fingerprint, { key, at: this.now() });
    else this.entries.delete(fingerprint);
  }

  /** 시험용 — 기억 중인 지문 수. */
  get size(): number {
    this.prune();
    return this.entries.size;
  }

  private prune(): void {
    const t = this.now();
    for (const [fp, v] of this.entries) {
      if (t - v.at >= this.reuseMs) this.entries.delete(fp);
    }
  }
}

/**
 * 요청 지문 — method·path·body의 SHA-256(hex). 본문이 문자열이 아니거나(파일 등) 해시 API가
 * 없으면(비보안 컨텍스트) null → 그 요청은 매번 새 키(재사용 없음 = 종전과 같은 안전도).
 * 원문 대신 해시를 기억하는 이유: 프로필 사진(base64 수 MB)을 10분씩 메모리에 붙들지 않는다.
 */
export async function requestFingerprint(method: string, path: string, body: unknown): Promise<string | null> {
  if (body !== undefined && body !== null && typeof body !== "string") return null;
  const subtle = globalThis.crypto?.subtle;
  if (!subtle) return null;
  try {
    const data = new TextEncoder().encode(`${method.toUpperCase()} ${path}\n${body ?? ""}`);
    const digest = await subtle.digest("SHA-256", data);
    return Array.from(new Uint8Array(digest), (b) => b.toString(16).padStart(2, "0")).join("");
  } catch {
    return null;
  }
}

// ── 복구 감지 ────────────────────────────────────────────────────────────────

export interface RecoveryState {
  /** 지금 일시 장애를 겪고 있다고 보는가 — 배너가 이 값을 본다. */
  outage: boolean;
  /** 장애 → 복구가 일어날 때마다 +1. */
  epoch: number;
}

export interface RecoveryWatcher {
  reportOutage(): void;
  reportSuccess(): void;
  probeNow(): void;
  getState(): RecoveryState;
  subscribe(listener: () => void): () => void;
  dispose(): void;
}

/** 탐침 간격 — 3s·6s·12s·24s, 그 뒤 30s마다. 서버가 돌아오면 길어야 30초 안에 화면이 살아난다. */
export const PROBE_DELAYS_MS = [3_000, 6_000, 12_000, 24_000];
export const PROBE_CAP_MS = 30_000;
/** 복구 직후 이 안에 또 장애면 "깜빡임"으로 본다. */
export const FLAP_WINDOW_MS = 60_000;
/** 깜빡일 때 탐침 간격 상한. */
export const FLAP_CAP_MS = 5 * 60_000;
export const PROBE_JITTER = 0.2;

/**
 * 장애를 본 순간부터 /health를 두드리다가, 살아나면 onRecovered(실패한 조회 재실행)를 한 번 부른다.
 *
 * 탐침은 **장애 중에만** 돈다(평소엔 요청 0). 어느 요청이든 성공하면(reportSuccess) 그것도
 * 복구 신호로 친다 — 탐침을 기다릴 이유가 없다. 동시에 두 탐침이 뜨지 않게 한 줄로 세운다.
 */
export function createRecoveryWatcher(opts: {
  probe: () => Promise<boolean>;
  onRecovered: () => void;
  delaysMs?: number[];
  capMs?: number;
  setTimer?: (fn: () => void, ms: number) => unknown;
  clearTimer?: (handle: unknown) => void;
  /** 0~1 난수 — 시험은 0.5(지터 0)를 넣는다. */
  random?: () => number;
  now?: () => number;
}): RecoveryWatcher {
  const delays = opts.delaysMs ?? PROBE_DELAYS_MS;
  const cap = opts.capMs ?? PROBE_CAP_MS;
  const random = opts.random ?? Math.random;
  const now = opts.now ?? (() => Date.now());
  const setTimer = opts.setTimer ?? ((fn, ms) => setTimeout(fn, ms));
  const clearTimer = opts.clearTimer ?? ((h) => clearTimeout(h as ReturnType<typeof setTimeout>));

  let state: RecoveryState = { outage: false, epoch: 0 };
  const listeners = new Set<() => void>();
  let timer: unknown = null;
  let attempt = 0;
  let probing = false;
  let disposed = false;
  // 깜빡임(P80 반박 검토): /health는 200인데 특정 호출만 계속 일시 실패하면 "장애 → 3초 뒤 복구 →
  // 재조회 → 실패"가 끝없이 돈다. 복구 직후 60초 안에 또 장애면 flaps를 올려 첫 탐침부터 2^flaps배로
  // 늦춘다(5분 상한). 1분 넘게 버티면 0으로 돌아간다.
  let flaps = 0;
  let lastRecoveredAt = Number.NEGATIVE_INFINITY;

  const emit = () => listeners.forEach((l) => l());
  const set = (next: RecoveryState) => {
    state = next;
    emit();
  };
  const cancelTimer = () => {
    if (timer !== null) clearTimer(timer);
    timer = null;
  };
  const schedule = () => {
    cancelTimer();
    if (disposed || !state.outage) return;
    const base = attempt < delays.length ? delays[attempt] : cap;
    const backed = flaps > 0 ? Math.min(base * 2 ** flaps, FLAP_CAP_MS) : base;
    // ±20% 지터 — 서버가 돌아오는 순간 모든 탭이 같은 박자로 재조회하지 않게.
    const ms = Math.round(backed * (1 - PROBE_JITTER + random() * 2 * PROBE_JITTER));
    attempt += 1;
    timer = setTimer(() => {
      timer = null;
      void runProbe();
    }, ms);
  };
  const recovered = () => {
    if (!state.outage) return;
    cancelTimer();
    attempt = 0;
    lastRecoveredAt = now();
    set({ outage: false, epoch: state.epoch + 1 });
    opts.onRecovered();
  };
  const runProbe = async () => {
    if (disposed || !state.outage || probing) return;
    probing = true;
    let ok = false;
    try {
      ok = await opts.probe();
    } catch {
      ok = false;
    } finally {
      probing = false;
    }
    if (ok) recovered();
    else schedule();
  };

  return {
    reportOutage() {
      if (disposed || state.outage) return;
      attempt = 0;
      flaps = now() - lastRecoveredAt < FLAP_WINDOW_MS ? flaps + 1 : 0;
      set({ outage: true, epoch: state.epoch });
      schedule();
    },
    reportSuccess() {
      recovered();
    },
    probeNow() {
      if (!state.outage) return;
      cancelTimer();
      void runProbe();
    },
    getState: () => state,
    subscribe(listener) {
      listeners.add(listener);
      return () => listeners.delete(listener);
    },
    dispose() {
      disposed = true;
      cancelTimer();
      listeners.clear();
    },
  };
}
