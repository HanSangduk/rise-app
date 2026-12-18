---
id: P80
title: 서버 다운(11/21~12/01) 원인 = GCP 결제 계정 닫힘(무료 체험 만료) · 자가복구 재검토 · 다운 중 요청 복구(재시도·멱등 키·복구 감지·외부 감시)
status: 완료
domain: cross
created: 2026-12-01
completed: 2026-12-02
---

# P80 — 서버 다운 원인 교차검증 + 복원력 개선

## 목표 (람 요청)
- "비공개 테스트 14일하고 프로덕션 올렸는데 반려당했거든? 앱 실행해보니까 서버가 죽었는지 실행이 안되던데 서버 왜 죽었지?"
- "서버는 죽으면 다시 살아나도록 작업 해두지 않았나?"
- "교차 검증 및 검토 그리고 자문자답 … 서버가 죽어도 바로 살아나고 다운 된 동안 들어온 요청들도 살아났을 때 정상 동작할 수 있도록 최적화 및 개선"
- (도중) "firebase가 blaze에서 spark 요금제로 내려가면서 서버가 죽은거 같은데 맞아?" → "다시 blaze 요금제로 올려뒀어"

## 결정 사항

### 근본 원인 (실측, 2026-12-01)
| 증거 | 값 |
|---|---|
| 사용자 경로·원본 | `web.app/api/health`·`run.app/health` 모두 503 HTML("not available yet") |
| `gcloud billing projects describe` | `billingEnabled: false`, 계정 `01FF6F-…` **open: false** |
| 첫 "billing is disabled" 로그 | **2026-11-21T07:47Z (16:47 KST)** — 직전 정상 요청 07:35Z |
| 프로젝트 생성 | 2026-08-22 → 91일 = **무료 체험 90일 만료** |
| 공식 규정 | 체험 종료 → 리소스 중지, **30일 유예 후 영구 삭제**(docs.cloud.google.com/free/docs/free-cloud-features) → 시한 ≈ 12/21 |
| 데이터 | Firestore(default, 삭제 보호·PITR 켜짐) 컬렉션 조회 가능, Storage 버킷 메타 200 — 아직 살아 있었다 |
| 알림 | uptime check 2종·알림 정책 2종 정상 작동 중이었으나 채널이 사업용 메일(riz***@gmail.com) 하나뿐 → 10일간 아무도 못 봄 |

- 람의 "Blaze→Spark 강등" 관찰은 **같은 사건의 Firebase 쪽 모습**이다(Blaze = 활성 결제 계정 연결). Cloud Run은 결제 없이는 못 돈다.
- 12/01 람이 새 결제 계정 "Firebase 결제"(0155B7-…)를 연결 → `billingEnabled: True` 확인. 14:42Z 인스턴스 기동·/health 200 1회, 이후 한동안 빠른 503 재발(전파 지연 추정).

### "자가복구 해두지 않았나?" — 해 뒀다, 그러나 이번 장애 종류는 못 막는다
- P35 자가복구는 실재·작동: liveness probe(/healthz 30s×3, 리비전 00034에 설정됨), 크래시 자동 재기동, 기동 실패 리비전 트래픽 차단.
- 그 모두가 **플랫폼이 인스턴스를 띄워 줄 때**만 동작한다. 결제가 꺼지면 Cloud Run이 기동 자체를 거부한다 — 코드·probe로 고칠 수 없는 계정 층 장애.
- 그래서 이번 작업의 축은 ① **사람에게 빨리 닿는 감지**(외부 감시·결제 전용 알림·런북) ② **복구 순간의 자동 정상화**(클라 재시도·복구 감지·멱등 키).

### 해석 갈림(자문자답 10) — "다운 동안 들어온 요청도 살아났을 때 정상 동작"
- 택한 해석: 짧은 다운(재시작·콜드스타트·배포, 수 초~20초)은 **자동 재시도로 사용자 모르게** 성공시키고, 긴 다운은 화면이 **복구를 감지해 저절로 다시 불러오며**, 재시도·재클릭이 **중복 부수효과를 만들지 않게** 서버가 멱등 키로 막는다.
- 안 한 것: 긴 다운 동안의 변경 요청을 저장해 뒀다 나중에 몰래 재생(아웃박스). 체크인(QR ±30분 창)·예약(특정 슬롯 정원)·전자서명은 몇 시간 뒤 재생하면 **틀린 결과**가 된다. 사용자가 보는 앞에서 20초 안에 끝내거나, 실패를 명확히 알리고 재클릭을 안전하게 만드는 쪽이 맞다.

