package api

// 요청 멱등 키(Idempotency-Key) 미들웨어 — v2.40, P80.
//
// 왜: 클라이언트(앱·어드민)가 일시 장애에서 자동 재시도(백오프)를 한다. 읽기는 안전하지만 생성
// 라우트(NewDoc 랜덤 ID — /payments·/passes·/members 등)는 맹목 재시도가 **중복 레코드**를 만든다.
// 클라이언트가 의도 하나당 키 하나를 실어 보내면, 서버가 그 키로 첫 성공 응답을 1시간(store.IdempotencyTTL) 저장해
// 같은 요청에는 저장본을 돌려준다.
//
// 옵트인이다: 헤더가 없으면 이 미들웨어는 아무것도 하지 않는다(구앱 바이트 단위 무변경).
// auth.Middleware **뒤**에 서므로 principal(uid)이 알려져 있어 키는 사용자별로 격리된다.

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"io"
	"log"
	"mime"
	"net/http"
	"strings"
	"time"

	"github.com/ramsang/rise-backend/internal/store"
)

const (
	idempotencyHeader      = "Idempotency-Key"
	idempotencyReplayedHdr = "Idempotent-Replayed"
	idemMaxKeyLen          = 128
	idemMaxReqBody         = 1 << 20   // 이보다 큰 요청은 멱등 없이 통과
	idemMaxStoredBody      = 256 << 10 // 이보다 큰 응답은 저장하지 않는다(Release)

	codeIdempotencyInvalid    = "idempotency_key_invalid"
	codeIdempotencyReused     = "idempotency_key_reused"
	codeIdempotencyInProgress = "idempotency_in_progress"
	codeTemporarilyDown       = "temporarily_unavailable"
)

// idemSecretResponsePaths — 응답에 일회성 비밀(initial_password)을 싣는 생성 라우트(POST, /api 접두 제거 후).
// 응답 타입에 비밀 필드를 더하면 여기에도 더한다(TestIdempotencySkipsSecretResponseRoutes가 목록을 잠근다).
var idemSecretResponsePaths = map[string]bool{
	"/v1/staff":         true, // StaffCreated.initial_password (service.go)
	"/v1/admin/centers": true, // CenterCreated.initial_password (service_admin.go)
}

func validIdempotencyKey(k string) bool {
	if k == "" || len(k) > idemMaxKeyLen {
		return false
	}
	for i := 0; i < len(k); i++ {
		c := k[i]
		switch {
		case c >= 'a' && c <= 'z', c >= 'A' && c <= 'Z', c >= '0' && c <= '9', c == '_', c == '-':
		default:
			return false
		}
	}
	return true
}

func sha256Hex(parts ...[]byte) string {
	h := sha256.New()
	for i, p := range parts {
		if i > 0 {
			h.Write([]byte{0})
		}
		h.Write(p)
	}
	return hex.EncodeToString(h.Sum(nil))
}

// idemRecorder — 응답을 실 writer로 흘려보내면서 상태·본문을 복사해 둔다(본문은 저장 상한까지만).
type idemRecorder struct {
	http.ResponseWriter
	status   int
	buf      bytes.Buffer
	overflow bool
}

func (r *idemRecorder) WriteHeader(code int) {
	if r.status == 0 {
		r.status = code
	}
	r.ResponseWriter.WriteHeader(code)
}

func (r *idemRecorder) Write(b []byte) (int, error) {
	if r.status == 0 {
		r.status = http.StatusOK
	}
	if !r.overflow {
		if r.buf.Len()+len(b) > idemMaxStoredBody {
			r.overflow = true
		} else {
			r.buf.Write(b)
		}
	}
	return r.ResponseWriter.Write(b)
}

// Unwrap — http.ResponseController가 Flush 등을 찾을 수 있게 한다.
func (r *idemRecorder) Unwrap() http.ResponseWriter { return r.ResponseWriter }

