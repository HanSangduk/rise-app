#!/usr/bin/env python3
"""법정 문서(admin/public/legal 또는 배포 산출물 admin/dist/legal)를 **실제 크롬**으로 렌더해
«JS를 실행하는 크롤러가 무엇을 보나»를 잰다 (P81).

왜 있나: 구글 플레이 크롤러(UA "PlayStore-Google")는 개인정보처리방침·계정 삭제 페이지를 JS까지
실행해 읽는다 — 그 페이지가 부르는 /api/v1/public/business 요청이 운영 로그에 referer와 함께 찍힌다.
2026-11-28·30·12-01(서버 다운 중) 그 요청이 500이었고, 그 순간 크롤러에게는 «아직 시행 전 초안 —
효력이 없습니다» 배너와 «(… 미정)» 자리표시자만 보였다. 이 도구는 그 장면을 로컬에서 재현한다.

사용:
  python3 -I admin/tests/legal_render_check.py <legal 폴더> [--api down|up|incomplete] [--query '?center=x']
출력: 페이지마다 «배너 보임/숨김 · 남은 (…미정) 수 · 채워진 상호» 한 줄(판정은 읽는 쪽).
  --matrix: 임시 복사본에 배포 굽기를 돌리고 장면 4종을 기대와 대조 — 실패하면 종료 코드 1.
"""
import argparse
import http.server
import json
import os
import shutil
import re
import socketserver
import subprocess
import sys
import tempfile
import threading

CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
PAGES = ["privacy.html", "account-deletion.html", "terms.html", "sensitive-consent.html", "index.html"]

FULL = {
    "biz_name": "검정상호", "ceo_name": "검정대표", "biz_reg_no": "000-00-00000",
    "address": "검정시 검정구 1", "phone": "02-000-0000", "email": "check@example.com",
    "privacy_officer_name": "검정책임", "privacy_officer_title": "대표", "privacy_officer_email": "po@example.com",
    "privacy_dept": "운영팀", "privacy_manager": "검정담당", "effective_date": "2026-11-01", "complete": True,
}


def make_handler(root, state):
    class H(http.server.SimpleHTTPRequestHandler):
        def __init__(self, *a, **kw):
            super().__init__(*a, directory=root, **kw)

        def log_message(self, *a):  # 조용히
            pass

        def do_GET(self):
            mode = state["mode"]
            if self.path.startswith("/api/"):
                if mode == "down":  # 결제 끊긴 Cloud Run처럼 HTML 503
                    body = b"<html>Service Unavailable</html>"
                    self.send_response(503)
                    self.send_header("Content-Type", "text/html")
                elif mode == "spa200":  # 리라이트가 빠져 SPA 폴백이 /api를 삼킨 경우 — 200 HTML
                    body = b"<!doctype html><html><body>admin</body></html>"
                    self.send_response(200)
                    self.send_header("Content-Type", "text/html")
                else:
                    data = dict(FULL)
                    if mode == "incomplete":  # 라이브가 «미완»이라고 말하는 경우 — 스냅샷보다 라이브가 이긴다
                        data["ceo_name"] = ""  # 다섯 장 모두에 자리가 있는 칸(반박 L5a — 배너 문구만으로 통과하던 구멍)
                        data["complete"] = False
                    body = json.dumps(data, ensure_ascii=False).encode()
                    self.send_response(200)
                    self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)
                return
            if self.path.startswith("/legal/"):
                self.path = self.path[len("/legal"):]
            return super().do_GET()

    return H


def banner_state(dom):
    m = re.search(r'<div[^>]*id="draft-notice"[^>]*>', dom)
    if not m:
        return "없음(제거)"
    tag = m.group(0)
    if re.search(r'display:\s*none', tag) or re.search(r'\bhidden\b', tag):
        return "숨김"
    return "보임"


def render(port, prof, page, query):
    url = f"http://127.0.0.1:{port}/legal/{page}{query}"
    dom = subprocess.run(
        [CHROME, "--headless=new", "--disable-gpu", "--no-first-run", "--no-default-browser-check",
         f"--user-data-dir={prof}", "--virtual-time-budget=8000", "--dump-dom", url],
        capture_output=True, text=True, timeout=60).stdout
    body = re.sub(r"<script.*?</script>", "", dom, flags=re.S)
    # 배너 안의 «(항목명 미정)» 안내 문구는 세지 않는다 — 본문 자리표시자만(반박 L5a)
    body = re.sub(r'<div[^>]*id="draft-notice".*?</div>', "", body, flags=re.S)
    return {"banner": banner_state(dom), "ph": len(re.findall(r"\([^()]*미정\)", body)),
            "filled": "검정상호" in body, "stale": 'id="biz-stale"' in dom, "dom": len(dom)}


