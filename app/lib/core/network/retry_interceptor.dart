import 'dart:async';
import 'dart:convert';
import 'dart:io' show SocketException;
import 'dart:math';

import 'package:dio/dio.dart';

/// 재시도 대상 "전송 실패" 종류인가 — 연결·타임아웃·소켓 예외(응답을 못 받았다).
///
/// 인터셉터·[guardApi]가 같은 기준을 쓰도록 한 곳에 둔다.
bool isTransportFailure(DioException e) {
  switch (e.type) {
    case DioExceptionType.connectionError:
    case DioExceptionType.connectionTimeout:
    case DioExceptionType.sendTimeout:
    case DioExceptionType.receiveTimeout:
      return true;
    case DioExceptionType.unknown:
      return e.error is SocketException;
    default:
      return false;
  }
}

/// 502/503/504 — 서버(또는 앞단)가 지금 못 받는다.
bool isUnavailableStatus(int? status) =>
    status == 502 || status == 503 || status == 504;

/// `Retry-After`(초). 없거나 정수 초가 아니면 null (HTTP-date 형식은 무시한다).
Duration? retryAfterOf(DioException e) {
  final raw = e.response?.headers.value('retry-after');
  if (raw == null) return null;
  final secs = int.tryParse(raw.trim());
  if (secs == null || secs < 0) return null;
  return Duration(seconds: secs);
}

bool _isIdempotencyInProgress(DioException e) {
  if (e.response?.statusCode != 409) return false;
  var data = e.response?.data;
  if (data is String) {
    try {
      data = jsonDecode(data);
    } catch (_) {
      return false;
    }
  }
  return data is Map && data['code'] == 'idempotency_in_progress';
}

/// 응답이 우리 서버의 JSON인가 — content-type에 json이 있거나 바디가 Map.
/// 아니면(Google 프런트엔드·Hosting의 HTML 502/503) 컨테이너가 답하지 않은 것이다.
bool isJsonResponse(DioException e) {
  final r = e.response;
  if (r == null) return false;
  if (r.data is Map) return true;
  final ct = r.headers.value('content-type');
  return ct != null && ct.toLowerCase().contains('json');
}

/// 메서드와 무관하게 "일시적인 실패"인가(재시도해 볼 만한가).
/// 401/403/그 밖의 4xx/500은 아니다.
bool isTransientDioError(DioException e) {
  if (isTransportFailure(e)) return true;
  if (e.type != DioExceptionType.badResponse) return false;
  final status = e.response?.statusCode;
  if (isUnavailableStatus(status)) return true;
  if (status == 429) return retryAfterOf(e) != null;
  return _isIdempotencyInProgress(e);
}

/// 일시적 실패를 짧게 재시도하는 인터셉터.
///
/// `dio.fetch(requestOptions)`로 다시 보내므로 **모든 인터셉터가 다시 돈다** — 토큰은
/// 새로 붙고, 같은 `Idempotency-Key` 헤더가 그대로 실린다. 재시도 요청이 또 실패하면
/// 그 요청의 인터셉터 체인이 다음 재시도를 맡고(시도 횟수는 `extra`로 이어진다), 이쪽은
/// 그 최종 결과를 전달만 한다.
///
/// 메서드 게이트: GET/HEAD/PUT/DELETE는 항상, POST는 `Idempotency-Key`가 있을 때만
/// (서버가 같은 키를 한 번만 처리하므로 안전). 바디가 스트림(FormData 등)이면 다시 보낼 수
/// 없어 재시도하지 않는다.
class RetryInterceptor extends Interceptor {
  RetryInterceptor({
    required this.dio,
    this.onOutage,
    this.onSuccess,
    Future<void> Function(Duration)? sleep,
    Random? random,
    DateTime Function()? now,
    this.maxRetries = 4,
    this.maxElapsed = const Duration(seconds: 20),
    this.maxRetryAfter = const Duration(seconds: 5),
  }) : _sleep = sleep ?? Future<void>.delayed,
       _random = random ?? Random(),
       _now = now ?? DateTime.now;