### 설계 (교차검증 후 확정)
- 서버: `Idempotency-Key` 옵트인 미들웨어(auth 뒤, POST/PUT/DELETE, uid별 격리, 지문=method+정규화 path+body, 2xx만 24h 저장, 60s lease, 처리 중 409+Retry-After, 키 재사용 422, 저장소 장애 503) · 일시 저장소 오류(gRPC Unavailable 등) → 503 `temporarily_unavailable` + Retry-After · /health degraded에 Retry-After · CORS 허용/노출 헤더. 계약 v2.40.
- 앱: 재시도 인터셉터(GET/HEAD/PUT/DELETE 항상, POST는 키 있을 때만, 0.5s→4s 지터·Retry-After 5s 상한·4회·총 20s) · 자동 멱등 키 + 지문 기억(일시 실패 뒤 10분 재사용) · `ServiceUnavailableFailure`(프로바이더 재시도 안 함 — 증폭 방지) · `serverRecoveryProvider`(장애 중에만 /health 탐침 3·6·12·24·30s, resume 즉시) · `RiseErrorView`가 복구 epoch에 자동 재시도 + "연결되면 자동으로 다시 불러와요" · 로그인 상태 토큰 실패는 요청 보류(서버 401 → 강제 로그아웃 방지).
- 어드민: Hosting HTML 502/503/504를 transport(재시도 금지)가 아니라 `upstreamDown`(일시)으로 재분류 — **11/21에 자동 재시도·복구가 전부 꺼졌던 원인** · 변경 요청 멱등 키 + 지문 기억 · 변경 재시도는 "서버가 안 받았거나 중복을 막는 게 확실할 때만"(오프라인 status 0은 재시도 안 함) · 복구 감지 + 실패 조회만 재실행 + 연결 배너.
- 배포 순서 가드: `deploy-hosting.sh` 1-b — 백엔드 CORS 프리플라이트에 Idempotency-Key가 없으면 어드민 배포 중단(구서버 + 신어드민 = 응답 잃은 결제 이중 기록).
- 감시: `.github/workflows/uptime.yml`(GCP 밖, cron 30분 — **정정(P81): 실제 실행은 하루 2.25회·최대 간격 26.8시간, GitHub가 예약 실행을 버린다**, 두 경로, 3회 재확인, 실패 시 GitHub 메일/모바일) · `setup-billing-alert.sh`(로그 "billing is disabled" → 원인 그대로 알림, 추가 메일 채널) · `setup-monitoring.sh` 런북 0번 = 결제 확인.

### 대표 검토에서 직접 고친 것(에이전트 산출물 위)
- **평문 초기 비밀번호 저장 회귀**: POST /staff·/admin/centers 응답의 `initial_password`가 idempotency_keys에 24h(TTL 미설정 시 영구) 남을 뻔 → 두 라우트 저장 제외 + 비밀번호 필드 파일 집합을 잠그는 시험.
- **영구 토큰 실패를 일시 장애로 오분류**: 계정 정지·삭제·토큰 폐기(user-disabled 등)가 20s 재시도 후 "연결 불가"로 멈춰 로그인으로 못 가던 경로 → 신원 상실 코드는 종전 401 경로로.
- **멱등 키 기억 수명**: autoDispose dio에 붙어 화면 전환 사이 사라질 수 있음 → 앱 수명 provider로.

