// P81 — 법정 문서 사업자 정보 스냅샷(서버가 죽어도 미완성 초안으로 보이지 않게) 시험.
//   cd admin && node --experimental-strip-types --test tests/*.test.ts   (node 23.4는 폴더 인자를 못 받는다)
// 실브라우저 확인은 tests/legal_render_check.py --matrix (크롬 헤드리스).
import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, readFileSync, writeFileSync, mkdirSync, symlinkSync } from "node:fs";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { spawnSync } from "node:child_process";
import { bake, readSnapshot, run, serialize, snapshotFrom, todayKST } from "../scripts/bake-biz-snapshot.mjs";

const LEGAL = new URL("../public/legal/", import.meta.url);
const PAGES = ["privacy.html", "account-deletion.html", "terms.html", "sensitive-consent.html", "index.html"];
const read = (f: string) => readFileSync(new URL(f, LEGAL), "utf8");

const FULL = {
  biz_name: "라이즈", ceo_name: "대표", biz_reg_no: "000-00-00000", address: "서울", phone: "02-000-0000",
  email: "a@b.c", privacy_officer_name: "책임", privacy_officer_title: "실장", privacy_officer_email: "p@b.c",
  privacy_dept: "운영", privacy_manager: "담당", effective_date: "2026-11-01", complete: true,
};
const SNAP = () => snapshotFrom(FULL, "2026-12-01")!;

// ── 굽기(배포 단계) ─────────────────────────────────────────────────────────

test("snapshotFrom — 페이지가 배너를 지우는 조건(complete + 시행일)일 때만 굽는다", () => {
  assert.equal(snapshotFrom({ ...FULL, complete: false }, "d"), null);
  assert.equal(snapshotFrom({ ...FULL, effective_date: "  " }, "d"), null);
  assert.equal(snapshotFrom({ ...FULL, effective_date: undefined }, "d"), null);
  assert.equal(snapshotFrom(null, "d"), null);
  assert.equal(snapshotFrom([FULL], "d"), null);
  const s = snapshotFrom({ ...FULL, extra: { nested: 1 }, n: 3 }, "2026-12-19");
  assert.equal(s?.complete, true);
  assert.equal(s?.biz_name, "라이즈");
  assert.equal(s?.baked_at, "2026-12-19", "굽은 날짜를 남긴다(사본 안내에 쓴다)");
  assert.equal("extra" in (s ?? {}), false, "문자열이 아닌 필드는 싣지 않는다");
  assert.equal("n" in (s ?? {}), false);
});

test("todayKST — 한국 날짜(UTC 15시 이후는 다음 날)", () => {
  assert.equal(todayKST(new Date("2026-12-18T14:59:00Z")), "2026-12-18");
  assert.equal(todayKST(new Date("2026-12-18T15:00:00Z")), "2026-12-19");
});

test("serialize — 값 안의 </script>·<!-- 가 태그를 닫지 못한다", () => {
  const out = serialize({ complete: true, biz_name: "</script><script>alert(1)</script><!--", effective_date: "x" });
  assert.equal(out.includes("<"), false);
  assert.equal(out.includes(">"), false);
  assert.deepEqual(JSON.parse(out).biz_name, "</script><script>alert(1)</script><!--");
});

test("bake — 표지 안만 바꾸고, 다시 구워도 같고, null로 비울 수 있고, 표지가 없으면 null", () => {
  const html = read("account-deletion.html");
  const once = bake(html, SNAP())!;
  assert.notEqual(once, null);
  assert.equal(bake(once, SNAP()), once, "멱등");
  const strip = (h: string) => h.replace(/<script type="application\/json" id="biz-snapshot">[\s\S]*?<\/script>/, "");
  assert.equal(strip(once), strip(html), "표지 밖은 그대로");
  assert.equal(bake(once, null), html, "null로 비우면 원본과 같다");
  assert.equal(bake("<html>no marker</html>", SNAP()), null);
  assert.deepEqual(readSnapshot(once), SNAP(), "구운 것을 다시 읽으면 같은 스냅샷");
  assert.equal(readSnapshot(html), null);
});

