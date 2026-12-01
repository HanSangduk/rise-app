import 'dart:io' show SocketException;

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rise_member/core/network/api_result_guard.dart';
import 'package:rise_member/core/result/failure.dart';
import 'package:rise_member/core/result/result.dart';

Future<Failure> _of(DioException e) async =>
    ((await guardApi<int>(() async => throw e)) as Err<int>).failure;

DioException _status(int s, {Object? body}) {
  final ro = RequestOptions(path: '/x');
  return DioException(
    requestOptions: ro,
    type: DioExceptionType.badResponse,
    response: Response<Object?>(requestOptions: ro, statusCode: s, data: body),
  );
}

void main() {
  for (final s in [502, 503, 504]) {
    test('$s -> ServiceUnavailableFailure (NetworkFailure 하위)', () async {
      final f = await _of(_status(s, body: '<html>503</html>'));
      expect(f, isA<ServiceUnavailableFailure>());
      expect(f, isA<NetworkFailure>());
      expect(f.message, contains('잠시'));
    });
  }

  test('JSON error 메시지가 있으면 그 문구를 쓴다', () async {
    final f = await _of(_status(503, body: {'error': '점검 중이에요'}));
    expect(f, isA<ServiceUnavailableFailure>());
    expect(f.message, '점검 중이에요');
  });

  for (final t in [
    DioExceptionType.connectionError,
    DioExceptionType.connectionTimeout,
    DioExceptionType.sendTimeout,
    DioExceptionType.receiveTimeout,
  ]) {
    test('$t -> ServiceUnavailableFailure', () async {
      final f = await _of(
        DioException(
          requestOptions: RequestOptions(path: '/x'),
          type: t,
        ),
      );
      expect(f, isA<ServiceUnavailableFailure>());
    });
  }

  test(
    'unknown + SocketException -> ServiceUnavailable, 그냥 unknown은 NetworkFailure',
    () async {
      final ro = RequestOptions(path: '/x');
      expect(
        await _of(
          DioException(
            requestOptions: ro,
            type: DioExceptionType.unknown,
            error: const SocketException('x'),
          ),
        ),
        isA<ServiceUnavailableFailure>(),
      );
      final f = await _of(
        DioException(requestOptions: ro, type: DioExceptionType.unknown),
      );
      expect(f, isA<NetworkFailure>());
      expect(f, isNot(isA<ServiceUnavailableFailure>()));
    },
  );

  test('500 등 그 밖의 5xx는 평범한 NetworkFailure', () async {
    for (final s in [500, 501, 507]) {
      final f = await _of(_status(s));
      expect(f, isA<NetworkFailure>(), reason: '$s');
      expect(f, isNot(isA<ServiceUnavailableFailure>()), reason: '$s');
    }
  });

  test('4xx 매핑은 그대로', () async {
    expect(await _of(_status(400)), isA<RejectedFailure>());
    expect(await _of(_status(401)), isA<AuthFailure>());
    expect(await _of(_status(429)), isA<RejectedFailure>());
  });
}