  final Dio dio;

  /// 재시도 가능한 종류의 실패를 끝내 못 넘겼을 때(포기하거나 재시도가 허용되지 않을 때).
  final void Function()? onOutage;

  /// 성공 응답을 받았을 때.
  final void Function()? onSuccess;

  final int maxRetries;
  final Duration maxElapsed;
  final Duration maxRetryAfter;
  final Future<void> Function(Duration) _sleep;
  final Random _random;
  final DateTime Function() _now;

  static const attemptKey = 'retry_attempt';
  static const startKey = 'retry_started_at';
  static const noRetryKey = 'no_retry';

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    options.extra.putIfAbsent(startKey, () => _now().millisecondsSinceEpoch);
    handler.next(options);
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    onSuccess?.call();
    handler.next(response);
  }

  @override
  Future<void> onError(
    DioException err,
    ErrorInterceptorHandler handler,
  ) async {
    if (!isTransientDioError(err)) {
      handler.next(err);
      return;
    }
    final ro = err.requestOptions;
    // 요청 인터셉터가 먼저 거절한 경우(토큰 실패)엔 onRequest가 못 돌았을 수 있다.
    ro.extra.putIfAbsent(startKey, () => _now().millisecondsSinceEpoch);
    final attempt = (ro.extra[attemptKey] as int?) ?? 0;

    final wait = _allowed(ro, err) ? _nextWait(ro, err, attempt) : null;
    if (wait == null) {
      onOutage?.call();
      handler.next(err);
      return;
    }

    await _sleep(wait);
    ro.extra[attemptKey] = attempt + 1;
    try {
      handler.resolve(await dio.fetch<dynamic>(ro));
    } on DioException catch (e) {
      handler.reject(e);
    }
  }

  bool _allowed(RequestOptions ro, DioException err) {
    if (ro.extra[noRetryKey] == true) return false;
    if (ro.data is Stream || ro.data is FormData) return false;
    switch (ro.method.toUpperCase()) {
      case 'GET':
      case 'HEAD':
      case 'PUT':
      case 'DELETE':
        return true;
      case 'POST':
        if (!ro.headers.keys.any((k) => k.toLowerCase() == 'idempotency-key')) {
          return false;
        }
        // 우리 서버가 JSON으로 답한 5xx는 핸들러가 **실행됐다**(일부 커밋 후 실패 가능)
        // — 서버는 비-2xx에서 키를 풀어 같은 키 재시도가 다시 실행된다. 재시도하지 않는다.
        // 컨테이너가 답하지 않은 경우(전송 실패·HTML 502/503/504)와 서버가 중복을 막는
        // 경우(409 in_progress·429)만 안전하다.
        if (isUnavailableStatus(err.response?.statusCode) &&
            isJsonResponse(err)) {
          return false;
        }
        return true;
      default:
        return false;
    }
  }

  /// 다음 재시도까지 기다릴 시간. 예산(횟수·총 경과)을 넘으면 null.
  Duration? _nextWait(RequestOptions ro, DioException err, int attempt) {
    final n = attempt + 1;
    if (n > maxRetries) return null;
    final retryAfter = retryAfterOf(err);
    Duration wait;
    if (retryAfter != null) {
      wait = retryAfter < maxRetryAfter ? retryAfter : maxRetryAfter;
    } else {
      final jitter = 0.75 + _random.nextDouble() * 0.5;
      wait = Duration(microseconds: (500000 * pow(2, n - 1) * jitter).round());
    }
    final started = ro.extra[startKey] as int?;
    final elapsed = started == null
        ? Duration.zero
        : Duration(milliseconds: _now().millisecondsSinceEpoch - started);
    if (elapsed + wait > maxElapsed) return null;
    return wait;
  }
}
