---
id: P78
title: 배포 — P71~P76 백엔드(Cloud Run) · 어드민/Hosting 헤더 · Storage 규칙 + 배포 뒤 실측
status: 완료
domain: cross
created: 2026-10-17
completed: 2026-10-17
---

# P78 — 람이 "이번만" 허락한 운영 배포

## 목표 (람 요청)
- 2026-10-17 람: (배포가 아직 안 됐다는 확인 뒤) "내가 허락해줄게 이번만 진행해줘".
- 대상: P71~P76의 서버 변경 · 어드민 + `firebase.json` 헤더(`/` no-cache 포함) · `storage.rules`(P74 콘텐츠 타입 + 멀티센터 경로).

## 배포 전 상태 (읽기 전용 실측)
- 배포 소스 `backend/`·`admin/`·`firebase.json`·`storage.rules` = 푸시된 1ffd8ab 그대로(HEAD fd73045는 P77의 iOS 하네스 커밋 — 배포 대상 무변경).
- Cloud Run `rize-api`: 리비전 `rize-api-00033-gts`(2026-09-08) 트래픽 100% — **되돌림 지점**.
- Hosting: `/` `max-age=3600`, 보안 헤더 없음, 파일 날짜 2026-09-08.
- Storage 규칙: 2026-08-23 릴리스(`46e058eb…`) — **멀티센터 이전판**(회원 경로 `centers/rise/…` 고정). 사본
  `docs/temp/p76_logs/predeploy/storage.rules.deployed-2026-08-23`. 운영 신원 문서 8건 중 회원 4명 모두 `center_id`(rise) 있음 →
  새 규칙(`myCenterId()`)이 현재 회원 업로드를 막지 않는다. rise-2는 대표 계정만 있고 회원 없음.
- Firestore 규칙: 운영 = 저장소(초기 커밋 이후 무변경) → 배포 불필요.

## 진행 단계
- [x] 백엔드 배포 → `rize-api-00034-g6z` 100% · 시작 로그 `go=go1.26.9` · 스모크
- [x] Hosting 배포 — 1차 실패(firebase CLI 기본 계정 deogi@supercent.io에 권한 없음, **아무것도 안 올라감**) → 이번 명령에만
      `--account rizejoy91@gmail.com`(스크립트는 그대로, `bash -c` 안의 함수로 붙임) → 성공 · 스크립트 라이브 검증 통과
- [x] Storage 규칙 배포(`firebase --account rizejoy91@gmail.com deploy --only storage`) → 릴리스 `2284947b…` · 내용 = 로컬
- [x] 접속기록 새 필드 확인 · 배포 뒤 요청 상태 분포 · 기록 마감

## 결정 사항
- 순서: 서버(계약 제공) → 어드민 → 규칙(P73 원칙). 각 단계 뒤 읽기 전용으로 되읽고 다음으로.
- firebase CLI 계정: 전역 전환(`login:use`)은 이 프로젝트 폴더에 계정을 **영구로** 묶는다 — 람이 "이번만"이라 해서
  설정을 바꾸지 않고 명령 단위 `--account`로. (배포 스크립트 주석이 이 프로젝트 계정을 rizejoy91@gmail.com으로 적어 둠.)
- 위조 헤더 실측(직결이 클라이언트 XFF 뒤에 덧붙이는가)은 **안 했다** — 법정 보존 접속기록에 가짜 IP 줄 2개가 남으므로 별도 허락 대상.

## 변경 파일
- 코드 변경 없음(배포만) · 이 문서

## 검증 (전부 운영 읽기 전용 · 2026-10-17 00:36~00:44 UTC)
| 대상 | 배포 전 | 배포 뒤 |
|---|---|---|
| Cloud Run | `rize-api-00033-gts`(09-08) | **`rize-api-00034-g6z` 100%** · `go=go1.26.9` · ERROR 0 · 요청 200×21/401×3/404×4(00:44 기준 · 401은 내 무인증 스모크 · 404는 API 루트·favicon) · 5xx·429·400 0 |
| 스모크 | — | `/health` 200 · `/v1/public/business`·`/center` 200 · Hosting `/api/health` 200 · 무인증 `/v1/me`·`/api/v1/me` 401 `missing_token` |
| Hosting `/` | `max-age=3600` · 보안 헤더 없음 · 09-08 | **`no-cache`** · nosniff · X-Frame-Options DENY · Referrer-Policy · Permissions-Policy · 10-17 |
| Hosting 기타 | — | `/index.html` no-cache · `/assets/*` immutable · 법정 문서 200(1h + 보안 헤더) · `/api/v1/public/center` 5분 |
| Storage 규칙 | 08-23 `46e058eb…`(멀티센터 이전) | **10-17 `2284947b…` = 로컬 storage.rules** (myCenterId ×3 · image/(jpeg|png|webp)) |

**접속기록 새 필드 첫 실측**(IP 마스킹): 직결 `/v1/me` → XFF `사용자` 한 칸 · `peer_addr` 169.254.x.x · `ip_headers` [Forwarded] /
Hosting `/api/v1/me` → XFF `사용자, Google 에지(192.178.x.x)` · `peer_addr` 169.254.x.x · `ip_headers` [Forwarded, Fastly-Client-IP].
→ TCP 피어는 두 경로 모두 링크로컬(개인정보 아님 — P76 설계 가정 확인). `ClientIPFromXFF(goog.json + 169.254.0.0/16)`면 두 경로 모두
"사용자"가 나올 모양이다 — 남은 미지수는 직결에서 **클라이언트가 보낸 XFF**를 GFE가 덧붙이는지·덮어쓰는지 하나.

## 후속 작업
1. **실제 회원 토큰으로 체형사진 1장 업로드**(새 Storage 규칙 + 멱등 POST — 규칙 파일 주석 규약 "규칙을 바꾸면 실제 토큰으로 한 번
   올려봐라"). 이 세션엔 앱·회원 계정이 없어 확인 못 함 → 람(또는 실기기를 쓰는 P77 세션).
2. chi RealIP → `ClientIPFromXFF` 이전: 위 미지수 하나를 위조 헤더 실측 2회(람 허락 필요)로 닫으면 결정 가능.
3. PR·머지(P77 세션) · iOS 새 빌드 제출(P77).
4. 이 작업 기록(P78)은 커밋하지 않았다.

## 참조
- work_log/P76(후속 0·1 — 배포 명령·확인 항목) · P74(Hosting 헤더·Storage 규칙 근거) · 메모리 ptdesk-deploy-commands-blocked
