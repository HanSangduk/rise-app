#!/usr/bin/env bash
# iOS 빌드 가드 두 개(P60/P67)의 자립 테스트 하네스 — 저장소는 읽기만 하고 픽스처는 전부 $TMPDIR 아래.
#   app/ios/scripts/check_release_target.sh: 가짜 Pods 트리 + 환경변수 매트릭스
#   store/scripts/verify-ios-archive.sh: 가짜 .xcarchive(실제 clang으로 만든 Mach-O라 strings·nm -u 둘 다 도는다)
# 사용: bash store/scripts/test-build-guards.sh [repo-root]
# P60은 수동 매트릭스(8+8건)만 기록했고 P67의 적대 검토가 이 하네스를 만들었다 — 가드를 고칠 때마다 돌린다.
set -euo pipefail
g() { echo "$2"; }   # 두 번째 인자 = 현재(패치 반영) 기대값. 첫 인자는 패치 전 동작 기록용으로 남긴다.
REPO="${1:-$(cd "$(dirname "$0")/../.." 2>/dev/null && pwd)}"
[ -f "$REPO/app/ios/scripts/check_release_target.sh" ] || { echo "repo root not found: $REPO (pass it as arg 1)"; exit 2; }
CHECK="$REPO/app/ios/scripts/check_release_target.sh"
VERIFY="$REPO/store/scripts/verify-ios-archive.sh"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
pass=0; fail=0
expect() { # expect <label> <want_rc> <cmd...>
  local label="$1" want="$2"; shift 2
  local out rc=0; out=$("$@" 2>&1) || rc=$?
  if [ "$rc" = "$want" ]; then pass=$((pass+1)); printf '  ok   %-64s rc=%s\n' "$label" "$rc"
  else fail=$((fail+1)); printf '  FAIL %-64s rc=%s want=%s\n       %s\n' "$label" "$rc" "$want" "$(printf '%s' "$out" | tr '\n' ' ' | cut -c1-200)"; fi
}

