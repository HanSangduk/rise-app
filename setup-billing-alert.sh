#!/usr/bin/env bash
# 결제 비활성 감지 알림 (P80) — "서버가 죽었다"가 아니라 "결제가 꺼졌다"를 **원인 그대로** 알린다.
#
# 2026-11-21 GCP 결제 계정이 닫혀(무료 체험 90일 만료) Cloud Run이 모든 요청을 거부했다. 기존 알림
# ("rize-api 다운 감지")은 원인을 모른 채 "5~10분 기다려 보라"는 런북을 실었고, 그마저 사업용 메일함
# 하나로만 가서 10일 동안 아무도 못 봤다. 이 스크립트는
#   ① Cloud Run 로그의 "billing is disabled" 한 줄에 반응하는 로그 알림을 만들고(첫 줄에서 바로 울린다)
#   ② 원하면 알림 받을 메일 주소를 더해 rize 알림 정책 **전부**에 붙인다.
#
# 실행:  ./setup-billing-alert.sh                       # 결제 알림만(기존 채널로)
#        ./setup-billing-alert.sh me@example.com ...     # + 이 메일들도 모든 rize 알림을 받는다
#        ./setup-billing-alert.sh --dry-run [메일...]    # 조회만 하고 무엇을 바꿀지 출력
# 필요: gcloud 로그인(rizejoy91@gmail.com — 다른 계정이 기본이면 GCLOUD_ACCOUNT로 지정)
#
# ⚠ 결제가 꺼진 프로젝트에서 GCP 알림이 제대로 나간다는 보장은 없다 — 그래서 GCP 바깥의 감시
#   (.github/workflows/uptime.yml)를 따로 둔다. 이 알림은 "원인을 바로 말해 주는" 보조 신호다.
set -euo pipefail

PROJECT=rize-218c1
ACCOUNT=${GCLOUD_ACCOUNT:-rizejoy91@gmail.com}
BASE_CHANNEL=projects/$PROJECT/notificationChannels/5517977555087325416
POLICY_NAME="rize 결제 비활성 감지 (billing disabled)"

DRY_RUN=0
EMAILS=()
for a in "$@"; do
  case "$a" in
    --dry-run) DRY_RUN=1 ;;
    *@*) EMAILS+=("$a") ;;
    *) echo "🚫 알 수 없는 인자: $a (메일 주소 또는 --dry-run)"; exit 1 ;;
  esac
done

TOKEN=$(gcloud auth print-access-token --account="$ACCOUNT")
MON=https://monitoring.googleapis.com/v3
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# get <path> <out> — 실패(HTTP≠200)를 빈 목록으로 오독하지 않는다(그러면 실행할 때마다 정책이 늘어난다).
get() {
  local code
  code=$(curl -s -m 20 -o "$2" -w '%{http_code}' -H "Authorization: Bearer $TOKEN" "$MON/$1" || echo 000)
  [ "$code" = "200" ] || { echo "🚫 조회 실패(HTTP $code): $1"; head -c 300 "$2"; echo; exit 1; }
}
# send <method> <path> <body-file> <out> — 상태코드를 반드시 본다.
send() {
  local code
  if [ "$DRY_RUN" = 1 ]; then
    echo "   [dry-run] $1 $2"; echo '{}' > "$4"; return 0
  fi
  code=$(curl -s -m 20 -o "$4" -w '%{http_code}' -X "$1" -H "Authorization: Bearer $TOKEN" \
    -H "Content-Type: application/json" "$MON/$2" -d @"$3" || echo 000)
  [ "$code" = "200" ] || { echo "🚫 $1 실패(HTTP $code): $2"; head -c 400 "$4"; echo; exit 1; }
}

# ── 1) 알림 채널: 기존 채널 + (선택) 추가 메일 ─────────────────────────────────
get "projects/$PROJECT/notificationChannels" "$WORK/channels.json"
CHANNELS=("$BASE_CHANNEL")
# ${arr[@]+"${arr[@]}"}: macOS 기본 bash 3.2는 set -u에서 빈 배열 전개를 unbound로 죽인다(실측).
for email in ${EMAILS[@]+"${EMAILS[@]}"}; do
  existing=$(EMAIL="$email" python3 -c '
import json, os, sys
for c in json.load(open(sys.argv[1])).get("notificationChannels", []):
    if c.get("type") == "email" and c.get("labels", {}).get("email_address", "").lower() == os.environ["EMAIL"].lower():
        print(c["name"]); break' "$WORK/channels.json")
  if [ -n "$existing" ]; then
    echo "✓ 메일 채널 이미 있음: ${email%%@*}@…"
    CHANNELS+=("$existing")
  else
    EMAIL="$email" python3 -c 'import json, os, sys
json.dump({"type": "email", "displayName": "rize 알림 — " + os.environ["EMAIL"],
           "labels": {"email_address": os.environ["EMAIL"]}, "enabled": True}, open(sys.argv[1], "w"))' "$WORK/ch_body.json"
    send POST "projects/$PROJECT/notificationChannels" "$WORK/ch_body.json" "$WORK/ch_out.json"
    name=$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1])).get("name", "(dry-run)"))' "$WORK/ch_out.json")
    echo "✓ 메일 채널 생성: ${email%%@*}@… → $name"
    CHANNELS+=("$name")
  fi
done
CHANNELS_JSON=$(python3 -c 'import json, sys; print(json.dumps([c for c in sys.argv[1:] if c != "(dry-run)"]))' "${CHANNELS[@]}")

