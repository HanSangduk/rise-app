import 'package:dio/dio.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart' show Provider;
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:rise_member/core/network/api_config.dart';
import 'package:rise_member/core/network/dev_session.dart';
import 'package:rise_member/core/network/idempotency_keys.dart';
import 'package:rise_member/core/network/retry_interceptor.dart';
import 'package:rise_member/core/network/server_recovery.dart';
import 'package:rise_member/core/session/session_provider.dart';

part 'dio_client.g.dart';

/// 현재 로그인 사용자의 Firebase ID 토큰을 가져오는 함수 — 테스트에서 갈아끼운다.
///
/// 반환: 로그인 안 됨/Firebase 미초기화(dev·테스트 경로)면 null, 로그인돼 있으면 토큰.
/// **로그인돼 있는데 토큰을 못 받으면 예외를 그대로 던진다**(네트워크 장애 중 갱신 실패 등).
typedef IdTokenFetcher = Future<String?> Function();

final idTokenFetcherProvider = Provider<IdTokenFetcher>(
  (ref) => firebaseIdToken,
);

Future<String?> firebaseIdToken() async {
  User? user;
  try {
    user = FirebaseAuth.instance.currentUser;
  } catch (_) {
    return null; // Firebase 미초기화(테스트) — dev 헤더 경로로 계속.
  }
  if (user == null) return null;
  return resolveSignedInToken(user.getIdToken);
}

/// 로그인된 사용자의 토큰 획득 — Firebase 없이 시험하려고 getter를 받는다.
/// 신원 상실이면 null(Bearer 없이 → 서버 401 → 세션 정리), 그 밖의 실패는 그대로 던진다(일시 장애).
Future<String?> resolveSignedInToken(
  Future<String?> Function() getIdToken,
) async {
  try {
    return await getIdToken();
  } on FirebaseAuthException catch (e) {
    // 신원 자체가 사라진 실패(계정 정지·삭제·토큰 폐기)는 **일시 장애가 아니다** — 재시도해도 같고,
    // 종전처럼 Bearer 없이 보내 서버 401 → 세션 정리(로그인으로)가 맞다. 이걸 일시 장애로 접으면
    // 정지된 계정이 20초 재시도 끝에 "서버에 연결할 수 없어요"만 보고 영영 로그인으로 못 간다(P80 대표 검토).
    if (isIdentityLostTokenError(e.code)) return null;
    rethrow;
  }
}

/// getIdToken 실패 중 **신원 상실**(재시도로 안 낫는 것)인가. 그 밖(network-request-failed·
/// too-many-requests·internal-error 등)은 일시 장애로 보고 요청을 보류·재시도한다.
bool isIdentityLostTokenError(String code) => const {
  'user-disabled',
  'user-not-found',
  'user-token-expired',
  'invalid-user-token',
}.contains(code);

/// 멱등 키 기억(사용자 의도 하나 = 키 하나) — **앱 수명 동안 하나**. dio provider는 autoDispose라
/// 거기에 붙이면 화면 전환 사이에 기억이 사라져, 응답을 못 받은 결제·예약을 다시 누를 때 새 키가
/// 나간다(서버가 중복을 못 막는다). 컨테이너 단위라 시험끼리는 섞이지 않는다.
final idempotencyKeyRegistryProvider = Provider<IdempotencyKeyRegistry>(
  (ref) => IdempotencyKeyRegistry(),
);