echo "== check_release_target.sh =="
mk_pods() { mkdir -p "$1/Pods.xcodeproj"; printf 'GCC_PREPROCESSOR_DEFINITIONS = (\n\t"$(inherited)",\n%s);\n' "$2" > "$1/Pods.xcodeproj/project.pbxproj"; }
mk_pods "$T/good"    '	"PERMISSION_CAMERA=1",'
mk_pods "$T/nomacro" ''
mkdir -p "$T/empty"                      # PODS_ROOT without Pods.xcodeproj
mkdir -p "$T/src with space"; cp -R "$T/good" "$T/src with space/Pods"
run_check() { env -i PATH="$PATH" "$@" /bin/sh "$CHECK"; }
b64() { printf '%s' "$1" | base64; }
expect "Debug without macro (patched: checked in every config)" "$(g 0 1)" run_check CONFIGURATION=Debug   PODS_ROOT="$T/nomacro"
expect "Profile without macro (patched: checked)"           "$(g 0 1)" run_check CONFIGURATION=Profile PODS_ROOT="$T/nomacro"
expect "Debug with macro passes"                            0 run_check CONFIGURATION=Debug   PODS_ROOT="$T/good"
expect "Release + macro present"                            0 run_check CONFIGURATION=Release PODS_ROOT="$T/good"
expect "Release + macro missing -> fail"                    1 run_check CONFIGURATION=Release PODS_ROOT="$T/nomacro"
expect "Release-prod flavor + macro missing -> fail"        1 run_check CONFIGURATION=Release-prod PODS_ROOT="$T/nomacro"
expect "FLUTTER_BUILD_MODE=release overrides Debug config"  1 run_check CONFIGURATION=Debug FLUTTER_BUILD_MODE=release PODS_ROOT="$T/nomacro"
expect "PODS_ROOT unset -> SRCROOT/Pods fallback (good)"     0 run_check CONFIGURATION=Release SRCROOT="$T/src with space"
expect "[gap] Release with no Pods dir at all -> warn only"  "$(g 0 1)" run_check CONFIGURATION=Release SRCROOT="$T/absent_src"
expect "[gap] PODS_ROOT dir without Pods.xcodeproj -> warn only" "$(g 0 1)" run_check CONFIGURATION=Release PODS_ROOT="$T/empty"
mkdir -p "$T/spm/Flutter/ephemeral/Packages/FlutterGeneratedPluginSwiftPackage"; printf '.package(name: "permission_handler_apple", path: "..")\n' > "$T/spm/Flutter/ephemeral/Packages/FlutterGeneratedPluginSwiftPackage/Package.swift"
expect "plugin listed in SPM package -> fail (SPM pinned off in pubspec)" 1 run_check CONFIGURATION=Release SRCROOT="$T/spm"
expect "pbxproj unreadable -> fails closed"                 1 sh -c 'p="$1"; mkdir -p "$p/Pods.xcodeproj"; : > "$p/Pods.xcodeproj/project.pbxproj"; chmod 000 "$p/Pods.xcodeproj/project.pbxproj"; env -i PATH="$PATH" CONFIGURATION=Release PODS_ROOT="$p" /bin/sh "$2"; r=$?; chmod 644 "$p/Pods.xcodeproj/project.pbxproj"; exit $r' _ "$T/unreadable" "$CHECK"
expect "FLUTTER_TARGET=integration_test/... -> fail"        1 run_check CONFIGURATION=Release PODS_ROOT="$T/good" FLUTTER_TARGET=integration_test/store_screenshots_test.dart
expect "FLUTTER_TARGET absolute lib/main.dart ok"           0 run_check CONFIGURATION=Release PODS_ROOT="$T/good" FLUTTER_TARGET=/abs/path/lib/main.dart
expect "DART_DEFINES localhost -> fail"                     1 run_check CONFIGURATION=Release PODS_ROOT="$T/good" DART_DEFINES="$(b64 API_BASE_URL=http://localhost:8081)"
expect "DART_DEFINES last item (no trailing newline) seen"  1 run_check CONFIGURATION=Release PODS_ROOT="$T/good" DART_DEFINES="$(b64 FOO=bar),$(b64 DEV_SESSION=true)"
expect "DART_DEFINES http LAN API_BASE_URL -> fail"         1 run_check CONFIGURATION=Release PODS_ROOT="$T/good" DART_DEFINES="$(b64 API_BASE_URL=http://192.168.0.10:8080)"
expect "DART_DEFINES https API_BASE_URL ok"                 0 run_check CONFIGURATION=Release PODS_ROOT="$T/good" DART_DEFINES="$(b64 API_BASE_URL=https://example.com),$(b64 DEV_SESSION=false)"
# 버전 단일 소스(P73) — pbxproj에 FLUTTER_BUILD_NAME/NUMBER 리터럴이 박히면 Generated.xcconfig(pubspec)보다 우선해
# Archive가 옛 번호로 나간다. 가드는 **모든 구성**에서 막는다. P73이 가드를 넣고 이 하네스엔 칸이 없었다(P74에서 추가).
mkdir -p "$T/proj_name" "$T/proj_num" "$T/proj_clean"
printf '\t\t\t\tFLUTTER_BUILD_NAME = 1.0.1;\n' > "$T/proj_name/project.pbxproj"
printf '\t\t\t\tFLUTTER_BUILD_NUMBER = 9;\n' > "$T/proj_num/project.pbxproj"
printf '\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER = com.han.rise;\n' > "$T/proj_clean/project.pbxproj"
expect "pbxproj FLUTTER_BUILD_NAME literal -> fail (Debug too)"  1 run_check CONFIGURATION=Debug PODS_ROOT="$T/good" PROJECT_FILE_PATH="$T/proj_name"
expect "pbxproj FLUTTER_BUILD_NUMBER literal -> fail (Release)"  1 run_check CONFIGURATION=Release PODS_ROOT="$T/good" PROJECT_FILE_PATH="$T/proj_num"
expect "pbxproj without version literals passes"              0 run_check CONFIGURATION=Release PODS_ROOT="$T/good" PROJECT_FILE_PATH="$T/proj_clean"
expect "repo Runner pbxproj carries no version literal"        0 run_check CONFIGURATION=Debug PODS_ROOT="$T/good" PROJECT_FILE_PATH="$REPO/app/ios/Runner.xcodeproj"
# 버전 신선도(P79) — pubspec을 올린 뒤 Xcode에서 바로 Archive하면 Generated.xcconfig의 옛 번호로 나간다(2026-10-18:
# pubspec 1.0.2+10 · xcconfig 1.0.1/9). SRCROOT/../pubspec.yaml 과 FLUTTER_BUILD_NAME/NUMBER 를 맞대 본다(Release만).
mkdir -p "$T/verapp/ios" "$T/verq/ios"; printf 'name: x\nversion: 1.0.2+10 # 2026-10-18 출시\n' > "$T/verapp/pubspec.yaml"; printf "name: x\nversion: \"1.0.2+10\"\r\n" > "$T/verq/pubspec.yaml"
expect "Release xcconfig 1.0.1/9 vs pubspec 1.0.2+10 -> fail"   1 run_check CONFIGURATION=Release PODS_ROOT="$T/good" SRCROOT="$T/verapp/ios" FLUTTER_BUILD_NAME=1.0.1 FLUTTER_BUILD_NUMBER=9
expect "Release build number only stale (1.0.2/9) -> fail"      1 run_check CONFIGURATION=Release PODS_ROOT="$T/good" SRCROOT="$T/verapp/ios" FLUTTER_BUILD_NAME=1.0.2 FLUTTER_BUILD_NUMBER=9
expect "Release xcconfig matches pubspec (comment stripped)"     0 run_check CONFIGURATION=Release PODS_ROOT="$T/good" SRCROOT="$T/verapp/ios" FLUTTER_BUILD_NAME=1.0.2 FLUTTER_BUILD_NUMBER=10
expect "Release matches quoted CRLF pubspec version"             0 run_check CONFIGURATION=Release PODS_ROOT="$T/good" SRCROOT="$T/verq/ios" FLUTTER_BUILD_NAME=1.0.2 FLUTTER_BUILD_NUMBER=10
expect "Debug with stale xcconfig version passes (flutter run rewrites)" 0 run_check CONFIGURATION=Debug PODS_ROOT="$T/good" SRCROOT="$T/verapp/ios" FLUTTER_BUILD_NAME=1.0.1 FLUTTER_BUILD_NUMBER=9
# flutter_tools는 iOS용으로 숫자·점만 남겨 xcconfig에 쓴다(build_info.dart validatedBuildNameForPlatform —
# `1.0.2-beta.1` → `1.0.2.1`) — 같은 규칙으로 맞대야 정상 빌드를 막지 않는다. (pub이 받는 version은 semver라 3마디 미만은 없다.)
mkdir -p "$T/verpre/ios" "$T/verpre1/ios"; printf 'version: 1.0.2-beta+10\n' > "$T/verpre/pubspec.yaml"; printf 'version: 1.0.2-beta.1+10\n' > "$T/verpre1/pubspec.yaml"
expect "pubspec 1.0.2-beta+10 == xcconfig 1.0.2/10 (non-digits dropped)" 0 run_check CONFIGURATION=Release PODS_ROOT="$T/good" SRCROOT="$T/verpre/ios" FLUTTER_BUILD_NAME=1.0.2 FLUTTER_BUILD_NUMBER=10
expect "pubspec 1.0.2-beta.1+10 == xcconfig 1.0.2.1/10"          0 run_check CONFIGURATION=Release PODS_ROOT="$T/good" SRCROOT="$T/verpre1/ios" FLUTTER_BUILD_NAME=1.0.2.1 FLUTTER_BUILD_NUMBER=10
expect "pubspec 1.0.2-beta.1+10 vs xcconfig 1.0.2/10 -> fail"    1 run_check CONFIGURATION=Release PODS_ROOT="$T/good" SRCROOT="$T/verpre1/ios" FLUTTER_BUILD_NAME=1.0.2 FLUTTER_BUILD_NUMBER=10
# Known gaps (documented as findings; expected values reflect CURRENT behaviour so the harness is green until the script is patched):
expect "[gap] CONFIGURATION=Release but FLUTTER_BUILD_MODE=debug" "$(g 0 1)" run_check CONFIGURATION=Release FLUTTER_BUILD_MODE=debug PODS_ROOT="$T/good"
expect "[gap] both PODS_ROOT and SRCROOT unset -> raw 'unbound variable'"     1 run_check CONFIGURATION=Release

