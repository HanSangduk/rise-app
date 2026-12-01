package api

// 요청 멱등 키(v2.40, P80) 미들웨어와 일시 장애 503 매핑의 계약 테스트 — 실제 라우터를 통과한다.
// 생성 라우트로는 POST /v1/members(NewDoc 랜덤 ID, 같은 번호 중복 허용)를 쓴다: 맹목 재시도가
// 중복 레코드를 만드는 바로 그 부류다.

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"regexp"
	"sort"
	"strings"
	"testing"
	"time"

	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"

	"github.com/ramsang/rise-backend/internal/config"
	"github.com/ramsang/rise-backend/internal/domain"
	"github.com/ramsang/rise-backend/internal/store"
)

// idemHook — hookStore에 멱등·회원 저장 훅을 덧붙인다(hookstore_test.go는 건드리지 않는다).
type idemHook struct{ *hookStore }

func (h idemHook) ReserveIdempotency(ctx context.Context, id, fp string, now time.Time) (store.IdempotencyOutcome, error) {
	if err := h.enter("ReserveIdempotency"); err != nil {
		return store.IdempotencyOutcome{}, err
	}
	return h.hookStore.Store.ReserveIdempotency(ctx, id, fp, now)
}

func (h idemHook) SaveMember(ctx context.Context, centerID string, m *domain.Member) (string, error) {
	if err := h.enter("SaveMember"); err != nil {
		return "", err
	}
	return h.hookStore.Store.SaveMember(ctx, centerID, m)
}

func newIdemEnv(t *testing.T) (http.Handler, *hookStore) {
	t.Helper()
	cfg := config.Config{DefaultCenterID: testCenter}
	h := newHookStore(store.NewMemory())
	auth, err := NewAuthenticator(context.Background(), cfg, idemHook{h})
	if err != nil {
		t.Fatal(err)
	}
	return NewRouter(NewHandlers(NewService(idemHook{h}, cfg, nil)), auth, []string{"https://admin.example"}), h
}

func idemDo(r http.Handler, method, path, uid, key, body string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(method, path, strings.NewReader(body))
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("X-Dev-Uid", uid)
	req.Header.Set("X-Dev-Role", "owner")
	if key != "" {
		req.Header.Set("Idempotency-Key", key)
	}
	rec := httptest.NewRecorder()
	r.ServeHTTP(rec, req)
	return rec
}

func memberBody(name, phone string) string {
	return `{"name":"` + name + `","phone":"` + phone + `","status":"active"}`
}

func countMembers(t *testing.T, h *hookStore) int {
	t.Helper()
	ms, err := h.Store.ListMembers(context.Background(), testCenter, "", "")
	if err != nil {
		t.Fatal(err)
	}
	return len(ms)
}

