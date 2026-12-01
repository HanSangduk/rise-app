---
id: P79
title: 1.0.2(10) 릴리스 빌드 실패 2건 — Android registrant 경합 · iOS pbxproj 버전 리터럴과 낡은 Generated.xcconfig · 아카이브 검사 거짓 경보
status: 완료
domain: cross
created: 2026-10-18
completed: 2026-10-18
---

# P79 — 1.0.2(10) 릴리스 빌드 실패 2건

## 목표 (람 요청)
- "bash store/scripts/build-release.sh android 했는데 아래와 같이 실패했어 확인 부탁해"
  (`GeneratedPluginRegistrant.java:59: error: package dev.flutter.plugins.integration_test does not exist`)
- "ios도 archive 했는데 [check_release_target] project.pbxproj에 FLUTTER_BUILD_NAME/FLUTTER_BUILD_NUMBER 리터럴이 박혀 있다 … 이렇게 실패했어"
- (도중) IPA 내보내기 오류 붙여넣기 — "PLA Update available … No signing certificate "iOS Distribution" found" + "제대로 /ram-verify-loop 해서 수정하고 있는거 맞아? 왜 계속 이렇게 실패하는거지?"

## 결정 사항

### 실패마다 원인이 달랐다
| 실패 | 원인 | 처리 |
|---|---|---|
| Android `integration_test does not exist` | 빌드 도중 다른 곳의 `flutter pub get`(VSCode 자동 실행 등)이 registrant를 개발용으로 덮음 | 재현 → 스크립트가 감지해 1회 재빌드 |
| iOS 리터럴 가드 | Xcode General 탭에서 버전 수정 — 배경은 낡은 Generated.xcconfig(1.0.1/9) | 리터럴 6줄 제거 + 낡은 xcconfig 버전 가드 신설 |
| (직접 찾음) 아카이브 검사 카메라 🚨 | 검사 스크립트 결함 — `pipefail` + `nm \| grep -q` SIGPIPE | `grep -c`로 교체 + 모양 금지 린트 |
| IPA 내보내기 | Apple 개발자 계정의 새 약관(PLA) 미동의 → 배포 인증서 접근 차단 | **람 몫**(코드로 못 고침) |

### Android — registrant 경합
- `flutter build appbundle --release`는 verify 단계에서 `GeneratedPluginRegistrant.java`를 **릴리스용**으로 쓴다
  (flutter_tools `flutter_plugins.dart` `injectPlugins(releaseMode: true)` → dev_dependency 제외). 릴리스 Gradle엔 integration_test
  모듈 자체가 없다(`PluginHandler.kt:115`). `flutter pub get`은 `packages.dart:391`
  `ignoreReleaseModeSinceItsNotABuildAndHopeItWorks = false`로 **개발용**을 쓴다(`flutter test/analyze/run`도 debug라 같다).
  `flutter assemble`(Gradle·Xcode가 부르는 것)은 `shouldRunPub`이 거짓이라 registrant를 건드리지 않는다(`flutter_command.dart` 2004).
- 람 환경 파일 시각: pubspec 10:51:26 → pub get 흔적(`.dart_tool/version`·`package_graph.json`) 10:51:56 → registrant 10:52:04(개발용으로
  덮임) → package_config 10:52:07. 덮은 프로세스는 로그가 없어 **추정**(VSCode 자동 pub get 유력), 기전은 재현으로 **확정**.
- 재현: 개발용 registrant 상태에서 빌드 → 릴리스용으로 다시 써진 직후 `flutter pub get` → 람과 **같은 오류·같은 59번 줄**(11:12 race2).
  조용할 때는 같은 스크립트가 통과(81초).
- 수리: `build-release.sh android` — 실패했고 registrant에 dev 플러그인(`.flutter-plugins-dependencies`에서 읽음)이 있고 **빌드 전 시각보다
  새것**(이번 빌드 도중 다시 써짐, `touch -r` 사본과 `-nt`)이면 이유를 알리고 한 번만 다시 빌드. 개발용 registrant로는 릴리스가 컴파일되지
  않으므로 재시도가 잘못된 AAB를 낼 길은 없다.
- 반박 검토 MEDIUM 반영: 처음엔 "registrant에 dev 플러그인"만 봤는데, 개발 중엔 registrant가 원래 개발용이라 verify 전 단계 실패
  (pub 해석·인자 검증)도 경합으로 오진·재빌드했다 → 시각 조건 추가. 실제 도구로 확인: 모르는 플래그로 실패시키면 flutter 1회 · 재빌드 0.