# --matrix: 원본 폴더를 임시로 복사 → (가짜 API 정상) 배포 굽기 스크립트를 그대로 돌림 → 장면별 기대와 대조.
# 기대: (api, query) → (배너 보임?, 미정 0?, 상호 채움?, «기준일» 사본 안내?)
MATRIX = [
    ("down", "", "숨김/제거", True, True, True),            # 핵심: 서버가 죽어도 완결 문서 + 기준일 안내
    ("spa200", "", "숨김/제거", True, True, True),          # 200이어도 JSON이 아니면 «못 읽음»
    ("up", "", "숨김/제거", True, True, False),
    ("incomplete", "", "보임", False, True, False),         # 라이브가 미완이라 하면 라이브가 이긴다
    ("down", "?center=other", "보임", False, False, False),  # 남의 센터 문서에 기본 센터 정보를 인쇄하지 않는다
]


def matrix(src, prof):
    repo_admin = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    bake = os.path.join(repo_admin, "scripts", "bake-biz-snapshot.mjs")
    node = shutil.which("node") or "/opt/homebrew/bin/node"
    fail = 0
    with tempfile.TemporaryDirectory() as tmp:
        root = os.path.join(tmp, "legal")
        shutil.copytree(src, root)
        state = {"mode": "up"}
        httpd = socketserver.TCPServer(("127.0.0.1", 0), make_handler(root, state))
        port = httpd.server_address[1]
        threading.Thread(target=httpd.serve_forever, daemon=True).start()
        try:
            out = subprocess.run([node, bake, root, f"http://127.0.0.1:{port}/api/v1/public/business",
                                  f"http://127.0.0.1:{port}/legal/privacy.html"],
                                 capture_output=True, text=True, timeout=60)
            print("  bake:", (out.stdout + out.stderr).strip())
            for mode, q, want_banner, want_zero, want_filled, want_stale in MATRIX:
                state["mode"] = mode
                for p in PAGES:
                    if not os.path.exists(os.path.join(root, p)):
                        continue
                    r = render(port, prof, p, q)
                    banner_ok = (r["banner"] == "보임") == (want_banner == "보임")
                    ok = (banner_ok and ((r["ph"] == 0) == want_zero) and (r["filled"] == want_filled)
                          and r["stale"] == want_stale and r["dom"] > 1000)
                    fail += 0 if ok else 1
                    name = f"legal[{p}|api={mode}|q={q or '-'}]"
                    print(f"  {'ok  ' if ok else 'FAIL'} {name:56s} 배너={r['banner']} 미정={r['ph']} 상호채움={r['filled']} 사본안내={r['stale']}")
        finally:
            httpd.shutdown()
    print(f"== matrix: {'PASS' if fail == 0 else 'FAIL'} (fail={fail})")
    return 1 if fail else 0


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("legal_dir")
    ap.add_argument("--api", default="down", choices=["down", "spa200", "up", "incomplete"])
    ap.add_argument("--query", default="")
    ap.add_argument("--matrix", action="store_true", help="굽기 + 장면 4종을 기대와 대조(실패 시 종료 코드 1)")
    a = ap.parse_args()
    root = os.path.abspath(a.legal_dir)
    if not os.path.exists(CHROME):
        print("크롬 없음 — 잴 수 없다:", CHROME)
        return 2
    with tempfile.TemporaryDirectory() as prof:
        if a.matrix:
            return matrix(root, prof)
        state = {"mode": a.api}
        httpd = socketserver.TCPServer(("127.0.0.1", 0), make_handler(root, state))
        port = httpd.server_address[1]
        threading.Thread(target=httpd.serve_forever, daemon=True).start()
        try:
            for p in PAGES:
                if not os.path.exists(os.path.join(root, p)):
                    continue
                r = render(port, prof, p, a.query)
                print(f"{p:24s} api={a.api:10s} q={a.query or '-':14s} 배너={r['banner']:8s} 미정={r['ph']:2d} 상호채움={r['filled']} 사본안내={r['stale']} dom={r['dom']}")
        finally:
            httpd.shutdown()
    return 0


if __name__ == "__main__":
    sys.exit(main())