echo "== verify-ios-archive.sh =="
# Copy the script into a fake tree so ROOT/app/pubspec.yaml is under our control.
mkdir -p "$T/tree/store/scripts" "$T/tree/app"; cp "$VERIFY" "$T/tree/store/scripts/"; printf 'name: x\nversion: 1.0.0+8\n' > "$T/tree/app/pubspec.yaml"
mk_archive() { # mk_archive <dir> <ver> <build> <runner-marker-mode: good|nomacro|photosonly|none> [recaptcha: ok|noflag|flagtrue|noscheme|wrongscheme|noservice]
  local a="$1/Products/Applications/Runner.app"; mkdir -p "$a/Frameworks/App.framework"
  /usr/libexec/PlistBuddy -c "Add :CFBundleShortVersionString string $2" -c "Add :CFBundleVersion string $3" -c "Add :CFBundleIdentifier string com.han.rise" "$a/Info.plist" >/dev/null
  # 전화 인증 reCAPTCHA 복귀 경로(P46·P75) — 기본은 실제 앱과 같게: GoogleService-Info.plist 앱 ID에서 유도한 스킴 + 딥링크 스위치 끔.
  local rc_mode="${5:-ok}" scheme="app-1-773077624928-ios-3b39ab1c6c889eb0b0fb05"
  [ "$rc_mode" = noservice ] || /usr/libexec/PlistBuddy -c "Add :GOOGLE_APP_ID string 1:773077624928:ios:3b39ab1c6c889eb0b0fb05" "$a/GoogleService-Info.plist" >/dev/null
  [ "$rc_mode" = wrongscheme ] && scheme="app-1-773077624928-ios-00000000000000000000aa"   # 다른 Firebase 앱 ID의 스킴(P46 패키지명 변경 사고형)
  [ "$rc_mode" = noscheme ] || /usr/libexec/PlistBuddy -c "Add :CFBundleURLTypes array" -c "Add :CFBundleURLTypes:0 dict" -c "Add :CFBundleURLTypes:0:CFBundleURLSchemes array" -c "Add :CFBundleURLTypes:0:CFBundleURLSchemes:0 string $scheme" "$a/Info.plist" >/dev/null
  case "$rc_mode" in
    noflag)   ;;
    flagtrue) /usr/libexec/PlistBuddy -c "Add :FlutterDeepLinkingEnabled bool true" "$a/Info.plist" >/dev/null ;;
    *)        /usr/libexec/PlistBuddy -c "Add :FlutterDeepLinkingEnabled bool false" "$a/Info.plist" >/dev/null ;;
  esac
  printf 'https://rize-api-773077624928.asia-northeast3.run.app/v1\n+821000000000\nlocalhost\n' > "$a/Frameworks/App.framework/App"
  case "$4" in
    good)       printf 'extern const void *AVMediaTypeVideo; const char *s="requestAccessForMediaType:completionHandler:", *t="permissionStatus:", *u="AudioVideoPermissionStrategy"; void *f(void){return (void*)AVMediaTypeVideo;}\n' | xcrun clang -x c -c - -o "$a/Runner" ;;  # real Mach-O: strings + nm -u both work
    nomacro)    printf 'AudioVideoPermissionStrategy\ncheckPermissionStatus:\n' > "$a/Runner" ;;   # what 1.0(6) really looks like
    photosonly) printf 'AudioVideoPermissionStrategy\npermissionStatus:\nPhotoPermissionStrategy\n' > "$a/Runner" ;;  # PERMISSION_PHOTOS=1, camera OFF
    none)       : ;;
  esac
}
mk_archive "$T/arch_good"   1.0.0 8 good
mk_archive "$T/arch_old"    1.0.0 6 nomacro
mk_archive "$T/arch_photos" 1.0.0 8 photosonly
mk_archive "$T/arch_norunner" 1.0.0 8 none
V="$T/tree/store/scripts/verify-ios-archive.sh"
expect "good archive passes"                                0 bash "$V" "$T/arch_good"
# pubspec 해석은 빌드 가드와 같은 규칙(P79) — 숫자 든 주석이 번호에 섞이면 정상 아카이브를 거짓으로 막는다.
mkdir -p "$T/tree2/store/scripts" "$T/tree2/app"; cp "$VERIFY" "$T/tree2/store/scripts/"; printf 'name: x\nversion: 1.0.0+8 # 2026-10-18 출시\n' > "$T/tree2/app/pubspec.yaml"
expect "pubspec version with digit comment: good archive passes" 0 bash "$T/tree2/store/scripts/verify-ios-archive.sh" "$T/arch_good"
expect "old archive: version + camera both flagged, summary printed" 1 bash "$V" "$T/arch_old"
out=$(bash "$V" "$T/arch_old" 2>&1 || true); grep -q '2건 실패' <<<"$out" && echo "  ok   summary counts 2 failures (no early abort)" || { echo "  FAIL summary missing: $out"; fail=$((fail+1)); }
expect "[gap] PERMISSION_PHOTOS-only binary (false pass)"     "$(g 0 1)" bash "$V" "$T/arch_photos"
# reCAPTCHA 복귀 경로(P75): rc만 보면 다른 검사가 실패해도 초록이다 — 그 메시지로 **1건만** 실패하는지 본다.
expect_one() { # expect_one <label> <archive> <message-pattern>
  local out rc=0; out=$(bash "$V" "$2" 2>&1) || rc=$?
  if [ "$rc" = 1 ] && grep -q -- "$3" <<<"$out" && grep -q '1건 실패' <<<"$out"; then pass=$((pass+1)); printf '  ok   %-64s rc=%s\n' "$1" "$rc"
  else fail=$((fail+1)); printf '  FAIL %-64s rc=%s\n       %s\n' "$1" "$rc" "$(printf '%s' "$out" | tr '\n' ' ' | cut -c1-200)"; fi
}
for m in noflag flagtrue noscheme wrongscheme noservice; do mk_archive "$T/arch_rc_$m" 1.0.0 8 good "$m"; done
expect_one "deep link switch missing -> flagged (P75)"        "$T/arch_rc_noflag"      'FlutterDeepLinkingEnabled=없음'
expect_one "deep link switch true -> flagged (P75)"           "$T/arch_rc_flagtrue"    'FlutterDeepLinkingEnabled=true'
expect_one "reCAPTCHA scheme missing -> flagged (P46)"        "$T/arch_rc_noscheme"    'reCAPTCHA 복귀 스킴이 없다'
expect_one "scheme of another Firebase app ID -> flagged"     "$T/arch_rc_wrongscheme" 'reCAPTCHA 복귀 스킴이 없다'
expect_one "GoogleService-Info.plist missing -> flagged"      "$T/arch_rc_noservice"   'GOOGLE_APP_ID=없음'
before=$(ls "${TMPDIR:-/tmp}" | grep -c '^tmp\.' || true)
expect "[gap] Runner binary missing -> aborts before summary"   1 bash "$V" "$T/arch_norunner"
after=$(ls "${TMPDIR:-/tmp}" | grep -c '^tmp\.' || true)
echo "  info mktemp files in TMPDIR before=$before after=$after (delta>0 = RUNNER_STR leaked)"; [ "$after" -gt "$before" ] && { echo "  FAIL script leaks mktemp file"; fail=$((fail+1)); } || true

