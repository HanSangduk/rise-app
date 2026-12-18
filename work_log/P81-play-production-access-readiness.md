---
id: P81
title: 플레이 프로덕션 액세스 신청 전 점검 — 테스터 참여 실측 · 법정 문서가 서버 다운에 «초안»으로 보이던 구조 수리 · 데이터 보안·심사 노트·감시 서술 정정
status: 완료
domain: cross
created: 2026-12-18
completed: 2026-12-19
---

# P81 — 프로덕션 액세스 신청 전 점검

## 목표 (람 요청)
- "프로덕션 액세스 신청 신청할 수 있게 변했는데 이슈 없는지 /ram-verify-loop 하면서 체크 부탁해 이슈 있으면 근본 원인 파악 및 수정 부탁할게"

## 결정 사항

### 실측 (2026-12-18~19, 운영 읽기 전용)
| 축 | 값 | 출처 |
|---|---|---|
| 결제 | `billingEnabled: true`, 계정 0155B7(«Firebase 결제») open | gcloud billing |
| 서버(Cloud Run 직접) | 12/1 15:10Z 이후 5xx **0건** / 요청 44,481건(200 44,472) · GCP uptime 실패 0 | 요청 로그 · uptime_check/check_passed |
| 서버(Hosting /api) | 단일 지역 일시 실패 8회(브라질·싱가포르·오리건·버지니아, 동시 다지역 0) — 장애 아님 | 같은 지표, 5분 정렬 |
| 앱 요청(UA Dart) | 17일 212건, **0건인 날 7일**(12/6·7·8·11·12·14·16·17) | 요청 로그 |
| Firebase 계정 | 전체 22(전화 17·비밀번호 5) · 기간 내 토큰 갱신 **5** · 신규 가입 **1**(12/4) | Identity Toolkit batchGet(집계만) |
| 가입 요청 | 12/4 신규 테스터 → **rise-2(«라이즈 신설동 2호점», 회원 0·대표만)에 pending 14일** · 나머지 11건은 10~11월 rise 승인 | Firestore join_requests |
| 스태프 접속 | 기간 내 어드민 활동은 12/4 rise 대표 122건뿐 — rise-2 어드민 접속 0 | 접속기록(log_type access) |
| 문자 인증 지역 | `allowlistOnly: KR` — 해외 번호는 인증 불가 | Identity Toolkit config |
| 심사 계정 | 테스트 번호 +821000000000 등록 · `review_member_001` active | config · Firestore |
| 출시 빌드 | 1.0.3(11) targetSdk 36 · minSdk 24 · 64비트 .so 전부 16KB 정렬(32비트 v7a 2개는 4KB — 요건 밖) · 권한 5종(READ_MEDIA_* 없음) | bundletool dump · ELF 헤더 |
| Play 앱 서명 SHA | Firebase에 SHA-1·256 각 4건 + 12/4 Play 설치본의 전화 가입 성공 | Firebase Management API |
| 플레이 크롤러 | UA `PlayStore-Google`가 privacy·account-deletion을 JS까지 실행(referer 붙은 /api/v1/public/business 호출 36회) · **11/28·11/30·12/1(다운 중) 500** | 요청 로그 |
| 외부 생존 감시 | GitHub 예약 실행 36회/16일 = 하루 2.25회(기대 48) · 간격 중앙 9.4h · 최대 26.8h | gh run list |
| GCP 알림 채널 | 여전히 rizejoy91 메일 1개(P80 람 몫 미완) | Monitoring API |

### 공식 요건 (조사 에이전트, 1차 출처)
- 2023-11-13 이후 개인 계정: 비공개 테스트 **12명 이상 · 14일 연속 옵트인**(answer/14151465). 재테스트 사유로 «12명 미만 또는 테스트 기간 중 참여 부족»만 공개 — «참여»의 판정 기준은 비공개.
- 신청서 3섹션(비공개 테스트 / 앱 / 프로덕션 준비) — 질문 요지는 play.md 초안에.
- 대상 API: 신규 앱·업데이트 API 36(2026-08-31, 연장 11-01) → 충족. 개발자 인증(2026-09-30)은 브라질·인니·싱가포르·태국 — 한국 해당 없음.

