// P80 — 서버 일시 장애 복원력 순수 로직 시험. 어드민엔 시험 러너가 없어 node 내장 러너로 돈다:
//   cd admin && node --experimental-strip-types --test tests/   (node 23.6+는 플래그 없이도 된다)
// src/lib/resilience.ts는 import가 0개라 브라우저·번들러 없이 그대로 읽힌다.
import { test } from "node:test";
import assert from "node:assert/strict";
import {
  IdempotencyRegistry,
  createRecoveryWatcher,
  isTransientError,
  requestFingerprint,
  retryDelayMs,
  shouldRetryMutation,
  shouldRetryQuery,
} from "../src/lib/resilience.ts";

const err = (status: number, extra: Record<string, unknown> = {}) => ({ status, transport: false, code: "", ...extra });

test("isTransientError — 잠깐 흔들린 실패만 참", () => {
  for (const s of [0, 502, 503, 504]) assert.equal(isTransientError(err(s)), true, `status ${s}`);
  for (const s of [400, 401, 403, 404, 409, 422, 500]) assert.equal(isTransientError(err(s)), false, `status ${s}`);
  assert.equal(isTransientError(err(503, { code: "temporarily_unavailable" })), true);
  assert.equal(isTransientError(err(409, { code: "idempotency_in_progress" })), true);
  // 전달 경로 고장(리라이트 유실)은 status가 502여도 재시도해 봐야 같다.
  assert.equal(isTransientError(err(502, { transport: true })), false);
  assert.equal(isTransientError(new Error("x")), false);
  assert.equal(isTransientError(null), false);
});

test("shouldRetryQuery — 종전 규칙 보존(4xx·transport 금지, 그 밖 3회)", () => {
  assert.equal(shouldRetryQuery(0, err(503)), true);
  assert.equal(shouldRetryQuery(2, err(0)), true);
  assert.equal(shouldRetryQuery(3, err(503)), false);
  assert.equal(shouldRetryQuery(0, err(404)), false);
  assert.equal(shouldRetryQuery(0, err(502, { transport: true })), false);
  assert.equal(shouldRetryQuery(0, new TypeError("boom")), true);
});

test("shouldRetryMutation — 서버가 받지 않았거나 중복을 막는 게 확실할 때만", () => {
  // 오프라인(status 0): 요청이 서버에 닿았는지 모른다 → 자동 재시도 금지(이중 결제 방지).
  assert.equal(shouldRetryMutation(0, err(0)), false);
  // 구서버도 낼 수 있는 JSON 5xx도 금지.
  assert.equal(shouldRetryMutation(0, err(500)), false);
  assert.equal(shouldRetryMutation(0, err(503)), false);
  // 상류 다운(HTML 502/503/504)과 새 서버의 일시 장애 code는 허용.
  assert.equal(shouldRetryMutation(0, err(503, { upstreamDown: true })), true);
  assert.equal(shouldRetryMutation(2, err(409, { code: "idempotency_in_progress" })), true);
  // 서버 JSON 503 temporarily_unavailable = 핸들러가 실행된 뒤 실패(일부 커밋 가능) → 자동 재시도 금지.
  // (반박 검토 재현: CreateRecurring 503 → 같은 키 재시도 200 → 규칙 2개)
  assert.equal(shouldRetryMutation(0, err(503, { code: "temporarily_unavailable" })), false);
  assert.equal(shouldRetryMutation(3, err(503, { upstreamDown: true })), false);
  assert.equal(shouldRetryMutation(0, err(409)), false);
});

test("retryDelayMs — 1s·2s·4s·8s 상한", () => {
  assert.deepEqual([0, 1, 2, 3, 4].map(retryDelayMs), [1_000, 2_000, 4_000, 8_000, 8_000]);
});

