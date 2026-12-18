// 법정 문서 사업자 정보 스냅샷 굽기 (P81) — deploy-hosting.sh 2-b 단계가 빌드 직후 부른다.
//
// 왜: admin/public/legal 의 법정 문서 5장은 상호·대표·보호책임자·시행일을 /api/v1/public/business 에서
// 받아 채우고, 못 받으면 초안 배너와 «(… 미정)» 자리표시자를 그대로 둔다(fail-closed).
// 2026-11-28~12-01 서버 다운 중 구글 플레이 크롤러가 계정 삭제 페이지를 JS까지 실행해 읽었는데 그 요청이
// 500이었다 — 스토어 정책 점검에 미완성 문서가 보였다. 서버 하나가 죽으면 법정 고지까지 무너져 보이는
// 구조를 끊으려고, 배포 순간의 **같은 API 응답**을 페이지 안 <script id="biz-snapshot"> 에 굽는다.
// 페이지 스크립트는 스냅샷을 먼저 그리고 라이브 응답으로 다시 그린다(라이브가 이긴다). 라이브를 못 받아
// 사본이 남으면 baked_at 날짜를 «… 기준 정보»로 밝힌다.
//
// 상태 4가지(반박 라운드 1, P81 — 어느 경우든 출력이 실제 상태를 말한다):
//   baked   API가 complete + 시행일 → 오늘 날짜로 굽는다.
//   cleared API가 «미완»(200 + complete:false 또는 시행일 없음) → 사본을 **비운다**(null). 미완인 사업자를 서버
//           다운 중에 «시행 중»으로 보이게 하면 안 된다. --no-build 재배포에 옛 사본이 남는 것도 여기서 막는다.
//   carried API를 못 읽음 → 지금 라이브 사이트 페이지의 직전 사본을 그 날짜 그대로 잇는다. 서버가 죽은 채
//           재배포(SKIP_IDEMPOTENCY_CHECK=1)할 때 새 빌드의 null 이 좋은 사본을 지우던 구멍.
//   kept/none 둘 다 못 읽음 → dist에 이미 있는 것을 그대로 두고, 사본이 있는지 없는지 그대로 말한다.
//
// 사용: node admin/scripts/bake-biz-snapshot.mjs <legal 폴더> <public/business URL> [라이브 페이지 URL]
import { readdirSync, readFileSync, realpathSync, renameSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

export const MARKER = /(<script type="application\/json" id="biz-snapshot">)([\s\S]*?)(<\/script>)/;

/** 오늘(KST) YYYY-MM-DD. */
export function todayKST(now = new Date()) {
  return now.toLocaleDateString("sv-SE", { timeZone: "Asia/Seoul" });
}

/** 페이지가 배너를 지우는 조건(complete + 시행일)이면 문자열 필드만 옮긴 스냅샷, 아니면 null. */
export function snapshotFrom(data, bakedAt) {
  if (!data || typeof data !== "object" || Array.isArray(data)) return null;
  if (data.complete !== true) return null;
  const effective = typeof data.effective_date === "string" ? data.effective_date.trim() : "";
  if (effective === "") return null;
  const out = {};
  for (const [k, v] of Object.entries(data)) if (typeof v === "string") out[k] = v;
  out.complete = true;
  if (typeof bakedAt === "string" && bakedAt !== "") out.baked_at = bakedAt;
  return out;
}

/** 계약 형태의 응답인가 — complete가 boolean이어야 «등록 상태»를 말한 것이다(아니면 «못 읽음»). */
export function isBusinessView(data) {
  return !!data && typeof data === "object" && !Array.isArray(data) && typeof data.complete === "boolean";
}

/** <script> 안에 넣어도 태그를 닫거나 HTML로 읽히지 않게 이스케이프한 JSON. */
export function serialize(snap) {
  return JSON.stringify(snap)
    .replace(/</g, "\\u003c")
    .replace(/>/g, "\\u003e")
    .replace(/&/g, "\\u0026"); // application/json 블록은 JS로 파싱되지 않아 U+2028/2029는 문제가 아니다
}

/** 표지가 있으면 그 내용을 snap(null 가능)으로 바꾼 HTML, 표지가 없으면 null. 다시 구워도 결과가 같다. */
export function bake(html, snap) {
  if (!MARKER.test(html)) return null;
  const body = snap === null ? "null" : serialize(snap);
  return html.replace(MARKER, (_m, open, _old, close) => open + body + close);
}

/** HTML 표지 안의 스냅샷을 읽는다. 쓸 만한(완결·시행일) 것만, 아니면 null. baked_at 은 그대로 둔다. */
export function readSnapshot(html) {
  const m = typeof html === "string" ? html.match(MARKER) : null;
  if (!m) return null;
  try {
    // baked_at 은 문자열 필드라 snapshotFrom 이 그대로 옮긴다 — 이은 사본은 원래 기준일을 지킨다.
    return snapshotFrom(JSON.parse(m[2]));
  } catch {
    return null;
  }
}

async function getJSON(url, fetchImpl) {
  const res = await fetchImpl(url, { headers: { "Cache-Control": "no-cache" }, signal: AbortSignal.timeout(15000) });
  if (!res.ok) throw new Error(`HTTP ${res.status}`);
  return res.json();
}

async function getText(url, fetchImpl) {
  const res = await fetchImpl(url, { headers: { "Cache-Control": "no-cache" }, signal: AbortSignal.timeout(15000) });
  if (!res.ok) throw new Error(`HTTP ${res.status}`);
  return res.text();
}

/** 굽기 한 번. 상태 객체를 돌려주고 파일을 쓴다(파일마다 임시 파일 → rename). */
export async function run({ dir, apiUrl, liveUrl = "", today = todayKST(), fetchImpl = fetch }) {
  const files = readdirSync(dir).filter((n) => n.endsWith(".html")).sort();
  const pages = files.map((f) => ({ f, p: join(dir, f), html: readFileSync(join(dir, f), "utf8") }));
  const marked = pages.filter((x) => MARKER.test(x.html));
  const missing = pages.filter((x) => !MARKER.test(x.html) && x.html.includes('id="draft-notice"')).map((x) => x.f);

  let state, snap = null, why = "";
  try {
    const data = await getJSON(apiUrl, fetchImpl);
    if (!isBusinessView(data)) throw new Error("계약 밖 응답(complete 없음)");
    snap = snapshotFrom(data, today);
    state = snap ? "baked" : "cleared";
  } catch (e) {
    why = e instanceof Error ? e.message : String(e);
    let carried = null;
    if (liveUrl) {
      try { carried = readSnapshot(await getText(liveUrl, fetchImpl)); } catch { carried = null; }
    }
    if (carried) {
      state = "carried";
      snap = carried;
    } else {
      const existing = marked.map((x) => readSnapshot(x.html)).find(Boolean) ?? null;
      state = existing ? "kept" : "none";
      snap = existing;
    }
  }

  if (state !== "kept" && state !== "none") {
    for (const x of marked) {
      const out = bake(x.html, snap);
      if (out !== null && out !== x.html) {
        writeFileSync(x.p + ".tmp", out);
        renameSync(x.p + ".tmp", x.p);
      }
    }
  }
  return { state, snap, why, pages: marked.length, missing };
}

export function describe(r) {
  const at = r.snap?.baked_at ?? "-";
  const lines = [];
  if (r.state === "baked") lines.push(`✓ 사업자 정보 스냅샷: ${r.pages}장에 구움 (기준일 ${at}, 시행일 ${r.snap.effective_date}, 상호 ${r.snap.biz_name ?? "-"})`);
  if (r.state === "cleared") lines.push(`⚠ 사업자 정보 등록이 미완이라 스냅샷을 비웠다(${r.pages}장) — 서버가 죽으면 법정 문서가 초안으로 보인다(미완이므로 맞는 동작)`);
  if (r.state === "carried") lines.push(`⚠ API를 못 읽어(${r.why}) 라이브 사이트의 직전 스냅샷을 이어 구움(${r.pages}장, 기준일 ${at}) — 서버가 죽으면 그 날짜 기준 정보로 보인다`);
  if (r.state === "kept") lines.push(`⚠ API·라이브 사이트 둘 다 못 읽어(${r.why}) dist의 기존 스냅샷을 그대로 둔다(기준일 ${at})`);
  if (r.state === "none") lines.push(`🚨 API·라이브 사이트 둘 다 못 읽어(${r.why}) 스냅샷 없이 배포된다 — 서버가 죽으면 법정 문서가 초안으로 보인다`);
  if (r.missing.length) lines.push(`⚠ 스냅샷 표지가 없는 법정 문서: ${r.missing.join(", ")} — 서버 다운 때 초안으로 보인다`);
  return lines.join("\n");
}

async function main([dir, apiUrl, liveUrl]) {
  if (!dir || !apiUrl) {
    console.error("사용: node bake-biz-snapshot.mjs <legal 폴더> <public/business URL> [라이브 페이지 URL]");
    return 2;
  }
  console.log(describe(await run({ dir, apiUrl, liveUrl: liveUrl ?? "" })));
  return 0;
}

// 직접 실행일 때만 main — 심볼릭 링크 경로로 불려도 실제 경로로 비교한다(반박 L6: 조용히 아무것도 안 하던 구멍).
const self = realpathSync(fileURLToPath(import.meta.url));
let invoked = "";
try { invoked = process.argv[1] ? realpathSync(process.argv[1]) : ""; } catch { invoked = ""; }
if (invoked === self) {
  process.exitCode = await main(process.argv.slice(2));
}