test("배선 — deploy-hosting.sh가 빌드 뒤·배포 전에 굽기를 부른다(함수가 맞아도 안 부르면 소용없다)", () => {
  const sh = readFileSync(new URL("../../deploy-hosting.sh", import.meta.url), "utf8")
    .split("\n").filter((l) => !l.trimStart().startsWith("#")).join("\n");
  const build = sh.indexOf("npm run build");
  const bakeAt = sh.indexOf("node admin/scripts/bake-biz-snapshot.mjs admin/dist/legal");
  const deploy = sh.indexOf("firebase deploy --only hosting");
  assert.ok(build >= 0 && bakeAt >= 0 && deploy >= 0, `build=${build} bake=${bakeAt} deploy=${deploy}`);
  assert.ok(build < bakeAt && bakeAt < deploy, "순서: 빌드 → 굽기 → 배포");
  const line = sh.slice(bakeAt, bakeAt + 220);
  assert.match(line, /\/api\/v1\/public\/business/, "페이지가 부르는 것과 같은 API");
  assert.match(line, /\$SITE_URL\/legal\/privacy\.html/, "API가 죽었을 때 이을 라이브 페이지");
});

test("저장소 원본의 스냅샷은 null이다 — 굽기는 배포 산출물에서만", () => {
  for (const p of PAGES) assert.match(read(p), /<script type="application\/json" id="biz-snapshot">null<\/script>/, p);
});

// run() — 가짜 API·라이브 사이트로 상태 4가지(반박 라운드 1 M2)
async function withServer(routes: Record<string, [number, string]>, fn: (base: string) => Promise<void>) {
  const srv = createServer((req, res) => {
    const r = routes[(req.url ?? "").split("?")[0]];
    if (!r) { res.writeHead(404); res.end("nf"); return; }
    res.writeHead(r[0], { "Content-Type": "text/plain" }); res.end(r[1]);
  });
  await new Promise<void>((ok) => srv.listen(0, "127.0.0.1", ok));
  const port = (srv.address() as { port: number }).port;
  try { await fn(`http://127.0.0.1:${port}`); } finally { srv.close(); }
}
function distWith(snapHtml?: string) {
  const d = mkdtempSync(join(tmpdir(), "bake-"));
  for (const p of PAGES) writeFileSync(join(d, p), snapHtml && p === "privacy.html" ? snapHtml : read(p));
  return d;
}
const snapIn = (d: string, p = "privacy.html") => readSnapshot(readFileSync(join(d, p), "utf8"));
const rawMarker = (d: string, p: string) => readFileSync(join(d, p), "utf8").match(/id="biz-snapshot">([\s\S]*?)<\/script>/)![1];

test("run — API 완결이면 오늘 날짜로 5장 전부 굽는다(baked)", async () => {
  await withServer({ "/api": [200, JSON.stringify(FULL)] }, async (b) => {
    const d = distWith();
    const r = await run({ dir: d, apiUrl: `${b}/api`, today: "2026-12-19" });
    assert.equal(r.state, "baked");
    for (const p of PAGES) assert.equal(snapIn(d, p)?.baked_at, "2026-12-19", p);
  });
});

test("run — API가 «미완»이면 이미 구운 옛 사본도 비운다(cleared, --no-build 재배포)", async () => {
  await withServer({ "/api": [200, JSON.stringify({ ...FULL, complete: false, ceo_name: "" })] }, async (b) => {
    const d = distWith();
    for (const p of PAGES) writeFileSync(join(d, p), bake(read(p), SNAP())!);
    const r = await run({ dir: d, apiUrl: `${b}/api`, liveUrl: `${b}/live` });
    assert.equal(r.state, "cleared");
    for (const p of PAGES) assert.equal(rawMarker(d, p), "null", p);
  });
});

test("run — API가 죽었으면 라이브 사이트의 직전 사본을 그 날짜 그대로 잇는다(carried)", async () => {
  const live = bake(read("privacy.html"), snapshotFrom(FULL, "2026-11-30"))!;
  await withServer({ "/api": [503, "<html>down</html>"], "/live": [200, live] }, async (b) => {
    const d = distWith(); // 새 빌드 = null
    const r = await run({ dir: d, apiUrl: `${b}/api`, liveUrl: `${b}/live`, today: "2026-12-19" });
    assert.equal(r.state, "carried");
    for (const p of PAGES) assert.equal(snapIn(d, p)?.baked_at, "2026-11-30", `${p} — 이은 사본은 원래 날짜`);
  });
});

test("run — API가 200이어도 계약 밖 형태({}·complete 없음)면 «못 읽음»으로 보고 잇는다", async () => {
  const live = bake(read("privacy.html"), snapshotFrom(FULL, "2026-11-30"))!;
  for (const body of ["{}", "[]", JSON.stringify({ ...FULL, complete: undefined })]) {
    await withServer({ "/api": [200, body], "/live": [200, live] }, async (b) => {
      const d = distWith();
      const r = await run({ dir: d, apiUrl: `${b}/api`, liveUrl: `${b}/live` });
      assert.equal(r.state, "carried", body);
    });
  }
});