### 교차검증 (조사 2갈래 + 대표 직접)
| # | 등급 | 지적 | 판정 | 조치 |
|---|---|---|---|---|
| 1 | HIGH | 테스터 참여가 약하다 — 재반려 위험 | **확인**(위 실측) | 원인 4개(아래) · 운영 조치는 람 결정 · 신청서 초안은 실측대로 |
| 2 | HIGH | 법정 문서가 서버 다운에 «시행 전 초안 — 효력 없음»으로 보인다 | **확인 + 크롤러가 실제로 봤다**(11/28·30·12/1) | **수리**(배포 스냅샷) |
| 3 | HIGH | 신청서 답변 초안이 저장소에 없다 | 확인 | play.md에 실측 기반 초안(빈칸은 람이 사실로) |
| 4 | MEDIUM | 데이터 보안 답변에 자필 서명 이미지 누락(방침 제1조엔 있음) | **확인**(signContract가 signature_png 전송) | 문서 보정 + 콘솔 반영은 람 |
| 5 | MEDIUM | 외부 감시가 «30분마다»가 아니다 | **확인**(하루 2.25회) | 서술 정정 3곳 · 분 단위는 GCP 감시 + 람이 보는 채널 |
| 6 | MEDIUM | README «내부 테스트 권장» 등 낡은 상태 표시 | 확인 | 정정 |
| 7 | LOW | 심사 노트 «국가 선택: 대한민국 +82» — 앱엔 국가 선택이 없다 | 확인(phone_screen.dart:91) | 문구 정정 + 콘솔 반영은 람 |
| 8 | LOW | Play 등록 이메일(richramsang)과 방침 이메일(teamrize) 불일치 | 확인 | 람 결정(위반 아님) |
| — | 오탐/해소 | Play 앱 서명 SHA 미등록 의심 | SHA 8건 + Play 설치본 전화 가입 성공 | 없음 |
| — | 오탐 | 32비트 .so 4KB 정렬 | 16KB 요건은 64비트만 | 없음 |

### 테스터 참여가 약했던 근본 원인
1. **센터 미연결 사용자는 할 수 있는 게 없다**(설계상): 로그인 → `join/match` notFound → 대기실 → 가입 요청 → 대표 승인 대기. 승인 전엔 홈·예약·기록 어느 것도 못 본다. 기간 내 `join/match` 11회 vs `join/request` 1회 vs 승인 0.
2. **승인 신호가 «당겨 보기»뿐**: 대표가 어드민에 들어와야 배지가 보인다(App.tsx NavJoinBadge — owner만, superadmin 제외). rise-2 대표는 기간 내 접속 0 → 14일 방치. 푸시·메일 알림 없음.
3. **문자 인증 KR 전용 · 국가 선택 없음 · 한국어 전용 UI**: 테스터 교환 커뮤니티로 모은 해외 테스터라면 첫 화면에서 끝난다(Identity Platform 로깅이 꺼져 실패 시도 수는 못 잰다 — 추측).
4. **연결된 테스터도 매일 열 이유가 없었다**: 활동 5계정 · 0건인 날 7일. 앱 안 피드백 경로 없음.

### 수리 — 법정 문서 배포 스냅샷 (#2)
- 문제: 법정 문서 5장(privacy·account-deletion·terms·sensitive-consent·index)은 사업자 정보를 열람 순간 API에서 받아 채우고, 못 받으면 «초안 — 효력 없음» 배너 + «(… 미정)»(의도된 fail-closed). 서버 하나가 죽으면 **스토어 정책 점검이 효력 없는 개인정보처리방침·계정 삭제 페이지를 본다.**
- 해법: 배포 순간의 같은 API 응답을 페이지 안 `<script type="application/json" id="biz-snapshot">`에 굽는다(`admin/scripts/bake-biz-snapshot.mjs`, `deploy-hosting.sh` 2-b — 빌드 뒤·배포 전). 페이지 스크립트는 스냅샷을 먼저 그리고 라이브로 다시 그린다(**라이브가 이긴다** — 라이브가 미완이면 자리표시자·배너 복귀).
- 지킨 원칙: 굽기 조건 = 배너가 사라지는 조건(complete + 시행일) · 스냅샷은 `?center=` 없는 주소(스토어 등록 주소 = 기본 센터)에만 — 다른 센터 문서에 기본 센터 정보를 인쇄하지 않는다 · 배너는 숨기지 않고 빼낸다(textContent로 읽는 도구에 «효력 없음» 문장이 남지 않게) · 저장소 원본은 `null`(굽기 전 = 종전 동작) · 굽기 실패는 경고만.
- 안 한 것: support.html(배너 없음, 실패 시 정적 이메일 카드 — 무해) · app-privacy.html(사업자 자리 없음) · JS 없는 독자용 정적 치환(다중 센터 문서에 잘못된 센터 정보를 박을 위험 — 크롤러는 JS를 실행함이 로그로 확인됨).