echo "== pipefail + '| grep -q' (P79) =="
# pipefail 스크립트에서 `생산자 | grep -q`는 grep이 찾자마자 끝나면 생산자가 SIGPIPE(141)로 죽어 **찾았는데 실패**가 된다 —
# verify-ios-archive.sh 카메라 검사가 마커가 다 있는 아카이브에서 부하 중 24회 중 2회 거짓 🚨(2026-10-18). 경합이라 시험으로는
# 못 잡으므로 모양을 막는다(P77에 이어 두 번째 — 기계 가드). grep -c 나 파일·here-string으로 받는다.
# `| head`도 같다(head가 먼저 끝난다) — `|| true`로 받는 줄만 허용. `||`(논리합)는 파이프가 아니다.
no_pipe_grep_q() {
  grep -q 'pipefail' "$1" || return 0
  local body; body=$(grep -vE '^[[:space:]]*#' "$1")
  [ "$(printf '%s\n' "$body" | grep -cE '(^|[^|])\|[[:space:]]*grep([[:space:]]+-[[:alnum:]-]+)*[[:space:]]+(-[[:alpha:]]*q[[:alpha:]]*|--quiet|--silent)([[:space:]]|$)')" -eq 0 ] &&
  [ "$(printf '%s\n' "$body" | grep -E '(^|[^|])\|[[:space:]]*head([[:space:]]|$)' | grep -cvF '|| true')" -eq 0 ]
}
for s in "$REPO"/store/scripts/*.sh "$REPO/store/screenshots/capture.sh" "$REPO/app/ios_ui_driver/run.sh"; do
  [ -f "$s" ] || continue
  expect "no '| grep -q' / '| head' under pipefail: ${s#"$REPO"/}" 0 no_pipe_grep_q "$s"
done
# 검사 자신을 검사한다(이 파일도 위 목록에 든다) — 시험 문자열이 모양에 걸리지 않게 파이프 문자를 변수로 넣는다.
lint_case() { printf 'set -euo pipefail\n%s\n' "$2" > "$T/lint_$1.sh"; no_pipe_grep_q "$T/lint_$1.sh"; }
P='|'
expect "lint catches 'nm | grep -qx'"            1 lint_case a "nm -u x $P grep -qx _X"
expect "lint catches 'cmd | grep -F -q'"          1 lint_case b "cmd $P grep -F -q x"
expect "lint catches 'cmd | head -1' (no || true)" 1 lint_case c "x=\$(cmd $P head -1)"
expect "lint allows 'a || grep -q x f'"           0 lint_case d "a $P$P grep -q x f"
expect "lint allows '| head -1 || true'"          0 lint_case e "x=\$(ls $P head -1 $P$P true)"

echo "== build-release.sh android (P79) =="
# 릴리스 빌드 도중 다른 곳(VSCode 저장 시 자동 pub get · flutter test/run)이 GeneratedPluginRegistrant를 개발용
# (integration_test 포함)으로 다시 쓰면 Gradle 컴파일이 깨진다(2026-10-18 실측·재현). 그 모양이면 한 번만 다시
# 빌드하고, 다른 실패는 다시 빌드하지 않는다. 가짜 flutter가 호출 횟수를 센다.
mkdir -p "$T/rel/store/scripts" "$T/rel/app/android" "$T/bin"; cp "$REPO/store/scripts/build-release.sh" "$T/rel/store/scripts/"
: > "$T/rel/app/android/key.properties"
printf '{"plugins":{"android":[{"name":"firebase_core","path":"/x/","native_build":true,"dependencies":[],"dev_dependency":false},{"name":"integration_test","path":"/y/","native_build":true,"dependencies":[],"dev_dependency":true}]},"dependencyGraph":[{"name":"integration_test","dependencies":[]}]}' > "$T/rel/app/.flutter-plugins-dependencies"
cat > "$T/bin/flutter" <<'STUB'
#!/bin/sh
n=$(( $(cat "$STUB_COUNT" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$STUB_COUNT"
r=android/app/src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java; mkdir -p "${r%/*}"
rel='      Log.e(TAG, "Error registering plugin firebase_core, io.flutter.plugins.firebase.core.FlutterFirebaseCorePlugin", e);'
dev='      Log.e(TAG, "Error registering plugin integration_test, dev.flutter.plugins.integration_test.IntegrationTestPlugin", e);'
case "$STUB_MODE:$n" in
  race:1|always_race:*) printf '%s\n%s\n' "$rel" "$dev" > "$r"; exit 1 ;;
  other:*)              printf '%s\n' "$rel" > "$r"; exit 1 ;;
  early:*)              exit 1 ;;   # pub 해석·인자 검증 실패 — registrant를 건드리기 전
  *)                    printf '%s\n' "$rel" > "$r"; exit 0 ;;
esac
STUB
chmod +x "$T/bin/flutter"
REL_REG="$T/rel/app/android/app/src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java"
run_rel() { # run_rel <stub-mode> <want-calls> — 스크립트 rc를 돌려주되 flutter 호출 횟수가 다르면 99
  local rc=0; rm -f "$T/rel/count"
  # 빌드 전 registrant = 개발용(평소 상태), 시각은 과거로 — 가짜가 같은 초에 다시 써도 -nt(bash 3.2는 초 단위)가 가르게.
  mkdir -p "${REL_REG%/*}"; printf '%s\n' '      Log.e(TAG, "Error registering plugin integration_test, dev.flutter.plugins.integration_test.IntegrationTestPlugin", e);' > "$REL_REG"
  touch -t 202001010000 "$REL_REG"
  STUB_MODE="$1" STUB_COUNT="$T/rel/count" PATH="$T/bin:$PATH" bash "$T/rel/store/scripts/build-release.sh" android > /dev/null 2>&1 || rc=$?
  [ "$(cat "$T/rel/count" 2>/dev/null)" = "$2" ] || return 99
  return "$rc"
}
expect "dev registrant after failed build -> one rebuild, ok"    0 run_rel race 2
expect "other build failure -> no rebuild"                       1 run_rel other 1
expect "failure before rewrite + dev registrant from before -> no rebuild" 1 run_rel early 1
expect "dev registrant twice -> stops after one rebuild"         1 run_rel always_race 2
expect "clean build -> single flutter call"                      0 run_rel ok 1
echo; echo "passed=$pass failed=$fail"; [ "$fail" -eq 0 ]