test("run — API·라이브 둘 다 못 읽으면 dist를 건드리지 않고 사실대로 말한다(kept / none)", async () => {
  await withServer({}, async (b) => {
    const kept = distWith(bake(read("privacy.html"), SNAP())!);
    const before = readFileSync(join(kept, "privacy.html"), "utf8");
    const r1 = await run({ dir: kept, apiUrl: `${b}/api`, liveUrl: `${b}/live` });
    assert.equal(r1.state, "kept");
    assert.equal(r1.snap?.baked_at, "2026-12-01");
    assert.equal(readFileSync(join(kept, "privacy.html"), "utf8"), before);
    const none = distWith();
    const r2 = await run({ dir: none, apiUrl: `${b}/api`, liveUrl: `${b}/live` });
    assert.equal(r2.state, "none");
    for (const p of PAGES) assert.equal(rawMarker(none, p), "null", p);
  });
});

test("CLI — 심볼릭 링크 경로로 불려도 실제로 돈다(조용한 무동작 금지)", () => {
  const d = mkdtempSync(join(tmpdir(), "bake-link-"));
  const link = join(d, "bake.mjs");
  symlinkSync(new URL("../scripts/bake-biz-snapshot.mjs", import.meta.url).pathname, link);
  const r = spawnSync(process.execPath, [link], { encoding: "utf8" });
  assert.equal(r.status, 2, "인자 없으면 사용법 + 종료 2");
  assert.match(r.stderr, /사용:/);
});

// ── 페이지 스크립트(브라우저 쪽) ──────────────────────────────────────────────

function pageScript(html: string): string {
  const m = html.match(/<script>\s*\/\* 사업자 정보 채우기[\s\S]*?<\/script>/);
  assert.ok(m, "사업자 정보 스크립트가 있다");
  return m[0].replace(/^<script>/, "").replace(/<\/script>$/, "");
}