### iOS — 리터럴과 낡은 Generated.xcconfig
- `xcodebuild -showBuildSettings`(Release) 실측: FLUTTER_BUILD_NAME=1.0.1 · NUMBER=9 — Generated.xcconfig가 10-17(P77 복원) 그대로라
  pubspec 1.0.2+10을 몰랐다. 그래서 람이 General 탭에서 고쳤고 리터럴을 P73 가드가 막았다(가드는 제대로 동작).
- **빈칸**: 리터럴만 지우고 Xcode에서 다시 Archive하면 조용히 1.0.1(9)로 나갈 자리였다(P60과 같은 부류). → `check_release_target.sh`에
  Release 한정 버전 신선도 검사: `SRCROOT/../pubspec.yaml` `version:`과 `FLUTTER_BUILD_NAME/NUMBER`를 flutter_tools의 iOS 정규화
  (`validatedBuildNameForPlatform` — 숫자·점만)로 맞대 다르면 실패 + 복구 명령. 주석은 먼저 걷는다(숫자 든 주석이 번호에 섞임).
- **실제 Xcode에서 확인**: Generated.xcconfig를 1.0.1/9로 바꿔 `xcodebuild … -configuration Release build` → 가드 메시지로 `BUILD FAILED`(rc 65),
  복원 뒤 실값(1.0.2/10)으로는 `OK`. `flutter build ipa`(build-release.sh ios)로 만든 아카이브 = 1.0.2 (10).

### 아카이브 검사 거짓 경보(직접 찾음)
- 1.0.2(10) 아카이브에 `verify-ios-archive.sh`가 "permission_handler 카메라 구현이 바이너리에 없다 🚨"(P67 리젝 부류) — 그러나 마커
  `requestAccessForMediaType:completionHandler:`·`_AVMediaTypeVideo`가 Runner에 **실제로 있다**. `set -euo pipefail` 아래 `nm -u | grep -qx`:
  grep이 찾자마자 끝나면 nm이 SIGPIPE(141)로 죽고 pipefail이 실패로 바꾼다. 단독 40회 0건, **병렬 부하 24회 중 2회** 거짓 실패 →
  `grep -c`로 교체 후 **48회 0건**. 같은 모양(`| grep -q`·`| head`)을 하네스 린트로 막음(P77에 이어 두 번째 — 기계 가드).
  형제: `capture.sh` `grep | head -1` → `grep -m1`. 아카이브 검사의 pubspec 해석도 빌드 가드와 같은 규칙으로.

### IPA 내보내기 — 람 몫
- 내 셸의 `flutter build ipa`: 아카이브 성공 · exportArchive "No Account for Team "Sangduk Han" / No signing certificate "iOS Distribution"".
  람 쪽 같은 단계: "Unable to process request - PLA Update available … agree to the latest Program License Agreement" — 새 약관 미동의로
  Apple이 멤버십 자원(배포 인증서·프로파일)을 막은 것. 약관 동의는 계정 소유자만 할 수 있다.

