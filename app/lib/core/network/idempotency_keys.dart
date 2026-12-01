import 'dart:convert';
import 'dart:math';

import 'package:dio/dio.dart';

import 'retry_interceptor.dart';

/// 변경 요청(POST/PUT/DELETE)에 붙일 `Idempotency-Key`를 관리한다.
///
/// 같은 동작(메서드+경로+쿼리+바디가 같은 요청)이 **일시적 실패**로 끝나면 키를 10분간
/// 기억해, 사용자가 같은 버튼을 다시 눌렀을 때 같은 키로 보낸다 — 서버가 첫 요청을
/// 처리했는데 응답만 못 받은 경우에도 이중 처리 없이 저장된 응답을 돌려받는다.
/// 성공하거나 확정 실패(4xx 등)면 잊는다.
class IdempotencyKeyRegistry {
  IdempotencyKeyRegistry({
    DateTime Function()? now,
    Random? random,
    this.ttl = const Duration(minutes: 10),
  }) : _now = now ?? DateTime.now,
       _random = random ?? Random.secure();

  final Duration ttl;
  final DateTime Function() _now;
  final Random _random;
  final Map<String, (String key, DateTime at)> _remembered = {};

  /// 소문자 hex 32자(128비트).
  String newKey() {
    final b = StringBuffer();
    for (var i = 0; i < 16; i++) {
      b.write(_random.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return b.toString();
  }

  /// [fingerprint]로 기억된 키(만료 전)가 있으면 그것, 없으면 새 키.
  String keyFor(String fingerprint) {
    final hit = _remembered[fingerprint];
    if (hit != null) {
      if (_now().difference(hit.$2) < ttl) return hit.$1;
      _remembered.remove(fingerprint);
    }
    return newKey();
  }

  /// 일시적 실패로 끝났다 — 같은 동작의 재시도가 같은 키를 쓰도록 기억한다.
  void rememberTransient(String fingerprint, String key) {
    _remembered[fingerprint] = (key, _now());
    // 쌓이지 않게 만료분을 치운다.
    _remembered.removeWhere((_, v) => _now().difference(v.$2) >= ttl);
  }

  /// 성공했거나 확정 실패 — 더는 같은 키를 쓰지 않는다.
  void forget(String fingerprint) => _remembered.remove(fingerprint);

  /// 기억을 전부 비운다 — 변경 요청이 하나라도 성공하면 사용자는 다음 단계로 넘어간 것이다
  /// (A→B→A에서 오래된 키가 옛 응답을 재생하지 않게).
  void clearAll() => _remembered.clear();

  int get rememberedCount => _remembered.length;

  /// 메서드+경로+쿼리+바디. 바디를 JSON으로 만들 수 없거나 FormData·스트림이면 null
  /// (= 매번 새 키).
  static String? fingerprint(RequestOptions o) {
    final data = o.data;
    if (data is FormData || data is Stream) return null;
    try {
      return '${o.method.toUpperCase()} ${o.path} '
          '${jsonEncode(o.queryParameters)} ${jsonEncode(data)}';
    } catch (_) {
      return null;
    }
  }
}

/// POST/PUT/DELETE에 `Idempotency-Key`를 자동으로 붙이는 인터셉터(호출부가 직접 준 키는 존중).
class IdempotencyInterceptor extends Interceptor {
  IdempotencyInterceptor(this.registry);

  final IdempotencyKeyRegistry registry;

  static const header = 'Idempotency-Key';
  static const _fpKey = 'idem_fingerprint';
  static const _autoKey = 'idem_auto';

  static bool _wantsKey(String method) {
    final m = method.toUpperCase();
    return m == 'POST' || m == 'PUT' || m == 'DELETE';
  }

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    if (_wantsKey(options.method) &&
        !options.headers.keys.any(
          (k) => k.toLowerCase() == 'idempotency-key',
        )) {
      final fp = IdempotencyKeyRegistry.fingerprint(options);
      options.headers[header] = fp == null
          ? registry.newKey()
          : registry.keyFor(fp);
      options.extra[_autoKey] = true;
      if (fp != null) options.extra[_fpKey] = fp;
    }
    handler.next(options);
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    _forget(response.requestOptions);
    // 변경 요청 성공 = 사용자가 다음으로 넘어갔다 — 남은 기억은 옛 동작의 것이다.
    if (_wantsKey(response.requestOptions.method)) registry.clearAll();
    handler.next(response);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    final ro = err.requestOptions;
    final fp = ro.extra[_fpKey] as String?;
    if (ro.extra[_autoKey] == true && fp != null) {
      final key = ro.headers[header]?.toString();
      if (isTransientDioError(err) && key != null) {
        registry.rememberTransient(fp, key);
      } else {
        registry.forget(fp);
      }
    }
    handler.next(err);
  }

  void _forget(RequestOptions ro) {
    final fp = ro.extra[_fpKey] as String?;
    if (ro.extra[_autoKey] == true && fp != null) registry.forget(fp);
  }
}
