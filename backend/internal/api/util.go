package api

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"log"
	"net/http"
	"strconv"
	"strings"

	"github.com/go-chi/chi/v5/middleware"
	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	"github.com/ramsang/rise-backend/internal/domain"
	"github.com/ramsang/rise-backend/internal/store"
)

// writeJSON — 표준 JSON 응답. Cache-Control 기본값은 no-store다 — 어드민 트래픽이 Hosting
// CDN(/api 리라이트)을 통과하므로, 캐시 지시자 없는 응답은 휴리스틱 캐싱 대상이 된다(RFC 9111
// §4.2.2). 실제로 캐시 지시자 없는 404가 CDN·브라우저에 1시간 눌러앉아 서버 복구가 사용자에게
// 도달하지 못한 사고가 있었다(P34/P35). 캐시하고 싶은 극소수 경로(PublicBusiness)만 writeJSON
// **호출 전에** 자기 값을 세팅해 이 기본값을 비켜간다.
func writeJSON(w http.ResponseWriter, status int, v any) {
	// 4xx·5xx는 기존 값이 있어도 **덮어써서** no-store로 만든다. 어떤 핸들러가 캐시 헤더를
	// 먼저 세운 뒤 에러로 빠지면 그 헤더가 그대로 남아 에러 응답이 캐시 가능해진다 —
	// 캐시된 에러가 복구를 무효화한 것이 P34 사고의 본체였다.
	if status >= 400 {
		w.Header().Set("Cache-Control", "no-store")
	} else if w.Header().Get("Cache-Control") == "" {
		w.Header().Set("Cache-Control", "no-store")
	}
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

// errBody — 계약 표준 에러 포맷: {"error":"메시지"}.
type errBody struct {
	Error string `json:"error"`
}

// errBodyWithCode — 표준 {error} 위에 기계 판독용 `code`를 얹은 확장 본문(v2.28, P56 B12).
//
// 처음 쓴 곳은 **라우터 404**였고, 지금은 미디어 503(`media_not_configured`) · 빈도 제한 429
// (`rate_limited`, v2.38)도 같은 본문을 쓴다. 종전엔 라우터 404("이 배포에 그 경로가 없다")와 리소스
// 404("그 id가 없다")가 status·body까지 동일해서, 어드민의 "404 = 아직 미배포" 규약이 원리적으로
// 성립할 수 없었다 — 좀비 요청 경합의 리소스 404를 "거절 기능 미배포"로 접어 대표에게
// *"그동안은 승인만 처리하세요"*라고 안내했고, 그 승인이 P55 C-2(회원 기록 전부 상실)다.
// 리소스 404는 **무변경**이다(code 없음): 어드민은 `code === "route_not_found"`로만 미배포를
// 판정하고, code가 없는 404는 전부 "그 id가 없다"로 읽는다. 사람이 읽는 `error` 문구를
// 판별자로 쓰지 않는 이유는 문구는 바뀌어도 되는 값이기 때문이다.
type errBodyWithCode struct {
	Error string `json:"error"`
	Code  string `json:"code"`
}

// codeRouteNotFound — 라우터 404의 code 값. 어드민 갈래가 이 문자열로 분기한다(계약 v2.28).
// **바꾸지 말 것** — 어드민 상수와 글자 단위로 맞춰져 있다.
const codeRouteNotFound = "route_not_found"

// codeMediaNotConfigured — 파기 경계 미구성 503의 code 값(계약 v2.28). 어드민이 code 없는 503을
// 전달 경로 장애로 읽어 재시도를 권하므로 "재시도로 안 낫는 설정 문제"를 기계가 읽게 한다.
const codeMediaNotConfigured = "media_not_configured"

// codeJoinPending — 가입 요청 중복 409의 code 값(계약 v2.34, P69). 앱이 이 코드로 "서버에 내
// pending이 살아 있다"를 확정해 대기 화면으로 돌아간다 — 문구는 바뀌어도 되는 값이라
// 판별자로 쓰지 않는다(codeRouteNotFound와 같은 규약). **바꾸지 말 것**.
const codeJoinPending = "join_pending"

// joinPendingError — POST /v1/join/request의 pending 중복(v2.27의 409를 v2.34가 본문으로 확장).
// ErrConflict로 풀리므로(Is) 기존 `errors.Is(err, ErrConflict)` 판정은 그대로 성립한다.
type joinPendingError struct{ centerID string }

func (e *joinPendingError) Error() string {
	return "이미 보낸 가입 요청이 있어요 — 센터에서 확인하면 연결돼요"
}
func (e *joinPendingError) Is(target error) bool { return target == ErrConflict }

// friendlyDomainMessages — 도메인 sentinel 에러의 사용자향 한국어 문구. 계약의 에러 메시지는
// 클라이언트가 그대로 화면에 띄우므로 영문 내부 문구("domain: ...")를 흘리지 않는다.
var friendlyDomainMessages = []struct {
	err error
	msg string
}{
	{domain.ErrSlotFull, "해당 시간이 만석이에요"},
	{domain.ErrTrainerBusy, "코치가 해당 시간에 이미 수업이 있어요"},
	{domain.ErrNoSessionsLeft, "남은 회차가 없어요 — 이미 잡힌 예약이 잔여 회차를 채웠어요"},
	{domain.ErrOutsideCheckinWindow, "체크인 가능 시간이 아니에요(수업 시작 ±30분)"},
	{domain.ErrInvalidHoldRange, "일시정지 기간이 올바르지 않아요"},
	{domain.ErrNoActiveHold, "지금 진행 중인 일시정지가 없어요"},
	{domain.ErrHoldLimitExceeded, "일시정지 가능 횟수/일수를 초과했어요(센터 정책)"},
	{domain.ErrInvalidSlotKey, "예약 시간 형식이 올바르지 않아요"},
	{domain.ErrInvalidContractStatus, "계약 상태 값이 올바르지 않아요"},
	{domain.ErrInvalidContractTransition, "현재 계약 상태에서는 처리할 수 없어요"},
}

// writeErr — 도메인/스토어 에러를 HTTP 상태코드로 매핑한다. 계약의 에러 메시지는 사용자향
// 문구다 — 내부 마커("api: bad request")나 Go 에러 원문을 그대로 흘리지 않는다.
// r을 받는 이유: 5xx 로그에 request ID·경로·호출자를 실어야 액세스 로그의 500 한 줄과
// 이어붙일 수 있다(P35) — 이게 없으면 트래픽이 조금만 있어도 "어느 요청이 왜 500이었나"를 못 찾는다.
func writeErr(w http.ResponseWriter, r *http.Request, err error) {
	// 퇴사 선행 조건 위반은 표준 {error} 위에 blockers를 얹은 확장 본문이다(계약 v2.0) —
	// 어드민이 "무엇을 먼저 이관해야 하는지"를 재조회 없이 바로 띄울 수 있어야 한다.
	var blocked *staffBlockedError
	if errors.As(err, &blocked) {
		writeJSON(w, http.StatusConflict, struct {
			Error    string        `json:"error"`
			Blockers StaffBlockers `json:"blockers"`
		}{Error: blocked.msg, Blockers: blocked.blockers})
		return
	}
	// 가입 요청 pending 중복(v2.34) — {error, code, center_id}. 구앱은 error만 읽고, 새 앱은
	// code로 "내 요청이 살아 있다"를 확정해 그 센터의 대기 화면으로 돌아간다.
	var pending *joinPendingError
	if errors.As(err, &pending) {
		writeJSON(w, http.StatusConflict, struct {
			Error    string `json:"error"`
			Code     string `json:"code"`
			CenterID string `json:"center_id"`
		}{Error: pending.Error(), Code: codeJoinPending, CenterID: pending.centerID})
		return
	}
	switch {
	case errors.Is(err, store.ErrNotFound):
		writeJSON(w, http.StatusNotFound, errBody{Error: "찾을 수 없음"})
	case errors.Is(err, ErrForbidden):
		writeJSON(w, http.StatusForbidden, errBody{Error: "권한이 없습니다"})
	case errors.Is(err, domain.ErrSlotFull),
		errors.Is(err, domain.ErrTrainerBusy),
		errors.Is(err, ErrConflict):
		writeJSON(w, http.StatusConflict, errBody{Error: userMessage(err)})
	case errors.Is(err, ErrMediaListUnavailable):
		// 503 + code(v2.28) — 어드민이 code 없는 503을 "전달 경로 장애(transport)"로 읽어 재시도를
		// 권하므로, "서버 설정 문제"임을 기계가 읽을 수 있게 표시한다. 재시도로는 안 낫는 503이다.
		writeJSON(w, http.StatusServiceUnavailable, errBodyWithCode{Error: userMessage(err), Code: codeMediaNotConfigured})
	case errors.Is(err, ErrUploadUnavailable):
		// 503 — 요청은 옳고 **서버가 준비되지 않았다**(v2.25). 400으로 내리면 대표가
		// 사진을 계속 바꿔 보며 원인을 찾지 못한다. 고칠 사람은 배포 설정을 쥔 쪽이다.
		writeJSON(w, http.StatusServiceUnavailable, errBody{Error: userMessage(err)})
	case errors.Is(err, store.ErrStateConflict):
		writeJSON(w, http.StatusBadRequest, errBody{Error: "이미 처리된 예약이에요(새로고침 후 확인해주세요)"})
	case errors.Is(err, domain.ErrOutsideCheckinWindow),
		errors.Is(err, domain.ErrInvalidHoldRange),
		errors.Is(err, domain.ErrNoActiveHold),
		errors.Is(err, domain.ErrHoldLimitExceeded),
		errors.Is(err, domain.ErrInvalidSlotKey),
		errors.Is(err, domain.ErrNoSessionsLeft),
		errors.Is(err, domain.ErrInvalidContractStatus),
		errors.Is(err, domain.ErrInvalidContractTransition),
		errors.Is(err, domain.ErrInvalidPolicy),
		errors.Is(err, domain.ErrInvalidBusiness),
		errors.Is(err, domain.ErrInvalidFacility),
		errors.Is(err, domain.ErrInvalidProfile),
		errors.Is(err, domain.ErrInvalidStaff),
		errors.Is(err, domain.ErrInvalidCenter),
		errors.Is(err, domain.ErrInvalidPassPeriod),
		errors.Is(err, domain.ErrInvalidHwSchedule),
		errors.Is(err, domain.ErrInvalidInbody),
		errors.Is(err, domain.ErrInvalidBodyPoses),
		errors.Is(err, errBadRequest):
		writeJSON(w, http.StatusBadRequest, errBody{Error: userMessage(err)})
	case isTransientStoreError(err):
		// 일시 장애(v2.40) — 데이터스토어 순단·과부하는 버그(500)와 구분한다. 클라이언트는 503 +
		// Retry-After로 같은 요청(같은 Idempotency-Key)을 자동 재시도한다. 원문은 로그에만.
		log.Printf("transient store error: reqid=%s %s %s: %v", middleware.GetReqID(r.Context()), r.Method, r.URL.Path, err)
		writeTemporarilyUnavailable(w)
	default:
		// 내부 오류 원문은 로그로만 남기고 응답에는 노출하지 않는다.
		p, _ := principalFrom(r.Context())
		log.Printf("internal error: reqid=%s %s %s uid=%s: %v",
			middleware.GetReqID(r.Context()), r.Method, r.URL.Path, p.UID, err)
		writeJSON(w, http.StatusInternalServerError, errBody{Error: "서버 오류가 발생했습니다"})
	}
}

// isTransientStoreError — 에러 체인에 재시도로 낫는 gRPC 코드(Unavailable·DeadlineExceeded·
// ResourceExhausted·Aborted)나 context.DeadlineExceeded가 있는가. context.Canceled는 해당 없음
// (호출자가 끊은 것 — 기존 동작 유지).
func isTransientStoreError(err error) bool {
	if errors.Is(err, context.DeadlineExceeded) {
		return true
	}
	// errors.Join 등 다중 래핑까지 훑는다 — status.FromError는 최상위 한 겹만 본다.
	var walk func(error) bool
	walk = func(e error) bool {
		if e == nil {
			return false
		}
		if gs, ok := e.(interface{ GRPCStatus() *status.Status }); ok {
			switch gs.GRPCStatus().Code() {
			case codes.Unavailable, codes.DeadlineExceeded, codes.ResourceExhausted, codes.Aborted:
				return true
			}
		}
		switch u := e.(type) {
		case interface{ Unwrap() error }:
			return walk(u.Unwrap())
		case interface{ Unwrap() []error }:
			for _, c := range u.Unwrap() {
				if walk(c) {
					return true
				}
			}
		}
		return false
	}
	return walk(err)
}

// userMessage — 도메인 sentinel은 한국어 문구로 치환하고, errors.Join으로 겹친 내부 마커
// 라인("api: bad request")은 걷어낸다(errors.Join의 Error()는 개행으로 이어 붙는다).
func userMessage(err error) string {
	for _, fm := range friendlyDomainMessages {
		if errors.Is(err, fm.err) {
			return fm.msg
		}
	}
	lines := strings.Split(err.Error(), "\n")
	out := make([]string, 0, len(lines))
	for _, l := range lines {
		// 내부 마커 라인은 전부 걷어낸다 — sentinel 관례가 "api:/domain:/store: " 프리픽스라
		// 목록을 하드코딩하지 않고 프리픽스로 거른다(ErrInvalidPolicy 등 신규 sentinel 포함).
		if l == "" || strings.HasPrefix(l, "api: ") || strings.HasPrefix(l, "domain: ") || strings.HasPrefix(l, "store: ") {
			continue
		}
		out = append(out, l)
	}
	if len(out) == 0 {
		return "잘못된 요청입니다"
	}
	return strings.Join(out, " / ")
}

// errBadRequest — 요청 파싱/검증 실패의 공용 마커(writeErr에서 400으로 매핑).
var errBadRequest = errors.New("api: bad request")

// logPaymentOverContract — 한 패스의 결제 기록 합이 계약가를 넘은 사건을 서버 로그에 남긴다
// (v2.3, P12 감사 C1). 정산은 domain.SettleRefund가 계약가로 캡핑해 막지만, 캡이 걸렸다는 것
// 자체가 "이 패스에 중복·오입력 결제가 남아 있다"는 신호다 — 사람이 정정해야 하고, 그러려면
// 먼저 눈에 보여야 한다. 응답에는 싣지 않는다(회원도 견적을 조회한다).
func logPaymentOverContract(passID string, recorded, contract int) {
	log.Printf("payment over contract: pass=%s recorded=%d contract=%d — 결제 기록 합이 계약가를 초과(중복 기록 의심, 정산은 계약가로 캡핑)",
		passID, recorded, contract)
}

// ErrConflict — 이미 존재하는 레코드와 충돌하는 생성 시도(409 매핑). 상태 전이 충돌
// (store.ErrStateConflict, 400)과 구분한다 — 이쪽은 "다시 시도해도 같다"는 뜻이다.
var ErrConflict = errors.New("api: conflict")

// jsonErrMessage — encoding/json 에러를 사용자향 한국어 문구로 치환한다(계약: "Go 에러 원문
// 노출 금지"). 원문은 디버깅용으로 로그에만 남긴다.
func jsonErrMessage(err error) error {
	var syntaxErr *json.SyntaxError
	var typeErr *json.UnmarshalTypeError
	var tooLarge *http.MaxBytesError
	msg := ""
	switch {
	case errors.As(err, &tooLarge):
		msg = "요청 본문이 너무 커요"
	case errors.Is(err, io.EOF), errors.Is(err, io.ErrUnexpectedEOF):
		msg = "요청 본문(JSON)이 비어 있거나 잘려 있어요"
	case errors.As(err, &syntaxErr):
		msg = "요청 본문(JSON) 형식이 올바르지 않아요"
	case errors.As(err, &typeErr):
		msg = "필드 형식이 올바르지 않아요: " + typeErr.Field
	case strings.Contains(err.Error(), "unknown field"):
		msg = "지원하지 않는 필드가 포함돼 있어요"
	default:
		msg = "요청 본문을 해석할 수 없어요"
	}
	log.Printf("json decode error: %v", err)
	return errors.Join(errBadRequest, errors.New(msg))
}

// maxBodyBytes — 요청 바디 상한(1MiB). 이 API의 최대 페이로드(계약 서명·수업기록)도 수십 KB라
// 여유가 크다. 상한이 없으면 임의 크기 JSON을 json.Decoder가 그대로 파싱을 시도한다 — 요청
// 하나로 메모리를 태우는 경로가 열려 있었다(P35 H-1).
const maxBodyBytes = 1 << 20

// decodeJSON — 요청 바디를 엄격 디코딩(알 수 없는 필드 거부 — 계약 필드명 오타를 조기에 드러낸다).
//
// w를 받는 이유(보안): MaxBytesReader는 상한 초과 시 w를 통해 "이 커넥션은 재사용하지 말라"고
// 서버에 알린다(Connection: close). nil을 넘기면 그 신호가 사라지고, 서버는 소켓에 남은
// 미소비 바디를 그대로 둔 채 keep-alive를 재사용한다 — 남은 바이트가 **다음 요청으로 파싱되는**
// 요청 스머글링/응답 desync 경로가 열린다(Cloud Run GFE처럼 백엔드 커넥션을 풀링하는 프론트
// 뒤에서 특히 위험하다).
//
// r.Body를 Close하지 않는 이유: 핸들러가 바디를 닫으면 net/http의 미소비 바디 감지·드레인
// 로직이 무력화된다(닫힌 바디 읽기를 "이미 소비됨"으로 오인한다). 바디는 서버가 닫는다 —
// net/http 문서가 명시하는 계약이다.
func decodeJSON(w http.ResponseWriter, r *http.Request, v any) error {
	r.Body = http.MaxBytesReader(w, r.Body, maxBodyBytes)
	dec := json.NewDecoder(r.Body)
	dec.DisallowUnknownFields()
	if err := dec.Decode(v); err != nil {
		return jsonErrMessage(err)
	}
	if dec.More() {
		// v1.3 계약("이어붙인 다중 JSON 문서 거부")을 요청 바디 경로에도 동일 적용(P03).
		return errors.Join(errBadRequest, errors.New("요청 본문에 JSON 문서가 두 개 이상이에요"))
	}
	return nil
}

// strictUnmarshal — decodeJSON과 동일한 엄격 규칙(미지 필드 거부)을 raw 바이트에 적용한다.
// PUT 머지(기존 레코드 위 덮어쓰기)처럼 대상 구조체를 미리 채워야 하는 경로에서 사용.
func strictUnmarshal(data []byte, v any) error {
	dec := json.NewDecoder(bytes.NewReader(data))
	dec.DisallowUnknownFields()
	if err := dec.Decode(v); err != nil {
		return jsonErrMessage(err)
	}
	if dec.More() {
		// "{...}{...}" 같은 이어붙인 문서의 뒷부분이 조용히 무시되지 않게 명시적으로 거부.
		return errors.Join(errBadRequest, errors.New("요청 본문에 JSON 문서가 두 개 이상이에요"))
	}
	return nil
}

// queryParam — r.URL.Query().Get(key)의 짧은 이름.
func queryParam(r *http.Request, key string) string {
	return r.URL.Query().Get(key)
}

func queryIntParam(r *http.Request, key string, def int) int {
	v := r.URL.Query().Get(key)
	if v == "" {
		return def
	}
	n, err := strconv.Atoi(v)
	if err != nil {
		return def
	}
	return n
}