test("법정 문서 5장의 사업자 정보 스크립트는 한 글자도 다르지 않다(형제 표류 방지)", () => {
  const codes = PAGES.map((p) => pageScript(read(p)).replace(/^[\s\S]*?\(function \(\) \{/, ""));
  for (let i = 1; i < codes.length; i++) assert.equal(codes[i], codes[0], `${PAGES[i]} ≠ ${PAGES[0]}`);
});

test("스크립트(=body 텍스트)에 «효력» 문장이 없다 — 배너를 빼낸 뜻이 주석으로 되살아나지 않게", () => {
  for (const p of PAGES) assert.equal(pageScript(read(p)).includes("효력"), false, p);
});

// 최소 DOM — 스크립트가 쓰는 것만 흉내 낸다.
type Node = { parentNode: Parent | null; nextSibling?: Node | null; id?: string; textContent?: string; className?: string };
class Parent {
  children: Node[] = [];
  insertBefore(n: Node, ref: Node | null | undefined) {
    const i = ref ? this.children.indexOf(ref) : -1;
    if (i < 0) this.children.push(n); else this.children.splice(i, 0, n);
    n.parentNode = this;
    this.relink();
  }
  removeChild(n: Node) {
    this.children = this.children.filter((c) => c !== n);
    n.parentNode = null;
    this.relink();
  }
  relink() { this.children.forEach((c, i) => (c.nextSibling = this.children[i + 1] ?? null)); }
}
function makeSlot(key: string, text: string) {
  const cls = new Set(["ph"]);
  return {
    textContent: text,
    getAttribute: (n: string) => (n === "data-biz" ? key : null),
    classList: { add: (c: string) => cls.add(c), remove: (c: string) => cls.delete(c), has: (c: string) => cls.has(c) },
  };
}

type Live = "down" | "throw" | "hang" | "badjson" | object;
async function runPage(page: string, opts: { snapshot?: unknown; live: Live; search?: string }) {
  const html = read(page);
  const keys = [...html.matchAll(/data-biz="([a-z_]+)"[^>]*>([^<]*)</g)].map((m) => [m[1], m[2]] as const);
  const slots = keys.map(([k, t]) => makeSlot(k, t));
  const body = new Parent();
  const notice: Node = { id: "draft-notice", parentNode: null };
  body.insertBefore(notice, null);
  const snapText = opts.snapshot === undefined ? "null" : typeof opts.snapshot === "string" ? opts.snapshot : serialize(opts.snapshot);
  const document = {
    querySelectorAll: (sel: string) => (sel === "[data-biz]" ? slots : []),
    getElementById: (id: string) => (id === "draft-notice" ? notice : id === "biz-snapshot" ? { textContent: snapText } : null),
    createComment: () => ({ parentNode: null } as Node),
    createElement: () => ({ parentNode: null, style: {} } as Node),
  };
  const fetch = (_u: string, init?: { signal?: AbortSignal }) => {
    if (opts.live === "throw") return Promise.reject(new TypeError("network"));
    if (opts.live === "hang") {
      return new Promise((_ok, bad) => init?.signal?.addEventListener("abort", () => bad(new DOMException("aborted", "AbortError"))));
    }
    if (opts.live === "down") return Promise.resolve({ ok: false, json: async () => ({}) });
    if (opts.live === "badjson") return Promise.resolve({ ok: true, json: async () => { throw new SyntaxError("html"); } });
    return Promise.resolve({ ok: true, json: async () => opts.live });
  };
  // 6초 타이머는 즉시 울린다 — «hang»에서 중단 경로를 실제로 탄다.
  const fakeSetTimeout = (f: () => void) => { setTimeout(f, 1); return 0; };
  const fn = new Function("document", "location", "fetch", "setTimeout", "clearTimeout", "URLSearchParams", "AbortController", pageScript(html));
  fn(document, { search: opts.search ?? "" }, fetch, fakeSetTimeout, () => {}, URLSearchParams, AbortController);
  await new Promise((r) => setTimeout(r, 20));
  const stale = body.children.find((c) => c.id === "biz-stale");
  return {
    bannerShown: notice.parentNode !== null,
    unfilled: slots.filter((s) => s.classList.has("ph")).length,
    slots, texts: slots.map((s) => s.textContent), stale,
  };
}

for (const page of PAGES) {
  test(`${page} — 서버 다운 + 스냅샷: 배너가 빠지고 미정 자리가 0, «기준일» 안내가 붙는다`, async () => {
    for (const live of ["down", "throw", "hang", "badjson", {}, [], { ...FULL, complete: "yes" }] as Live[]) {
      const r = await runPage(page, { snapshot: SNAP(), live });
      const tag = JSON.stringify(live);
      assert.equal(r.bannerShown, false, tag);
      assert.equal(r.unfilled, 0, tag);
      assert.ok(r.stale, `${tag} — 사본 안내`);
      assert.match(r.stale!.textContent ?? "", /2026-12-01 기준/, tag);
    }
  });

  test(`${page} — 서버 다운 + 스냅샷 없음(null): 종전처럼 배너·자리표시자, 사본 안내 없음`, async () => {
    const r = await runPage(page, { live: "down" });
    assert.equal(r.bannerShown, true);
    assert.equal(r.unfilled, r.slots.length);
    assert.equal(r.stale, undefined);
  });

  test(`${page} — ?center=다른센터 + 서버 다운: 기본 센터 스냅샷을 남의 고지에 인쇄하지 않는다`, async () => {
    const r = await runPage(page, { snapshot: SNAP(), live: "down", search: "?center=rise-2" });
    assert.equal(r.bannerShown, true);
    assert.equal(r.unfilled, r.slots.length);
    assert.equal(r.texts.includes("라이즈"), false);
    assert.equal(r.stale, undefined);
  });

  test(`${page} — 라이브가 이긴다: 스냅샷 뒤 라이브가 «미완»이면 빈 자리와 배너가 돌아온다`, async () => {
    const r = await runPage(page, { snapshot: SNAP(), live: { ...FULL, ceo_name: "", complete: false } });
    assert.equal(r.bannerShown, true);
    assert.ok(r.unfilled > 0, "ceo_name 자리는 다섯 장 모두에 있다 — 자리표시자로 돌아와야 한다");
    for (const s of r.slots) if (s.classList.has("ph")) assert.match(s.textContent, /미정/);
    assert.equal(r.stale, undefined, "라이브를 받았으면 사본 안내가 없다");
  });

  test(`${page} — 라이브 값이 스냅샷 값을 덮고 사본 안내는 없다`, async () => {
    const r = await runPage(page, { snapshot: SNAP(), live: { ...FULL, biz_name: "새상호", ceo_name: "새대표" } });
    assert.equal(r.bannerShown, false);
    assert.equal(r.texts.includes("대표"), false);
    assert.equal(r.texts.includes("새대표"), true);
    assert.equal(r.stale, undefined);
  });

  test(`${page} — 깨진 스냅샷은 무시(폴백 유지)`, async () => {
    const r = await runPage(page, { snapshot: "{not json", live: "down" });
    assert.equal(r.bannerShown, true);
    assert.equal(r.unfilled, r.slots.length);
    assert.equal(r.stale, undefined);
  });
}