### 반박 라운드 1 (새 컨텍스트 refuter, 재현 시험 2개 작성) → 2차 수정
| # | 심각도 | 지적 | 판정 | 조치 |
|---|---|---|---|---|
| 1 | HIGH | 핸들러가 일부 커밋 뒤 일시 오류 503 → 서버는 키를 풀고 클라가 같은 키로 자동 재시도 → **재실행**(CreateRecurring 규칙 2개 재현) | 확인 | 앱·어드민: POST의 **JSON 5xx는 자동 재시도 안 함**(핸들러가 안 돌았음이 확실한 전송 실패·비JSON 5xx·409 처리중·429만) · 계약 v2.40 ② 단서 |
| 2 | HIGH | 어드민 재클릭이 새 키 — 회원 등록 동의 시각·결제 수납 시각이 클릭마다 새로 찍혀 지문이 바뀜 → 중복 회원 | 확인(Members.tsx:1392·1635) | 첫 제출 시각을 ref로 고정(창이 닫히면 새 시각) · 형제 전수 grep: 본문에 클릭 시각을 넣는 곳은 이 둘뿐 |
| 3 | HIGH | 배포 가드가 운영 CORS에 web.app이 없어 항상 실패 | **오탐** — 운영 `CORS_ORIGINS`에 `https://rize-218c1.web.app` 있음(read-back) | 없음 |
| 4 | MEDIUM | Complete 실패 시 "Release보다 안전" 주석이 틀림 — 60s 뒤 인수 → 재실행(회원 2명 재현) | 확인 | Complete 3회 재시도 + 주석 정정 + 시험(`TestIdempotencyCompleteRetriesTransientFailure`) |
| 5 | MEDIUM | A→B→A: 응답 잃은 예약 → 취소 → 같은 슬롯 재예약에 옛 키 → 옛 성공 재생 | 확인 | 앱·어드민: 변경 요청 성공 시 기억 전부 비움 |
| 6 | MEDIUM | guardApi 밖 provider(myProfile)의 raw DioException → Riverpod 기본 10회 × 인터셉터 5회 | 확인 | appRetry: 일시적 DioException → 재시도 안 함 |
| 7 | MEDIUM | 저장 응답에 개인정보 사본, 탈퇴 파기가 이 컬렉션을 안 훑음, TTL 수동 | 확인 | 보존 24h → **1h** · TTL 정책 배포 때 적용 · 남는 것은 "후속 작업"에 |
| 8 | MED-LOW | 복구 루프 깜빡임 백오프 없음·탐침 지터 없음 | 확인 | 복구 후 60s 안 재장애면 2^flaps배(5분 상한) · ±20% 지터(앱·어드민) |
| 9 | MED-LOW | context.DeadlineExceeded → 503이 어드민 변경 3회 재시도 유발 | #1 조치로 해소(변경은 JSON 503 재시도 안 함) | — |
| 10 | LOW-MED | 구 리비전 롤백 시 키 무시 → 중복 | 확인 | 계약·런북·uptime 요약에 "롤백은 v2.40 이상 리비전으로" |
| 11 | LOW | 429도 Reserve 비용 · 접속기록 라우트 `/v1/*` | 수용 | 기록만 |
- 라운드 합계: CRITICAL 0 · HIGH 3(1 오탐) · MEDIUM 4 · 그 밖 4 → 오탐 1 외 전건 조치. 반박자가 "확인했고 문제없음"으로 남긴 것: chi Timeout 동기(lease 중 인수 불가), 자동 재시도 간 지문 불일치 없음, uid 격리·키 추측 불가, 비밀 라우트 목록 완전, Firestore 트랜잭션, 구클라 무변경, 401 비재시도, uptime 가짜 초록 없음.

## 진행 단계
- [x] 실측·근본 원인(결제 계정 닫힘) · 공식 규정(30일 삭제) 확인
- [x] 관점별 조사 2갈래(앱 장애 동작 / 백엔드 멱등·복원력) + 인프라 직접 조사 → 교차검증
- [x] 구현: 백엔드(에이전트) · 앱(에이전트) · 어드민·감시·런북(대표)
- [x] 대표 검토 보강 3건 + 변이 검사
- [x] 반박 라운드 1 → 2차 수정(서버·어드민 대표, 앱 에이전트) + 변이 검사
- [x] 결제 재활성(람, 새 결제 계정 "Firebase 결제") 뒤 실서버 복구 확인 — 12/1 15:09:41Z부터 12회 연속 정상
- [x] 커밋 ① P78·P79(다른 세션 완료분, 동의 받음)
- [x] 커밋 ② P80(73dc228) · 푸시 · PR #1 생성
- [x] 배포(람 승인 "배포도 다 진행 부탁해 승인할테니까"): 백엔드 → TTL → 어드민 → 알림
- [x] PR #1 머지(723a2c7) → main에 uptime 워크플로 활성 · 수동 1회 실행 성공
- [x] 앱 1.0.3+11 AAB 빌드·검증 → 플레이 콘솔 비공개 테스트 업로드는 람(이 세션엔 웹 조작 도구가 없다)