func errCode(t *testing.T, rec *httptest.ResponseRecorder) string {
	t.Helper()
	var b struct {
		Code string `json:"code"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &b); err != nil {
		t.Fatalf("본문 파싱: %v (%s)", err, rec.Body.String())
	}
	return b.Code
}

func TestIdempotencySameKeyCreatesOneRecordAndReplays(t *testing.T) {
	r, h := newIdemEnv(t)
	body := memberBody("멱등회원", "010-1111-2222")
	first := idemDo(r, "POST", "/v1/members", "owner1", "key-1", body)
	if first.Code != http.StatusOK {
		t.Fatalf("first = %d %s", first.Code, first.Body)
	}
	if first.Header().Get("Idempotent-Replayed") != "" {
		t.Fatal("첫 응답에 Idempotent-Replayed가 있으면 안 된다")
	}
	second := idemDo(r, "POST", "/v1/members", "owner1", "key-1", body)
	if second.Code != first.Code || second.Body.String() != first.Body.String() {
		t.Fatalf("replay 불일치: %d %s vs %d %s", second.Code, second.Body, first.Code, first.Body)
	}
	if second.Header().Get("Idempotent-Replayed") != "true" {
		t.Fatal("replay 응답에 Idempotent-Replayed: true가 없다")
	}
	if got := second.Header().Get("Content-Type"); got != first.Header().Get("Content-Type") {
		t.Fatalf("Content-Type = %q", got)
	}
	if n := countMembers(t, h); n != 1 {
		t.Fatalf("회원 %d명 — 정확히 1명이어야 한다", n)
	}
}

func TestIdempotencyDifferentKeysCreateTwo(t *testing.T) {
	r, h := newIdemEnv(t)
	body := memberBody("두명", "010-1111-2222")
	idemDo(r, "POST", "/v1/members", "owner1", "key-a", body)
	idemDo(r, "POST", "/v1/members", "owner1", "key-b", body)
	if n := countMembers(t, h); n != 2 {
		t.Fatalf("회원 %d명, want 2", n)
	}
}

func TestIdempotencySameKeyDifferentBodyIs422(t *testing.T) {
	r, h := newIdemEnv(t)
	idemDo(r, "POST", "/v1/members", "owner1", "key-1", memberBody("가", "010-1111-2222"))
	rec := idemDo(r, "POST", "/v1/members", "owner1", "key-1", memberBody("나", "010-3333-4444"))
	if rec.Code != http.StatusUnprocessableEntity || errCode(t, rec) != "idempotency_key_reused" {
		t.Fatalf("= %d %s", rec.Code, rec.Body)
	}
	if n := countMembers(t, h); n != 1 {
		t.Fatalf("회원 %d명, want 1", n)
	}
}

func TestIdempotencyKeysAreScopedPerUser(t *testing.T) {
	r, h := newIdemEnv(t)
	body := memberBody("공유키", "010-1111-2222")
	a := idemDo(r, "POST", "/v1/members", "owner1", "same", body)
	b := idemDo(r, "POST", "/v1/members", "owner2", "same", body)
	if a.Code != 200 || b.Code != 200 || b.Header().Get("Idempotent-Replayed") != "" {
		t.Fatalf("다른 사용자는 독립이어야 한다: %d %d replayed=%q", a.Code, b.Code, b.Header().Get("Idempotent-Replayed"))
	}
	if n := countMembers(t, h); n != 2 {
		t.Fatalf("회원 %d명, want 2", n)
	}
}

func TestIdempotencyHandler4xxIsNotStored(t *testing.T) {
	r, h := newIdemEnv(t)
	bad := idemDo(r, "POST", "/v1/members", "owner1", "key-1", `{"name":"","phone":"x"}`)
	if bad.Code != http.StatusBadRequest {
		t.Fatalf("bad = %d %s", bad.Code, bad.Body)
	}
	ok := idemDo(r, "POST", "/v1/members", "owner1", "key-1", memberBody("고침", "010-1111-2222"))
	if ok.Code != http.StatusOK || ok.Header().Get("Idempotent-Replayed") != "" {
		t.Fatalf("고친 재시도는 실행돼야 한다: %d %s", ok.Code, ok.Body)
	}
	if n := countMembers(t, h); n != 1 {
		t.Fatalf("회원 %d명, want 1", n)
	}
}

func TestIdempotencyNoHeaderIsUnchanged(t *testing.T) {
	r, h := newIdemEnv(t)
	body := memberBody("헤더없음", "010-1111-2222")
	for i := 0; i < 2; i++ {
		rec := idemDo(r, "POST", "/v1/members", "owner1", "", body)
		if rec.Code != 200 || rec.Header().Get("Idempotent-Replayed") != "" {
			t.Fatalf("= %d", rec.Code)
		}
	}
	if n := countMembers(t, h); n != 2 {
		t.Fatalf("회원 %d명, want 2", n)
	}
	if h.callCount("ReserveIdempotency") != 0 {
		t.Fatal("헤더 없는 요청이 멱등 저장소를 건드렸다")
	}
}

func TestIdempotencyApiPrefixIsEquivalent(t *testing.T) {
	r, h := newIdemEnv(t)
	body := memberBody("접두사", "010-1111-2222")
	first := idemDo(r, "POST", "/api/v1/members", "owner1", "key-1", body)
	second := idemDo(r, "POST", "/v1/members", "owner1", "key-1", body)
	if first.Code != 200 || second.Header().Get("Idempotent-Replayed") != "true" || second.Body.String() != first.Body.String() {
		t.Fatalf("/api/v1 → /v1 replay 실패: %d %d %q", first.Code, second.Code, second.Header().Get("Idempotent-Replayed"))
	}
	if n := countMembers(t, h); n != 1 {
		t.Fatalf("회원 %d명, want 1", n)
	}
}

func TestIdempotencyInvalidKeyIs400(t *testing.T) {
	r, h := newIdemEnv(t)
	for _, k := range []string{"has space", "한글키", strings.Repeat("a", 129), "a/b"} {
		rec := idemDo(r, "POST", "/v1/members", "owner1", k, memberBody("x", "010-1111-2222"))
		if rec.Code != http.StatusBadRequest || errCode(t, rec) != "idempotency_key_invalid" {
			t.Fatalf("key=%q → %d %s", k, rec.Code, rec.Body)
		}
	}
	if n := countMembers(t, h); n != 0 {
		t.Fatalf("회원 %d명, want 0", n)
	}
}

func TestIdempotencyInFlightDuplicateIs409(t *testing.T) {
	r, h := newIdemEnv(t)
	reached, release := make(chan struct{}), make(chan struct{})
	h.before = func(op string, n int) {
		if op == "SaveMember" && n == 1 {
			close(reached)
			<-release
		}
	}
	done := make(chan *httptest.ResponseRecorder, 1)
	body := memberBody("동시", "010-1111-2222")
	go func() { done <- idemDo(r, "POST", "/v1/members", "owner1", "key-1", body) }()
	<-reached
	dup := idemDo(r, "POST", "/v1/members", "owner1", "key-1", body)
	if dup.Code != http.StatusConflict || errCode(t, dup) != "idempotency_in_progress" || dup.Header().Get("Retry-After") != "1" {
		t.Fatalf("dup = %d %s retry-after=%q", dup.Code, dup.Body, dup.Header().Get("Retry-After"))
	}
	close(release)
	if first := <-done; first.Code != 200 {
		t.Fatalf("first = %d", first.Code)
	}
	if n := countMembers(t, h); n != 1 {
		t.Fatalf("회원 %d명, want 1", n)
	}
}

func TestIdempotencyReserveErrorIs503(t *testing.T) {
	r, h := newIdemEnv(t)
	h.fail = func(op string, n int) error {
		if op == "ReserveIdempotency" {
			return errors.New("datastore down")
		}
		return nil
	}
	rec := idemDo(r, "POST", "/v1/members", "owner1", "key-1", memberBody("x", "010-1111-2222"))
	if rec.Code != http.StatusServiceUnavailable || errCode(t, rec) != "temporarily_unavailable" || rec.Header().Get("Retry-After") != "2" {
		t.Fatalf("= %d %s %q", rec.Code, rec.Body, rec.Header().Get("Retry-After"))
	}
	if n := countMembers(t, h); n != 0 {
		t.Fatal("Reserve 실패 시 핸들러가 실행되면 안 된다")
	}
}

func TestIdempotencyLeaseExpiryAllowsRetryAfterCrash(t *testing.T) {
	// 인스턴스가 요청 도중 죽어 pending이 남은 상황 — lease가 지나면 같은 키 재시도가 실행된다.
	r, h := newIdemEnv(t)
	id := sha256Hex([]byte("owner1"), []byte("key-1"))
	body := memberBody("복구", "010-1111-2222")
	fp := sha256Hex([]byte("POST"), []byte("/v1/members"), []byte(body))
	past := time.Now().Add(-2 * store.IdempotencyLease)
	if o, _ := h.Store.ReserveIdempotency(context.Background(), id, fp, past); o.Kind != store.IdempotencyReserved {
		t.Fatal("seed")
	}
	rec := idemDo(r, "POST", "/v1/members", "owner1", "key-1", body)
	if rec.Code != 200 || countMembers(t, h) != 1 {
		t.Fatalf("= %d", rec.Code)
	}
}

// ---- 일시 장애 503 ----

func TestWriteErrTransientMapping(t *testing.T) {
	cases := []struct {
		name string
		err  error
		want int
	}{
		{"unavailable", status.Error(codes.Unavailable, "x"), 503},
		{"deadline", status.Error(codes.DeadlineExceeded, "x"), 503},
		{"exhausted", status.Error(codes.ResourceExhausted, "x"), 503},
		{"aborted", status.Error(codes.Aborted, "x"), 503},
		{"wrapped", errors.Join(errors.New("ctx"), status.Error(codes.Unavailable, "x")), 503},
		{"ctx deadline", context.DeadlineExceeded, 503},
		{"ctx canceled", context.Canceled, 500},
		{"plain", errors.New("boom"), 500},
		{"grpc internal", status.Error(codes.Internal, "x"), 500},
		{"domain wins", domain.ErrSlotFull, 409},
	}
	for _, tc := range cases {
		rec := httptest.NewRecorder()
		writeErr(rec, httptest.NewRequest("GET", "/v1/x", nil), tc.err)
		if rec.Code != tc.want {
			t.Errorf("%s: %d, want %d", tc.name, rec.Code, tc.want)
		}
		if tc.want == 503 {
			if rec.Header().Get("Retry-After") != "2" || !strings.Contains(rec.Body.String(), `"temporarily_unavailable"`) {
				t.Errorf("%s: Retry-After=%q body=%s", tc.name, rec.Header().Get("Retry-After"), rec.Body)
			}
		}
	}
}

func TestRouteReturns503OnInjectedUnavailable(t *testing.T) {
	r, h := newIdemEnv(t)
	h.fail = func(op string, n int) error {
		if op == "SaveMember" {
			return status.Error(codes.Unavailable, "x")
		}
		return nil
	}
	rec := idemDo(r, "POST", "/v1/members", "owner1", "", memberBody("x", "010-1111-2222"))
	if rec.Code != 503 || errCode(t, rec) != "temporarily_unavailable" || rec.Header().Get("Retry-After") != "2" {
		t.Fatalf("= %d %s", rec.Code, rec.Body)
	}
	h.fail = func(op string, n int) error {
		if op == "SaveMember" {
			return errors.New("plain")
		}
		return nil
	}
	if rec := idemDo(r, "POST", "/v1/members", "owner1", "", memberBody("x", "010-1111-2222")); rec.Code != 500 {
		t.Fatalf("plain = %d", rec.Code)
	}
}

// 503 응답은 저장되지 않는다 — 같은 키 재시도가 실제로 실행된다.
func TestIdempotencyTransientFailureIsNotStored(t *testing.T) {
	r, h := newIdemEnv(t)
	h.fail = failFirst("SaveMember", status.Error(codes.Unavailable, "x"))
	body := memberBody("재시도", "010-1111-2222")
	if rec := idemDo(r, "POST", "/v1/members", "owner1", "key-1", body); rec.Code != 503 {
		t.Fatalf("first = %d", rec.Code)
	}
	if rec := idemDo(r, "POST", "/v1/members", "owner1", "key-1", body); rec.Code != 200 {
		t.Fatalf("retry = %d %s", rec.Code, rec.Body)
	}
	if n := countMembers(t, h); n != 1 {
		t.Fatalf("회원 %d명", n)
	}
}

func TestHealthDegradedHasRetryAfter(t *testing.T) {
	r, h := newIdemEnv(t)
	h.fail = func(op string, n int) error {
		if op == "GetPolicy" {
			return errors.New("down")
		}
		return nil
	}
	rec := idemDo(r, "GET", "/health", "owner1", "", "")
	if rec.Code != 503 || rec.Header().Get("Retry-After") != "15" {
		t.Fatalf("= %d retry-after=%q", rec.Code, rec.Header().Get("Retry-After"))
	}
}

func TestCORSExposesIdempotencyHeaders(t *testing.T) {
	r, _ := newIdemEnv(t)
	req := httptest.NewRequest("OPTIONS", "/v1/members", nil)
	req.Header.Set("Origin", "https://admin.example")
	rec := httptest.NewRecorder()
	r.ServeHTTP(rec, req)
	if !strings.Contains(rec.Header().Get("Access-Control-Allow-Headers"), "Idempotency-Key") {
		t.Fatalf("Allow-Headers = %q", rec.Header().Get("Access-Control-Allow-Headers"))
	}
	if got := rec.Header().Get("Access-Control-Expose-Headers"); got != "Retry-After, Idempotent-Replayed" {
		t.Fatalf("Expose-Headers = %q", got)
	}
	req = httptest.NewRequest("OPTIONS", "/v1/members", nil)
	req.Header.Set("Origin", "https://evil.example")
	rec = httptest.NewRecorder()
	r.ServeHTTP(rec, req)
	if rec.Header().Get("Access-Control-Expose-Headers") != "" {
		t.Fatal("허용되지 않은 origin에 노출 헤더가 붙었다")
	}
}

// ---- 일회성 비밀이 실리는 응답은 저장하지 않는다(P80 대표 검토) ----

func TestIdempotencySkipsSecretResponseRoutes(t *testing.T) {
	// POST /v1/staff·/v1/admin/centers는 initial_password를 응답에 싣는다 — 저장하면 평문 비밀번호가
	// idempotency_keys에 남는다. 두 라우트에서는 Reserve 자체가 일어나지 않아야 한다.
	r, h := newIdemEnv(t)
	reserves := func() int {
		h.mu.Lock()
		defer h.mu.Unlock()
		return h.counts["ReserveIdempotency"]
	}
	do := func(path, role, uid string) {
		req := httptest.NewRequest("POST", path, strings.NewReader(`{}`)) // 검증에서 4xx로 끝나도 무관
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("X-Dev-Uid", uid)
		req.Header.Set("X-Dev-Role", role)
		req.Header.Set("Idempotency-Key", "secret-key-1")
		r.ServeHTTP(httptest.NewRecorder(), req)
	}
	// 대조군 — 카운터가 실제로 도는지 먼저 확인한다(안 돌면 아래 0은 아무것도 증명하지 못한다).
	do("/v1/members", "owner", "owner1")
	if got := reserves(); got != 1 {
		t.Fatalf("대조군 Reserve 횟수 = %d, want 1", got)
	}
	do("/v1/staff", "owner", "owner1")
	do("/api/v1/staff", "owner", "owner1")
	do("/v1/admin/centers", "superadmin", "sa1")
	do("/api/v1/admin/centers", "superadmin", "sa1")
	if got := reserves(); got != 1 {
		t.Fatalf("비밀 응답 라우트에서 Reserve가 일어났다: 총 %d회", got)
	}
}

func TestIdempotencySecretRouteListCoversAllPasswordFields(t *testing.T) {
	// 응답 타입에 비밀번호 필드가 새로 생기면 idemSecretResponsePaths도 함께 늘려야 한다 — 기억이 아니라
	// 이 시험이 잡는다. 비밀번호 json 태그를 가진 파일 집합이 바뀌면 빨갛게 된다.
	entries, err := os.ReadDir(".")
	if err != nil {
		t.Fatal(err)
	}
	var files []string
	for _, e := range entries {
		n := e.Name()
		if !strings.HasSuffix(n, ".go") || strings.HasSuffix(n, "_test.go") {
			continue
		}
		b, err := os.ReadFile(n)
		if err != nil {
			t.Fatal(err)
		}
		if regexp.MustCompile("json:\"[a-z_]*password").Match(b) {
			files = append(files, n)
		}
	}
	sort.Strings(files)
	want := []string{"service.go", "service_admin.go"}
	if strings.Join(files, ",") != strings.Join(want, ",") || len(idemSecretResponsePaths) != 2 {
		t.Fatalf("비밀번호 필드가 있는 파일 = %v (want %v), idemSecretResponsePaths = %v — 새 비밀 응답 라우트를 목록에 더할 것",
			files, want, idemSecretResponsePaths)
	}
}

// ---- 기록(Complete) 실패는 몇 번 다시 해 본다(P80 반박 검토 MEDIUM) ----

func (h idemHook) CompleteIdempotency(ctx context.Context, id string, status int, contentType string, body []byte) error {
	if err := h.enter("CompleteIdempotency"); err != nil {
		return err
	}
	return h.hookStore.Store.CompleteIdempotency(ctx, id, status, contentType, body)
}

func TestIdempotencyCompleteRetriesTransientFailure(t *testing.T) {
	// 핸들러는 성공했는데 결과 기록이 일시적으로 두 번 실패 → 세 번째에 기록돼야 한다. 기록을 한 번만 시도하면
	// pending이 남아 같은 키 재클릭이 409로 막히고, 60초 뒤엔 인수돼 **재실행**된다(회원 2명 재현).
	r, h := newIdemEnv(t)
	h.fail = func(op string, n int) error {
		if op == "CompleteIdempotency" && n <= 2 {
			return status.Error(codes.Unavailable, "blip")
		}
		return nil
	}
	body := memberBody("기록재시도", "010-3333-4444")
	first := idemDo(r, "POST", "/v1/members", "owner1", "key-complete", body)
	if first.Code != 200 {
		t.Fatalf("first = %d %s", first.Code, first.Body.String())
	}
	second := idemDo(r, "POST", "/v1/members", "owner1", "key-complete", body)
	if second.Code != 200 || second.Header().Get("Idempotent-Replayed") != "true" {
		t.Fatalf("second = %d replayed=%q — 기록 재시도가 없으면 409(처리 중)가 된다", second.Code, second.Header().Get("Idempotent-Replayed"))
	}
	if got := countMembers(t, h); got != 1 {
		t.Fatalf("members = %d, want 1", got)
	}
}