# ── 2) 결제 비활성 로그 알림 ────────────────────────────────────────────────────
# Cloud Run은 결제가 꺼진 프로젝트의 요청마다 "The request failed because billing is disabled for this
# project." 를 요청 로그에 남긴다(11/21 실측 — 5분마다 uptime check가 이 줄을 만들었다).
export RUNBOOK_BILLING='**GCP 결제가 꺼져 서버(rize-api)가 요청을 거부하고 있습니다.** 코드 문제가 아니라 재시작으로도 안 낫습니다.

**1) 결제 계정 살리기 (폰에서도 가능)**
[결제 계정 상태](https://console.cloud.google.com/billing/linkedaccount?project=rize-218c1) — "닫힘/비활성"이면 무료 체험 종료일 가능성이 크다. [결제 개요](https://console.cloud.google.com/billing)에서 **[활성화](유료 계정 전환)** 또는 카드 정보 갱신.

**2) 시한** — 무료 체험 종료 후 **30일 안에** 전환하지 않으면 그동안 만든 리소스(데이터 포함)가 삭제될 수 있다.

**3) 복구 확인** — 결제가 켜지면 몇 분 안에 https://rize-218c1.web.app/api/health 가 {"status":"ok"}. 15분이 지나도 503이면 Cloud Run을 한 번 재배포.'
export POLICY_NAME CHANNELS_JSON
get "projects/$PROJECT/alertPolicies" "$WORK/policies.json"
billing_policy=$(python3 -c '
import json, os, sys
for p in json.load(open(sys.argv[1])).get("alertPolicies", []):
    if p.get("displayName") == os.environ["POLICY_NAME"]:
        print(p["name"]); break' "$WORK/policies.json")
if [ -n "$billing_policy" ]; then
  echo "✓ 결제 비활성 알림 이미 있음: $billing_policy"
else
  python3 -c '
import json, os, sys
json.dump({
  "displayName": os.environ["POLICY_NAME"],
  "combiner": "OR",
  "enabled": True,
  "notificationChannels": json.loads(os.environ["CHANNELS_JSON"]),
  "conditions": [{
    "displayName": "Cloud Run 로그에 billing is disabled",
    "conditionMatchedLog": {"filter": (
      "resource.type=\"cloud_run_revision\" AND resource.labels.service_name=\"rize-api\" "
      "AND textPayload:\"billing is disabled\"")},
  }],
  # 로그 알림은 빈도 제한이 필수다 — 장애 중엔 6시간마다 다시 알린다(잊히지 않게, 메일 폭탄은 아니게).
  "alertStrategy": {"notificationRateLimit": {"period": "21600s"}, "autoClose": "86400s"},
  "documentation": {"content": os.environ["RUNBOOK_BILLING"], "mimeType": "text/markdown"},
}, open(sys.argv[1], "w"), ensure_ascii=False)' "$WORK/policy_body.json"
  send POST "projects/$PROJECT/alertPolicies" "$WORK/policy_body.json" "$WORK/policy_out.json"
  echo "✓ 결제 비활성 알림 생성"
fi

# ── 3) 추가 메일을 rize 알림 정책 전부에 붙인다 ───────────────────────────────────
if [ "${#EMAILS[@]}" -gt 0 ]; then
  [ "$DRY_RUN" = 1 ] || get "projects/$PROJECT/alertPolicies" "$WORK/policies.json"
  python3 -c '
import json, os, sys
want = json.loads(os.environ["CHANNELS_JSON"])
for p in json.load(open(sys.argv[1])).get("alertPolicies", []):
    if not p.get("displayName", "").startswith("rize"):
        continue
    have = p.get("notificationChannels", [])
    merged = have + [c for c in want if c not in have]
    if merged != have:
        print(p["name"] + "\t" + json.dumps({"notificationChannels": merged}))' "$WORK/policies.json" > "$WORK/patches.tsv"
  if [ ! -s "$WORK/patches.tsv" ]; then
    if [ "$DRY_RUN" = 1 ]; then
      echo "   [dry-run] 새로 만들 메일 채널은 생성 뒤 모든 rize 알림 정책에 붙는다"
    else
      echo "✓ 모든 rize 알림 정책이 이미 그 메일들로 알린다"
    fi
  fi
  while IFS=$'\t' read -r pname body; do
    printf '%s' "$body" > "$WORK/patch.json"
    send PATCH "$pname?updateMask=notificationChannels" "$WORK/patch.json" "$WORK/patch_out.json"
    echo "✓ 알림 채널 추가: $pname"
  done < "$WORK/patches.tsv"
fi

[ "$DRY_RUN" = 1 ] && { echo "— dry-run: 아무것도 바꾸지 않았다"; exit 0; }

# ── 4) 되읽기 — 만들었다고 말하기 전에 실제로 있는지 본다 ─────────────────────────
get "projects/$PROJECT/alertPolicies" "$WORK/policies.json"
python3 -c '
import json, os, sys
ps = json.load(open(sys.argv[1])).get("alertPolicies", [])
b = [p for p in ps if p.get("displayName") == os.environ["POLICY_NAME"]]
if not b or not b[0].get("enabled"):
    sys.exit("🚨 되읽기 실패: 결제 비활성 알림이 없거나 꺼져 있다")
print("✅ 완료 — 결제가 꺼지면 첫 거부 로그에서 알림이 나간다(이후 6시간마다 재알림).")
for p in ps:
    if p.get("displayName", "").startswith("rize"):
        print("   ·", p["displayName"], "→ 채널", len(p.get("notificationChannels", [])), "개")' "$WORK/policies.json"