test("IdempotencyRegistry — 일시 장애 뒤 같은 내용은 같은 키, 성공·확정 거절 뒤엔 새 키", () => {
  let t = 0;
  let n = 0;
  const reg = new IdempotencyRegistry({ now: () => t, newKey: () => `k${++n}` });
  const k1 = reg.keyFor("fp");
  assert.equal(k1, "k1");
  reg.settle("fp", k1, true); // 응답 못 받음
  assert.equal(reg.keyFor("fp"), "k1", "다시 누르면 같은 키");
  assert.equal(reg.keyFor("other"), "k2", "다른 내용은 다른 키");
  reg.settle("fp", "k1", false); // 이번엔 성공
  assert.equal(reg.keyFor("fp"), "k3", "성공 뒤 같은 내용은 의도된 새 요청");
  reg.settle("fp", "k3", true);
  t += 10 * 60_000; // 재사용 창이 지나면
  assert.equal(reg.keyFor("fp"), "k4");
  assert.equal(reg.size, 0);
  // 지문이 없으면(파일 본문 등) 기억하지 않는다.
  reg.settle(null, "k5", true);
  assert.equal(reg.size, 0);
});

test("requestFingerprint — 같은 요청은 같은 지문, 하나라도 다르면 다른 지문", async () => {
  const a = await requestFingerprint("POST", "/v1/payments", '{"amount":1}');
  assert.match(a ?? "", /^[0-9a-f]{64}$/);
  assert.equal(await requestFingerprint("post", "/v1/payments", '{"amount":1}'), a);
  assert.notEqual(await requestFingerprint("POST", "/v1/payments", '{"amount":2}'), a);
  assert.notEqual(await requestFingerprint("POST", "/v1/passes", '{"amount":1}'), a);
  assert.notEqual(await requestFingerprint("DELETE", "/v1/payments", '{"amount":1}'), a);
  assert.equal(await requestFingerprint("POST", "/v1/x", new Uint8Array([1])), null);
});

// 가짜 타이머 — 예약된 콜백을 손으로 돌린다.
function fakeTimers() {
  const q: { fn: () => void; ms: number; id: number }[] = [];
  let id = 0;
  return {
    q,
    setTimer: (fn: () => void, ms: number) => {
      q.push({ fn, ms, id: ++id });
      return id;
    },
    clearTimer: (h: unknown) => {
      const i = q.findIndex((x) => x.id === h);
      if (i >= 0) q.splice(i, 1);
    },
    async fire() {
      const next = q.shift();
      assert.ok(next, "예약된 탐침이 있어야 한다");
      next.fn();
      await new Promise((r) => setImmediate(r));
      return next.ms;
    },
  };
}

test("복구 감지 — 장애 중에만 탐침, 살아나면 실패 조회를 한 번 다시 부른다", async () => {
  const timers = fakeTimers();
  const answers = [false, false, true];
  let probes = 0;
  let recovered = 0;
  const w = createRecoveryWatcher({
    probe: async () => {
      probes += 1;
      return answers.shift() ?? true;
    },
    onRecovered: () => {
      recovered += 1;
    },
    setTimer: timers.setTimer,
    clearTimer: timers.clearTimer,
    random: () => 0.5,
  });
  assert.equal(timers.q.length, 0, "평소엔 탐침 0");
  w.reportSuccess(); // 장애가 아닐 때의 성공은 아무 일도 안 한다
  assert.deepEqual(w.getState(), { outage: false, epoch: 0 });
  assert.equal(recovered, 0);

  let notified = 0;
  w.subscribe(() => (notified += 1));
  w.reportOutage();
  w.reportOutage(); // 중복 보고는 탐침을 겹쳐 세우지 않는다
  assert.equal(w.getState().outage, true);
  assert.equal(timers.q.length, 1);

  assert.equal(await timers.fire(), 3_000);
  assert.equal(await timers.fire(), 6_000);
  assert.equal(await timers.fire(), 12_000);
  assert.equal(probes, 3);
  assert.deepEqual(w.getState(), { outage: false, epoch: 1 });
  assert.equal(recovered, 1);
  assert.equal(timers.q.length, 0, "복구 뒤 탐침 중단");
  assert.ok(notified >= 2, "배너가 켜짐·꺼짐을 듣는다");
  w.dispose();
});