### 안 한 것
- 빌드 전 다른 flutter 프로세스 대기(빌드 뒤에 시작되는 pub get은 못 막음 — 재시도가 덮는다) · Flutter 자체 수정(flutter/flutter#163774 TODO).
- AAB 신선도 검사(Ctrl-C 시 flutter가 0으로 끝나 옛 경로를 출력할 수 있음 — 반박 검토 LOW): Gradle이 입력이 같으면 AAB를 다시 쓰지 않아
  (11:08:57 이후 성공 빌드 2회에도 그대로 — 실측) 정상 빌드를 거짓으로 막는다.

## 진행 단계
- [x] Android 원인 확정(파일 시각 + flutter_tools 소스 + 실패 재현)
- [x] Android 가드(1회 재시도, 빌드 도중 다시 써진 경우만) + 실제 경합에서 재시도로 통과 + 실제 조기 실패에서 재시도 안 함
- [x] iOS 리터럴 제거 · 버전 신선도 가드 · 실제 Xcode 빌드에서 막힘/통과 확인
- [x] 아카이브 검사 거짓 경보 수리 · 린트
- [x] opus 반박 1라운드(CRITICAL·HIGH 0 · MEDIUM 1 · LOW 4) 반영 · 변이 12/12

## 변경 파일
- `store/scripts/build-release.sh` — `dev_registrant_written_since` + 실패 시 1회 재빌드
- `app/ios/scripts/check_release_target.sh` — 버전 신선도 검사(iOS 정규화)
- `store/scripts/verify-ios-archive.sh` — 카메라 검사 `grep -c` · URL 스킴 검사 `grep -c` · pubspec 해석 정렬
- `store/screenshots/capture.sh` — `grep | head -1` → `grep -m1`
- `store/scripts/test-build-guards.sh` — 33 → 59(버전 신선도 8 · 아카이브 pubspec 주석 1 · 린트 12 · Android 재시도 5)
- `store/README.md` — 버전은 pubspec 한 줄 · Android 경합 · 가드 설명의 "Release/Profile" 정정(Profile은 검사 안 함)
- `app/ios/Runner.xcodeproj/project.pbxproj` — 람이 넣은 리터럴 6줄 제거(HEAD와 동일, diff 없음)
- `app/pubspec.yaml` — 람의 1.0.2+10 그대로

## 검증
| 항목 | 결과 |
|---|---|
| Android 조용한 빌드 | 통과 81초 · AAB `versionName=1.0.2` `versionCode=10`(bundletool) · integration_test 0 |
| Android 경합 재현(수정 전) | 실패 — 람과 같은 오류 |
| Android 경합(수정 후) | ⚠ 안내 → 재빌드 → 통과 |
| Android 조기 실패(수정 후, 실제 flutter) | flutter 1회 · 재빌드 0 · rc 1 |
| iOS 아카이브 | 1.0.2 (10) · 아카이브 검사 ✅ 전 항목 |
| 버전 가드 실제 Xcode | 낡은 1.0.1/9 → BUILD FAILED(rc 65) · 실값 → OK |
| 아카이브 검사 거짓 경보 | 수정 전 부하 24회 중 2 · 수정 후 48회 0 |
| 하네스 | 59/59 (bash 5 · /bin/bash 3.2) · 고치기 전 스크립트로는 새 시험 4건 FAIL |
| 변이 | 12/12 KILLED(I1 I2 I3 I6 · A1 A2 A3 A4 · V1 P1 C1 L1) — 1차에서 I3·I4 생존 → 주석 시험 보강 · 죽은 코드(tr) 제거 |

- 확인 못 함: 11:14:29에 내 iOS 빌드와 별개로 실제 flutter 개발 모드 명령이 registrant를 개발용으로 다시 썼다(직후 package_config 11:14:30 —
  람의 10:52 흔적과 같은 순서). VSCode Flutter 데몬은 11:06 시작, 데몬 자체는 pub get을 안 한다 — 어느 프로세스인지 못 가림. 재시도 가드가 덮는다.
- 확인 못 함: IPA 내보내기 · 스토어 업로드(람 계정 필요).

## 후속 작업 (람)
1. developer.apple.com/account 로그인(계정 소유자) → 새 Program License Agreement 동의.
2. `cd app && xcodebuild -exportArchive -archivePath build/ios/archive/Runner.xcarchive -exportOptionsPlist build/ios/ipa/ExportOptions.plist -exportPath build/ios/ipa -allowProvisioningUpdates`
   (아카이브는 검사 통과본) 또는 처음부터 `bash store/scripts/build-release.sh ios`.
3. Android: `app/build/app/outputs/bundle/release/app-release.aab`(1.0.2/10) Play Console 업로드.
- 추가(같은 날): 업로드 시도에서 "You do not have required contracts to perform an operation" — 403 CONTRACT_NOT_VALID, 같은 약관 미동의
  (계정 소유자만 동의 가능 · 반영 지연 가능). 인앱결제 패키지 0이라 유료 앱 계약은 필요 없다. 업로드 경로: 스크립트로 만든 아카이브를
  `open app/build/ios/archive/Runner.xcarchive` → Organizer › Distribute App › App Store Connect(아카이브는 스크립트, 업로드는 Xcode)
  또는 IPA 내보내기 → Transporter.
- 람이 약관 동의 완료(Apple 메일 "You have signed … Apple Developer Program License Agreement, Team: Sangduk Han (ZG9DP757ZM)").
  App Store Connect의 "계약 업데이트" 안내는 동기화 지연으로 남을 수 있다. 이 맥엔 Apple Development 인증서만 있고 배포 인증서는 없다 —
  9/5 마지막 성공 내보내기가 `Cloud Managed Apple Distribution`(만료 2027-06-05)을 썼으므로 새로 만들 필요 없음.
- 정정: 내 셸의 내보내기 실패를 "셸이 Xcode 계정에 접근 못 해서"로만 봤다 — 람 쪽 로그로 진짜 막힌 이유(PLA)가 드러났다.

## 참조
- P60(Xcode Organizer 직접 아카이브 금지) · P67(카메라 매크로 리젝) · P73(버전 리터럴 가드) · P77(pipefail+grep -q 첫 사례 · 하네스 빌드가 남긴 상태)