/// 공용 Dio 클라이언트 — 인증 헤더 인터셉터 포함.
/// dev 모드: `X-Dev-Role` / `X-Dev-Uid`. 운영: `Authorization: Bearer <Firebase ID token>`.
@riverpod
Dio dio(Ref ref) {
  final devSession = ref.watch(devSessionProvider);
  final fetchIdToken = ref.read(idTokenFetcherProvider);

  final dio = Dio(
    BaseOptions(
      baseUrl: ApiConfig.baseUrl,
      connectTimeout: const Duration(milliseconds: ApiConfig.connectTimeoutMs),
      receiveTimeout: const Duration(milliseconds: ApiConfig.receiveTimeoutMs),
      contentType: 'application/json',
    ),
  );

  dio.interceptors.add(
    InterceptorsWrapper(
      // 401 = 신원이 사라졌다(토큰 폐기·계정 삭제·다른 기기에서 탈퇴).
      // **여기서 세션을 비운다** — 라우터가 세션을 보고 로그인으로 되돌린다.
      //
      // 403은 건드리지 않는다: 신원은 멀쩡한데 권한이 없다는 뜻이라(담당 아닌 코치,
      // 탈퇴 회원의 잔여 호출) 그걸로 로그아웃시키면 정상 거절이 세션 종료로 번진다.
      //
      // 토큰 갱신 자체는 Firebase SDK가 한다(`getIdToken()`은 만료가 임박하면 알아서
      // 새로 받아온다) — 여기까지 401이 왔다는 건 갱신으로 살릴 수 없는 상태다.
      //
      // **공개 경로(`/v1/public/*`)의 401은 예외다**(P56 L10 후속). 그 경로는 신원을 보지
      // 않으므로 거기서 온 401은 "신원 상실"이 아니라 **구서버**(경로가 아직 없어 auth
      // 미들웨어가 먼저 받은 경우)이거나 헤더 첨부 실패다. 그걸로 세션을 지우면 상호 한 줄
      // 읽으러 간 요청이 회원을 로그아웃시킨다 — 홈 헤더·마이 탭이 이 provider를 읽는다.
      onError: (e, handler) {
        if (e.response?.statusCode == 401 &&
            !isPublicApiPath(e.requestOptions.path)) {
          ref
              .read(sessionProvider.notifier)
              .clear(reason: SessionEndReason.unauthorized);
        }
        handler.next(e);
      },
      onRequest: (options, handler) async {
        // 인증 이중화(P06 마이그레이션 안전장치): Firebase 로그인 상태면 Bearer를
        // 항상 첨부하고, dev 헤더도 기존대로 유지 — 둘 다 와도 백엔드가 모드별로
        // 하나만 사용한다. 미초기화(테스트)·미로그인은 조용히 스킵해 dev 백엔드 흐름을
        // 막지 않는다.
        //
        // **로그인돼 있는데 토큰을 못 받으면 요청을 보내지 않는다.** 종전엔 Bearer 없이
        // 나가 서버 401 → 세션 삭제(강제 로그아웃·SMS 재인증)로 이어졌다 — 서버가 죽은
        // 동안(토큰 갱신도 네트워크가 필요하다)엔 재인증조차 불가능하다. connectionError로
        // 거절해 일시적 실패로 다룬다(재시도 인터셉터가 다시 시도한다).
        try {
          final token = await fetchIdToken();
          if (token != null) {
            options.headers['Authorization'] = 'Bearer $token';
          }
        } catch (e) {
          handler.reject(
            DioException(
              type: DioExceptionType.connectionError,
              requestOptions: options,
              error: e,
            ),
            true, // 뒤따르는 에러 인터셉터(재시도)도 타게 한다.
          );
          return;
        }
        if (devSession.enabled) {
          options.headers['X-Dev-Role'] = DevSession.role;
          options.headers['X-Dev-Uid'] = devSession.uid;
        }
        handler.next(options);
      },
    ),
  );

  // 순서 = 인증/401 → 멱등키 → 재시도. dio는 onRequest를 등록 순서로, onError도 등록
  // 순서로 부른다. 재시도(`dio.fetch`)는 전체 체인을 다시 돌므로 토큰이 새로 붙고, 401은
  // 재시도 대상이 아니라(인증 인터셉터가 먼저 세션을 비운 뒤) 다시 보내지 않는다.
  // keepAlive 노티파이어를 미리 잡아 둔다 — dio provider가 autoDispose라 요청이 날아가는
  // 동안 ref가 해제돼도 장애 보고는 유실되지 않는다.
  final recovery = ref.read(serverRecoveryProvider.notifier);
  final keys = ref.read(idempotencyKeyRegistryProvider);
  dio.interceptors.add(IdempotencyInterceptor(keys));
  dio.interceptors.add(
    RetryInterceptor(
      dio: dio,
      onOutage: recovery.reportOutage,
      onSuccess: recovery.reportSuccess,
    ),
  );

  return dio;
}

/// 무인증 공개 경로인가 — `/v1/public/*`(+ Hosting 미러 `/api/v1/public/*`).
///
/// 이 목록은 계약(API계약_v1.md "무인증 표면")과 같아야 한다. 여기서 401을 받아도 신원이
/// 사라진 것이 아니므로 [dio]의 401 인터셉터가 세션을 비우지 않는다.
bool isPublicApiPath(String path) {
  final p = path.startsWith('http') ? Uri.parse(path).path : path;
  return p.startsWith('/v1/public/') || p.startsWith('/api/v1/public/');
}