### 배포 기록 (2026-12-01 UTC)
| 단계 | 결과 | 확인 |
|---|---|---|
| Cloud Run | `rize-api-00035-qnd` 100% (되돌림 지점 `00034-g6z` — 단 v2.40 이전이라 재시도 중복 주의) | env 6종·liveness /healthz 30s·512Mi·maxScale 20 보존(read-back) · /health 200 · web.app/api/health 200 · /v1/me 401 · 프리플라이트 Allow-Headers에 Idempotency-Key·Expose-Headers(새 코드 실호출) · 새 리비전 ERROR 0 |
| Firestore TTL | `idempotency_keys.expires_at` **ACTIVE** | gcloud 응답 |
| Hosting | 배포 순서 가드 통과 → 릴리스 config·공개 API 200·인증 401 | 라이브 번들 `index-Xhxy3RIz.js`에 Idempotency-Key·idempotency_in_progress·배너 문구 각 1 |
| 알림 | "rize 결제 비활성 감지" 생성 · 기존 2종 런북 갱신 | 스크립트 되읽기(정책 켜짐·런북 일치) |
| GitHub | PR #1 머지 · uptime 워크플로 active · 수동 실행 run 46678601414 success(두 경로 200 ok) | gh run view |
| 앱 | `app-release.aab` 1.0.3(11) · com.han.rise · 업로드 키 서명(CN=Rize) · 87.2MB · sha256 69a0c0dc… | merged manifest versionCode 11 · libapp.so에 Idempotency-Key·idempotency_in_progress·retry_attempt |
- 푸시·PR·머지는 저장소 소유 계정 HanSangduk 토큰을 **명령 1회 한정**(`git -c credential.helper=…`, `GH_TOKEN=`)으로 썼다 — gh 활성 계정(SC-Deogi, 읽기 전용)과 git 설정은 건드리지 않았다.

## 변경 파일
- backend/internal/api/idempotency.go(신규) · idempotency_test.go(신규) · router.go · util.go · health.go
- backend/internal/store/store.go · memory.go · firestore.go · conformance_test.go
- docs/API계약_v1.md (v2.40 절)
- app/lib/core/network/retry_interceptor.dart(신규) · idempotency_keys.dart(신규) · server_recovery.dart(+.g, 신규) · dio_client.dart(+.g) · api_result_guard.dart
- app/lib/core/result/failure.dart · retry_policy.dart · app/lib/core/widgets/rise_error_view.dart
- app/test/core/network/{scripted_adapter, retry_interceptor_test, idempotency_keys_test, api_result_guard_unavailable_test, id_token_seam_test, server_recovery_test, dio_identity_and_key_lifetime_test}.dart(신규) · test/core/widgets/rise_error_view_recovery_test.dart(신규) · test/core/result/retry_policy_test.dart · test/core/widgets/state_view_parity_test.dart · test/core/network/auth_expiry_test.dart
- admin/src/lib/resilience.ts(신규) · admin/src/lib/api.ts · admin/src/main.tsx · admin/src/components/ConnectionBanner.tsx(신규) · admin/tests/resilience.test.ts(신규)
- deploy-hosting.sh · setup-monitoring.sh · setup-billing-alert.sh(신규) · .github/workflows/uptime.yml(신규)
- (2차) admin/src/features/Members.tsx · backend 멱등 보존 1h·Complete 재시도 · 앱 retry_interceptor·idempotency_keys·retry_policy·server_recovery + 시험