// idempotency — 스토어는 요청 시점에 h.svc.store에서 읽는다(테스트가 래퍼를 끼운다).
func idempotency(h *Handlers) func(http.Handler) http.Handler {
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			key := r.Header.Get(idempotencyHeader)
			if key == "" || (r.Method != http.MethodPost && r.Method != http.MethodPut && r.Method != http.MethodDelete) {
				next.ServeHTTP(w, r)
				return
			}
			// 멀티파트(직원 사진 업로드)는 본문을 해시할 수 없는 크기라 통과 — 멱등 대상이 아니다.
			if mt, _, _ := mime.ParseMediaType(r.Header.Get("Content-Type")); strings.HasPrefix(mt, "multipart/") {
				next.ServeHTTP(w, r)
				return
			}
			if !validIdempotencyKey(key) {
				writeJSON(w, http.StatusBadRequest, errBodyWithCode{Error: "요청 키 형식이 올바르지 않아요", Code: codeIdempotencyInvalid})
				return
			}
			p, ok := principalFrom(r.Context())
			if !ok {
				next.ServeHTTP(w, r)
				return
			}
			path := strings.TrimPrefix(r.URL.Path, "/api") // /api/v1/x ≡ /v1/x
			// 응답에 **일회성 비밀**(초기 비밀번호 — 계약 v2.36)이 실리는 라우트는 저장하지 않는다.
			// 저장하면 평문 비밀번호가 idempotency_keys에 보존 기간(TTL 정책이 없으면 영구) 동안 남는다 —
			// 그 비밀번호는 "응답에서 한 번만 보이고 어디에도 남지 않는다"가 설계였다(P71).
			// 두 라우트 모두 관리자가 드물게 누르는 생성이고, 스태프는 재가입 경로가 중복을 흡수한다.
			if r.Method == http.MethodPost && idemSecretResponsePaths[path] {
				next.ServeHTTP(w, r)
				return
			}

			// 본문을 끝까지 읽어 지문에 넣고 되돌려 놓는다(상한 초과면 멱등 없이 통과).
			head, err := io.ReadAll(io.LimitReader(r.Body, idemMaxReqBody+1))
			if err != nil {
				writeErr(w, r, jsonErrMessage(err))
				return
			}
			if len(head) > idemMaxReqBody {
				r.Body = struct {
					io.Reader
					io.Closer
				}{io.MultiReader(bytes.NewReader(head), r.Body), r.Body}
				next.ServeHTTP(w, r)
				return
			}
			r.Body = io.NopCloser(bytes.NewReader(head))

			id := sha256Hex([]byte(p.UID), []byte(key))
			fp := sha256Hex([]byte(r.Method), []byte(path), head)

			st := h.svc.store
			out, err := st.ReserveIdempotency(r.Context(), id, fp, time.Now())
			if err != nil {
				log.Printf("idempotency reserve failed: %s %s: %v", r.Method, r.URL.Path, err)
				writeTemporarilyUnavailable(w)
				return
			}
			switch out.Kind {
			case store.IdempotencyReplay:
				if out.ContentType != "" {
					w.Header().Set("Content-Type", out.ContentType)
				}
				w.Header().Set("Cache-Control", "no-store")
				w.Header().Set(idempotencyReplayedHdr, "true")
				w.WriteHeader(out.Status)
				_, _ = w.Write(out.Body)
				return
			case store.IdempotencyMismatch:
				writeJSON(w, http.StatusUnprocessableEntity, errBodyWithCode{Error: "같은 요청 키가 다른 내용에 쓰였어요", Code: codeIdempotencyReused})
				return
			case store.IdempotencyInProgress:
				w.Header().Set("Retry-After", "1")
				writeJSON(w, http.StatusConflict, errBodyWithCode{Error: "같은 요청을 처리하고 있어요 — 잠시 후 다시 시도해주세요", Code: codeIdempotencyInProgress})
				return
			}

			// Reserved — 핸들러를 실행하고 결과를 기록한다. ctx는 분리한다: 클라이언트가 끊어도
			// 장부 정리가 건너뛰어지면 안 된다(pending이 lease 동안 남아 재시도가 409로 막힌다).
			bg := func() (context.Context, context.CancelFunc) {
				return context.WithTimeout(context.WithoutCancel(r.Context()), 5*time.Second)
			}
			rec := &idemRecorder{ResponseWriter: w}
			panicked := true
			defer func() {
				if panicked { // recoverJSON이 500을 만들도록 다시 던진다 — 먼저 선점을 푼다.
					ctx, cancel := bg()
					defer cancel()
					if err := st.ReleaseIdempotency(ctx, id); err != nil {
						log.Printf("idempotency release after panic failed: %v", err)
					}
				}
			}()
			next.ServeHTTP(rec, r)
			panicked = false

			status := rec.status
			if status == 0 {
				status = http.StatusOK
			}
			ctx, cancel := bg()
			defer cancel()
			if status >= 200 && status < 300 && !rec.overflow {
				// 기록 실패는 몇 번 다시 해 본다. 끝내 실패하면 Release하지 **않는다** — 그러면 같은 키가 곧바로
				// 재실행된다. 다만 이것도 완전한 방어는 아니다(P80 반박 검토 MEDIUM 정정): pending이 남으면 lease
				// (60s) 동안만 409로 막히고, 그 뒤 같은 키가 오면 "요청 도중 죽은 인스턴스"와 구별할 수 없어 인수 →
				// **재실행**된다. 그래서 여기 재시도가 실질 방어선이고, 남는 위험은 "핸들러 성공 직후 Firestore 쓰기가
				// 세 번 연속 실패 + 60초 뒤 같은 키 재클릭"이 겹칠 때뿐이다 — 로그로 남겨 사람이 본다.
				var err error
				for i := 0; i < 3; i++ {
					if err = st.CompleteIdempotency(ctx, id, status, w.Header().Get("Content-Type"), rec.buf.Bytes()); err == nil || ctx.Err() != nil {
						break
					}
					time.Sleep(time.Duration(100*(i+1)) * time.Millisecond)
				}
				if err != nil {
					log.Printf("idempotency complete failed after retries (lease expiry may re-run this key): %s %s: %v", r.Method, r.URL.Path, err)
				}
				return
			}
			// 4xx·5xx·너무 큰 응답 — 저장하지 않는다. 고친/나중의 재시도가 실제로 실행돼야 한다.
			if err := st.ReleaseIdempotency(ctx, id); err != nil {
				log.Printf("idempotency release failed: %v", err)
			}
		})
	}
}

func writeTemporarilyUnavailable(w http.ResponseWriter) {
	w.Header().Set("Retry-After", "2")
	writeJSON(w, http.StatusServiceUnavailable, errBodyWithCode{Error: "서버가 잠시 바빠요 — 잠시 후 다시 시도해주세요", Code: codeTemporarilyDown})
}