### 반박 라운드 1 (새 컨텍스트 refuter, 실크롬·실굽기 스크립트로 재현) → 2차 수정
| # | 심각도 | 지적 | 판정 | 조치 |
|---|---|---|---|---|
| M1 | MEDIUM | 정보가 바뀐/미완으로 되돌린 뒤 서버가 죽으면 낡은 사본이 날짜 없이 «시행 중»으로 보인다 | 확인 | `baked_at`(KST) 굽기 + 라이브를 못 받으면 «YYYY-MM-DD 기준 사업자 정보» 한 줄(#biz-stale) |
| M2a | MEDIUM | 서버 다운 중 재배포(SKIP_IDEMPOTENCY_CHECK=1)면 새 빌드의 null이 라이브의 좋은 사본을 지운다 | 확인 | API 실패 → 라이브 사이트 `legal/privacy.html`의 직전 사본을 그 날짜 그대로 잇기(carried) |
| M2b | MEDIUM | `--no-build` + 미완/다운이면 옛 사본이 남는데 출력은 «종전 동작»이라고 말한다 | 확인 | 미완 → 사본 비움(cleared) · 상태 5종(baked/cleared/carried/kept/none)을 사실대로 출력 |
| L1 | LOW | 새 주석의 «효력 없음» 문장이 body.textContent에 들어간다 | 확인 | 주석 문구 교체 + «스크립트에 효력 0» 시험 |
| L2 | LOW | 계약 문서 «실패 시 초안 그대로»가 사실과 다르다 | 확인 | API계약_v1.md 법정 문서 절 4번·배포 순서 단서 |
| L3 | LOW | 앱 안 링크는 `?center=rise`를 붙여 열어 사본이 안 쓰인다 | 확인(설계 한계) | 기록만 — 스토어 크롤러 주소(쿼리 없음)가 목표, 다운 중엔 앱 자체가 안 돈다 |
| L4 | LOW | 200 `{}`·`[]`이면 사본을 지운다 | 확인 | complete가 boolean이 아닌 응답은 «못 읽음»(페이지·굽기 둘 다) |
| L5 | LOW | 시험 구멍: 미완 행이 배너 문구로 통과 · 6초 중단 미검증 · 상태별 굽기 시험 없음 | 확인 | 자에서 배너 문구 제외 + 다섯 장 공통 칸(ceo_name) · 가짜 타이머로 hang→abort · run() 상태 시험 5건 · spa200 행 |
| L6 | LOW | 심볼릭 링크 경로로 실행하면 조용히 무동작 | 확인 | realpath 비교 + 시험 |
| L7 | LOW·추측 | 쓰기 도중 오류면 일부 장만 구워짐 | 부분 | 파일마다 임시 파일→rename(장 사이 원자성은 없음 — 권한 오류 외엔 안 남) |
- 라운드 합계: CRITICAL 0 · HIGH 0 · MEDIUM 3(전건 수정) · LOW 7(5 수정·1 부분·1 기록). 반박자가 «깨뜨리려다 실패»한 것: 다른 센터로의 누설(쿼리 변형 10종 실크롬), 이스케이프 우회, 배너 재삽입, 실패한 라이브(500·404·HTML 200·지연) 뒤 사본 유지, errexit·set -u, gitignore, tsc 범위, support/app-privacy.
- 라운드 2는 돌리지 않았다: 라운드 1이 HIGH 0이고 2차 수정은 전부 변이로 확인됐다(아래) — 멈춤 조건 충족.

### 심사용 계정 (람 질문 "구글에 제출한 테스트 계정도 문제 없지? 센터도 볼 수 있고?")
- 데이터(관리자 읽기): 테스트 번호 +821000000000 → uid `3UpX…` → `users` 색인(member · rise · review_member_001) → 회원 «심사용 계정» active ·
  담당 트레이너 active · 회원권 PT 20회 잔여 14 · 유효 2027-06-26 · 수업 기록 2 · 인바디 2 · 예약 3 · 센터 문서(이름·주소·전화) 있음.
- **실사용 증거**: 2026-12-02 02:10~02:17Z 구글 IP 108.177.24.169(whois Google LLC)가 실제 앱(UA Dart)으로 이 계정에 로그인 —
  `join/match` → `join/confirm`(센터 확인) → `/v1/center`·`/v1/public/center?center=rise` → 홈 → 슬롯 → **POST /v1/bookings** →
  기록·인바디 → **POST /v1/body-photos** → 마이(계약·결제·원장)까지 전부 200. 심사 쪽에서 센터까지 보고 기능을 써 봤다.
- 어긋남 1건: 심사 노트가 «홈워크»도 있다고 했는데 심사 회원 대상 홈워크 0건(2건 모두 다른 회원 individual) → 노트 정정.
  어드민에서 홈워크 1개를 내주면 다시 넣는다(람 몫, 선택).
- 직접 로그인 확인은 못 함: 심사 계정으로 커스텀 토큰을 만들어 API를 부르려 했으나 자동 모드 분류기가 막았다(계정 사칭 분류) — 우회하지 않고
  위 관리자 읽기 + 구글의 실제 세션 로그로 대신했다.

## 진행 단계
- [x] 판단 전 점검(체크아웃 ↓0·origin/main 머지 커밋 1개 · gcloud 계정 명시 · 다른 세션 6개)
- [x] 서버·결제: 비공개 테스트 기간 가동·오류 실측
- [x] 테스터 참여 실측 + 앱 첫 실행 경로 조사(에이전트) + 대표 직접 확인(가입 요청·센터·접속기록)
- [x] 출시 빌드 정책 적합성(대상 API·16KB·권한) + 공식 요건 조사(에이전트)
- [x] 교차검증 → 법정 문서 수리 → 실크롬 자 + node 시험 + 변이 11/11
- [x] 반박 라운드 1(CRITICAL 0·HIGH 0·MEDIUM 3) → 2차 수정 → 실크롬 25/25 · node 55 · 변이 20/21(+죽은 코드 제거)
- [x] 람 질문: 심사용 계정·센터 노출 확인(구글 12/2 실제 세션)
- [x] 보고
- [x] 커밋·PR·머지·배포(람 "진행부탁해")

### 커밋·배포 기록 (2026-12-18 UTC)
| 단계 | 결과 | 확인 |
|---|---|---|
| 브랜치 | `fix/p81-play-readiness-legal-snapshot`(origin/main 5b0ee76에서 — 종전 브랜치는 PR #2로 머지 완료, 트리 동일 확인) | git |
| 커밋 | 8aad7f3 fix(법정 문서 스냅샷 10파일) · b3d7cfe docs(스토어 문서·감시 정정·work_log 7파일) · docs/temp/ 제외(남의 P73~P78 로그·⚠️3건 전부 그 안) | 커밋 감사 ❌0 🚫0 · 모드 변경 없음 · 커밋 스냅샷에서 node 55 통과 |
| 푸시·PR | PR #3 · CLEAN · CI 체크 없음 · head = 검증한 b3d7cfe | gh pr view |
| 머지 | **7b056eb**(merge commit, `--match-head-commit`) 15:47:56Z | gh |
| Hosting | 업로드 5파일(법정 문서 5장) · 어드민 번들 `index-Xhxy3RIz.js` 불변 · 굽기 «5장에 구움 (기준일 2026-12-19, 시행일 2026-11-01)» · 릴리스 config·공개 API 200·인증 401 | deploy-hosting.sh |
| 라이브 확인 | 5장 모두 스냅샷 baked_at=2026-12-19 · 실크롬(서버 정상): 배너 없음·미정 0·사본 안내 없음·상호 표시 · 배포된 HTML로 서버 다운 재현: 배너 없음·미정 0·«2026-12-19 기준» 안내 | curl · 실크롬 |
- 정정: 라이브 첫 확인에서 «서버 정상인데 사본 안내가 뜬다»로 읽었으나 **즉석 판정식이 스크립트 본문의 `p.id = "biz-stale"` 글자를 잡은 착시**였다(저장소 자 `legal_render_check.py`는 `id="biz-stale"` 속성으로 봐서 해당 없음). 속성 기준 재확인 → 안내 없음.
- 푸시·PR·머지는 HanSangduk 토큰 명령 1회 한정. 새 브랜치가 처음엔 origin/main을 추적해 `push -u origin <브랜치>`로 원격 브랜치를 명시했다.

## 변경 파일
- admin/public/legal/{privacy,account-deletion,terms,sensitive-consent,index}.html — 스냅샷 표지 + 사업자 정보 스크립트(5장 동일)
- admin/scripts/bake-biz-snapshot.mjs(신규 — 상태 5종·직전 사본 잇기·baked_at) · deploy-hosting.sh(2-b) · docs/API계약_v1.md(법정 문서 절 4번)
- admin/tests/legal-biz.test.ts(신규) · admin/tests/legal_render_check.py(신규, 실크롬 자)
- store/metadata/play.md(심사 노트 · 신청서 답변 초안) · store/privacy/play-data-safety.md(자필 서명) · store/README.md(낡은 상태)
- .github/workflows/uptime.yml(주석 실측 정정) · work_log/P80(감시 서술 정정)
- (저장소 밖) ~/.claude/skills/ram-mutate: node --test 실패 표식(✖·not ok) 인식 + 시험 1건

## 검증
| 항목 | 결과 | 출처 |
|---|---|---|
| 실크롬 기준선(고치기 전, API down) | 5장 모두 배너 보임 · 미정 7~21 | 대표 실행 |
| 실크롬 `--matrix` 1차(굽기 → down/up/incomplete/?center=other+down) | 20/20 ok · 고치기 전 원본에선 down 5행만 FAIL | 대표 실행 |
| 실크롬 `--matrix` 2차(+spa200 · 기준일 안내 · 배너 문구 제외) | **25/25 ok** | 대표 실행 |
| 기준일 안내 실제 모습 | 계정 삭제 페이지 머리 아래 한 줄(스크린샷 확인) | 대표 실행 |
| 운영 API 실데이터로 빌드 사본에 굽기 → API down 렌더 | 5장 배너 없음 · 미정 0 · 기준일 안내 · 재굽기 멱등(최종본 재확인) | 대표 실행 |
| 어드민 node 시험 | **55 통과**(기존 11 + 신규 44) | 대표 실행 |
| 어드민 tsc ×2 · vite build | rc 0 · rc 0 · dist/legal 5장에 표지 1개씩 | 대표 실행(스크래치 outDir) |
| ram-mutate 하네스 시험 | 전체 OK · 신규 시험은 옛 코드에서 FAIL | 대표 실행 |

### 변이 검사 (작업 트리 복사본에서)
| 변이 | 잡은 시험 | 결과 |
|---|---|---|
| M1 스냅샷 안 그림 | privacy.html — 서버 다운 + 스냅샷 | KILLED |
| M2 ?center 가드 끔 | ?center=다른센터 + 서버 다운 | KILLED |
| M3 폴백 복원 제거 | 라이브가 이긴다(미완) | KILLED |
| M4 배너 재삽입 제거 | 라이브가 이긴다(미완) | KILLED |
| M5 라이브 무시 | 라이브 값이 스냅샷 값을 덮는다 | KILLED |
| M6·M7·M8 굽기 조건(complete·시행일·문자열만) | snapshotFrom | KILLED ×3 |
| M9 `<` 이스케이프 제거 | serialize | KILLED |
| M10 표지 가드 제거 | bake | KILLED |
| M11 배포 배선 제거 | 배선 — deploy-hosting.sh | KILLED |
- 첫 실행은 11건 전부 WRONG_RED — 하네스가 node --test의 «✖» 표식을 몰랐다(로그엔 기대 시험이 실패). 하네스를 고친 뒤 11/11.

### 변이 검사 2차 (반박 반영본, 복사본)
| 변이 | 결과 |
|---|---|
| M1·M2·M3·M4·M5(페이지 1차분 새 코드 기준) | KILLED ×5 |
| M12 사본 안내 끔 · M13 catch에서 안내 빠짐 · M14 complete-boolean 가드 끔 · M15 6초 중단 끔 | KILLED ×4 |
| M6·M7·M8·M9·M10(굽기 조건·이스케이프·표지) | KILLED ×5 |
| M16 미완인데 옛 사본 유지 · M17 직전 사본 잇기 끔 · M18 API 형태 가드 끔 · M20 심볼릭 링크 가드 끔 | KILLED ×4 |
| M11 배포 배선 제거 · M21 라이브 URL 인자 빠짐 | KILLED ×2 |
| M19 이을 때 날짜 인자 제거 | **SURVIVED → 죽은 코드였다**(baked_at은 문자열 필드라 이미 옮겨짐) → 인자 제거 · 대신 «baked_at 실제 삭제» 변이로 carried 시험 KILLED 확인 |
- 합계 20/21 + 생존 1건 죽은 코드 제거로 닫음.

## 후속 작업
- **람 결정 — 신청 시점(권장: 참여를 1~2주 끌어올린 뒤 신청)**: 지금 실측(활동 5계정·0건인 날 7/17·승인 대기 14일)은 공식 재테스트 사유
  «테스트 기간 중 참여 부족»에 그대로 걸릴 수 있다. 반려되면 다시 테스트 기간을 거쳐야 한다(공식 문서엔 기간 명시 없음, 커뮤니티 경험담은 14일).
  권장 순서: ① rise-2 대기 요청 처리 ② 테스터를 rise 회원으로 등록(또는 가입 요청 즉시 승인)해 앱 기능에 닿게 ③ 테스터에게 «예약·홈워크 체크·기록 확인» 같은
  할 일과 피드백 경로 공지 ④ 받은 피드백과 고친 것을 play.md 초안 빈칸에 사실로 채움 ⑤ 신청. 바로 신청한다면 초안대로 «일부만 사용»을 정직하게 쓴다.
- ~~람 몫(배포)~~ **완료(위 기록)** — 다음에 다시 배포할 때(저장소 루트에서):
  `bash -c 'firebase() { command firebase --account rizejoy91@gmail.com "$@"; }; gcloud() { command /opt/homebrew/bin/gcloud --account=rizejoy91@gmail.com "$@"; }; export -f firebase gcloud; ./deploy-hosting.sh'`
  배포 뒤 확인: 출력에 «✓ 사업자 정보 스냅샷: 5장에 구움 (기준일 …)» · `curl -s https://rize-218c1.web.app/legal/account-deletion.html | grep -c '"baked_at"'` → 1.
  백엔드 변경 없음(서버 배포 불필요) · 앱 변경 없음(새 빌드 불필요).
- **람 몫(콘솔)**: 데이터 보안 → 개인 정보 > 기타 정보(자필 서명 이미지) 추가 · 앱 액세스 안내 문구를 play.md 노트로 교체(«국가 선택» 삭제, «홈워크» 삭제) ·
  (선택) 어드민에서 심사용 계정에 홈워크 1개 → 노트에 «홈워크» 복귀 · (P80 잔여) `./setup-billing-alert.sh 평소메일@…`로 알림 채널 추가.
- **람 결정**: rise-2(«라이즈 신설동 2호점», 회원 0·대표 미접속)가 실제 지점인가 — 아니면 가입 센터 목록에서 빼야 신규 사용자가 또 갇히지 않는다 ·
  Play 등록 이메일(richramsang)과 방침 이메일(teamrize) 통일 여부.
- **안 한 것(결정)**: 가입 요청 알림(푸시·메일·슈퍼어드민 센터별 대기 수) — 지난 테스트 기록은 못 바꾸고, 운영 센터 1곳(rise) 대표는 배지를 본다. rise-2가 실지점이면 다시 연다 ·
  체험(둘러보기) 모드·국가 선택·영어 UI — 제품 결정이 필요한 큰 변경, 국내 B2B2C 앱이라 필수 아님 · 앱 안 피드백 경로(다음 앱 릴리스 때 마이 탭 «의견 보내기» 후보) ·
  반박 라운드 2(멈춤 조건 충족) · L3 앱 안 `?center=` 링크의 사본(다운 중엔 앱 자체가 안 돈다).
- **확인 못 한 것(수단 부재)**: 구글이 «참여»를 무엇으로 재는지(비공개) · 1차 반려 메일 원문 · 로그인 실패 시도 수(Identity Platform 로깅 꺼짐) · 테스터 국적 ·
  심사 계정 직접 로그인(커스텀 토큰 발급을 자동 모드 분류기가 «계정 사칭»으로 막음 — 우회 안 함, 대신 구글의 12/2 실제 세션 로그 + 관리자 읽기) ·
  플레이 크롤러가 JS 없이 읽는 경로가 있는지 · 실시간 크롬의 6초 중단(헤드리스 가상 시간은 네트워크 대기 중 멈춤 — 가짜 타이머 단위 시험으로 대신).
- **다시 열 조건**: 배포 출력이 «carried»/«none»이면 그 날짜·이유 확인 · 플레이 반려 사유가 «참여»가 아니면 이 기록의 원인 순위를 다시 본다.

## 참조
- P80(서버 다운·첫 반려) · 반려 안내 https://support.google.com/googleplay/android-developer/answer/14151465
- 대상 API https://support.google.com/googleplay/android-developer/answer/11926878 · 개발자 인증 https://developer.android.com/developer-verification
- 데이터 유형 https://developer.android.com/privacy-and-security/declare-data-use