test("복구 감지 — 다른 요청의 성공도 복구 신호, 간격은 30초에서 멈춘다, probeNow는 즉시", async () => {
  const timers = fakeTimers();
  let recovered = 0;
  let probes = 0;
  const w = createRecoveryWatcher({
    probe: async () => {
      probes += 1;
      return false;
    },
    onRecovered: () => (recovered += 1),
    setTimer: timers.setTimer,
    clearTimer: timers.clearTimer,
    random: () => 0.5,
  });
  w.reportOutage();
  const waits = [];
  for (let i = 0; i < 6; i++) waits.push(await timers.fire());
  assert.deepEqual(waits, [3_000, 6_000, 12_000, 24_000, 30_000, 30_000]);

  w.probeNow(); // 탭 복귀·online 이벤트
  await new Promise((r) => setImmediate(r));
  assert.equal(probes, 7);
  assert.equal(timers.q.length, 1, "실패한 즉시 탐침 뒤에도 다음 탐침이 예약된다");

  w.reportSuccess();
  assert.deepEqual(w.getState(), { outage: false, epoch: 1 });
  assert.equal(recovered, 1);
  assert.equal(timers.q.length, 0);
  w.probeNow(); // 장애가 아닐 땐 아무것도 안 한다
  await new Promise((r) => setImmediate(r));
  assert.equal(probes, 7);
  w.dispose();
});

test("IdempotencyRegistry — 다른 변경이 성공하면 기억을 비운다(A→B→A 옛 성공 재생 방지)", () => {
  let n = 0;
  const reg = new IdempotencyRegistry({ newKey: () => `k${++n}` });
  const k1 = reg.keyFor("POST booking X");
  reg.settle("POST booking X", k1, true); // 응답 잃음(사실은 처리됨)
  reg.settle("DELETE booking", "kd", false, true); // 취소 성공
  assert.equal(reg.keyFor("POST booking X"), "k2", "같은 슬롯 재예약은 새 키 — 옛 성공을 재생하지 않는다");
});

test("복구 감지 — 복구 직후 1분 안에 또 장애면 탐침을 2배씩 늦추고(5분 상한), 1분 넘게 버티면 되돌린다", async () => {
  const timers = fakeTimers();
  let t = 0;
  let healthy = true;
  const w = createRecoveryWatcher({
    probe: async () => healthy,
    onRecovered: () => {},
    setTimer: timers.setTimer,
    clearTimer: timers.clearTimer,
    random: () => 0.5,
    now: () => t,
  });
  const firstWaitAfterOutage = async () => {
    w.reportOutage();
    const ms = await timers.fire(); // 이 탐침이 성공해 복구된다
    return ms;
  };
  assert.equal(await firstWaitAfterOutage(), 3_000);
  t += 10_000; // 복구 10초 뒤 또 장애 — 깜빡임
  assert.equal(await firstWaitAfterOutage(), 6_000);
  t += 10_000;
  assert.equal(await firstWaitAfterOutage(), 12_000);
  for (let i = 0; i < 10; i++) {
    t += 10_000;
    await firstWaitAfterOutage();
  }
  t += 10_000;
  assert.equal(await firstWaitAfterOutage(), 300_000, "상한 5분");
  t += 61_000; // 1분 넘게 버텼다
  assert.equal(await firstWaitAfterOutage(), 3_000, "깜빡임 해제");
  healthy = false;
  w.dispose();
});

test("복구 감지 — 탐침 간격 지터는 ±20% 안", async () => {
  for (const [r, want] of [[0, 2_400], [1, 3_600], [0.5, 3_000]] as const) {
    const timers = fakeTimers();
    const w = createRecoveryWatcher({
      probe: async () => false,
      onRecovered: () => {},
      setTimer: timers.setTimer,
      clearTimer: timers.clearTimer,
      random: () => r,
    });
    w.reportOutage();
    assert.equal(timers.q[0].ms, want, `random=${r}`);
    w.dispose();
  }
});