## 검증
| 항목 | 결과 | 출처 |
|---|---|---|
| 백엔드 `go build/vet/test ./...` | api·config·domain·store ok | 대표 재실행 |
| Firestore 에뮬레이터 적합성(멱등 4건, 동시 8 → 선점 1) | PASS | 대표 재실행(JDK21) |
| 앱 `flutter analyze` / `flutter test` | 0건 / **1632 통과**(전 1617) | 대표 재실행 |
| 어드민 `tsc` ×2 / `vite build` / `node --test` | rc 0 / rc 0(번들에 Idempotency-Key) / 11 통과 | 대표 실행 |
| P79 빌드 가드 하네스 | 59/59 | 대표 재실행 |
| uptime 탐침 스크립트 | 정상 0 · 부분 장애 1 · 실제 다운(운영 503) 1 | 대표 실행(가짜 서버 + 운영) |
| setup-billing-alert.sh `--dry-run` | 조회만, bash 3.2 빈 배열 버그 잡아 고침 | 대표 실행 |
| 배포 가드 판정 | 지원/구서버/확인불가 3갈래 + 운영(다운) → 확인불가 | 대표 실행 |
| 운영 복구 | 12/1 15:09:41Z부터 health 200 · web.app/api 200 · /v1/me 401 연속 12회 | 대표 실측 |

### 변이 검사 (고친 것을 되돌려 새 시험이 그 이름으로 빨개지는가)
| 변이 | 잡은 시험 | 결과 |
|---|---|---|
| 비밀 응답 라우트 제외 끔 | TestIdempotencySkipsSecretResponseRoutes(Reserve 5회) | KILLED |
| Complete 1회만 | TestIdempotencyCompleteRetriesTransientFailure(409) | KILLED |
| 미들웨어 통과 처리 | 멱등 시험 6건 | KILLED(에이전트) |
| writeErr 일시 오류 매핑 끔 | 3건 | KILLED(에이전트) |
| 앱 키 기억을 dio마다 | 키 수명 시험 | KILLED |
| 앱 신원 상실 catch 제거 / 술어 false | 배선 시험 / 코드 시험 | KILLED |
| 어드민 temporarily_unavailable 재시도 복원 · 성공 시 비움 제거 · 깜빡임 무력화 · 지터 제거 | 각 이름의 시험 | 4/4 KILLED |
| 앱 A1~A4 되돌림 | 각 이름의 시험 | 4/4 KILLED(에이전트) |
| 재시도 인터셉터 통과 처리 · epoch 리스너 제거 · 토큰 거절 끔 | 각 시험 | KILLED(에이전트) |

## 후속 작업
- **확인 못 한 것(수단 부재)**: 결제가 꺼진 프로젝트에서 GCP 로그 알림이 실제로 나가는지(재현하려면 결제를 다시 꺼야 함) · iOS가 실제로 던지는 FirebaseAuth 오류 코드 목록 · 어드민 Members.tsx 시각 고정은 UI 시험 러너가 없어 코드로만 확인.
- **안 한 것(결정)**: 긴 다운 동안의 변경 요청 저장·나중 재생(아웃박스) — 체크인·예약·서명은 늦게 재생하면 틀린다 · min-instances=1(가용성 문제 아님, 비용) · 탈퇴 시 idempotency_keys 즉시 파기(사본은 1h + TTL 지연 안에 자동 삭제 — 개인정보 검토가 즉시 파기를 요구하면 owner 필드 + 파기 훅으로 다시 연다) · 남의 provider(myProfile) guardApi 리팩터(재시도 증폭은 appRetry로 막음).
- **다시 열 조건**: 운영 로그 `idempotency complete failed after retries`가 한 번이라도 찍히면 Complete를 트랜잭션 안으로 옮기는 설계 재검토 · uptime 워크플로가 "60일 무활동"으로 꺼졌다는 메일.
- 람 몫: Gmail rizejoy91 → 평소 메일 전달 설정(구글 결제·체험 종료 안내가 그 메일로 온다) · 필요하면 `./setup-billing-alert.sh 평소메일@…`로 모든 rize 알림에 메일 추가 · 앱 1.0.3+11 비공개 테스트 트랙 업로드 → 약 14일 실사용 → 프로덕션 재신청.

## 참조
- 반려 안내: https://support.google.com/googleplay/android-developer/answer/14151465 (12명·14일 연속, 기능 안정성·테스터 참여도)
- 무료 체험 종료 규정: https://docs.cloud.google.com/free/docs/free-cloud-features · https://support.google.com/cloud/answer/7006543
- Storage 기본 버킷 Blaze 필수(2026-02-03~): https://firebase.google.com/docs/storage/faqs-storage-changes-announced-sept-2024
- P35 자가복구(setup-selfheal.sh) · 감시(setup-monitoring.sh)
