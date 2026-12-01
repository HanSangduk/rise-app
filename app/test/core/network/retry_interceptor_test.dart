import 'dart:io' show SocketException;
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rise_member/core/network/retry_interceptor.dart';

import 'scripted_adapter.dart';

class _Harness {
  _Harness(List<Object> script, {int maxRetries = 4})
    : adapter = ScriptedAdapter(script) {
    dio = Dio(BaseOptions(baseUrl: 'http://t'))..httpClientAdapter = adapter;
    dio.interceptors.add(
      RetryInterceptor(
        dio: dio,
        maxRetries: maxRetries,
        random: _Fixed(0.5), // jitter = 1.0
        now: () => clock,
        sleep: (d) async {
          sleeps.add(d);
          clock = clock.add(d);
        },
        onOutage: () => outages++,
        onSuccess: () => successes++,
      ),
    );
  }

  final ScriptedAdapter adapter;
  late final Dio dio;
  DateTime clock = DateTime(2026, 12, 1);
  final sleeps = <Duration>[];
  int outages = 0;
  int successes = 0;
}

class _Fixed implements Random {
  _Fixed(this.v);
  final double v;
  @override
  double nextDouble() => v;
  @override
  int nextInt(int max) => 0;
  @override
  bool nextBool() => false;
}

void main() {
  test('503,503,200 — 3번째에 성공하고 onSuccess 한 번, onOutage 없음', () async {
    final h = _Harness([503, 503, 200]);
    final res = await h.dio.get<dynamic>('/v1/x');
    expect(res.statusCode, 200);
    expect(h.adapter.calls, hasLength(3));
    expect(h.successes, 1);
    expect(h.outages, 0);
    // 500ms, 1s (jitter 1.0)
    expect(h.sleeps, [
      const Duration(milliseconds: 500),
      const Duration(seconds: 1),
    ]);
  });

  test('GET은 재시도 4번(총 5번)에서 포기 — onOutage 한 번, 에러가 그대로 나간다', () async {
    final h = _Harness([503]);
    await expectLater(
      h.dio.get<dynamic>('/v1/x'),
      throwsA(
        isA<DioException>().having(
          (e) => e.response?.statusCode,
          'status',
          503,
        ),
      ),
    );
    expect(h.adapter.calls, hasLength(5));
    expect(h.outages, 1);
    expect(h.successes, 0);
    expect(h.sleeps, hasLength(4));
  });

  test('총 경과 20초 예산 — 다음 대기가 넘기면 멈춘다', () async {
    final h = _Harness([connErr()]);
    // 첫 요청 시각을 19.9초 전으로 당긴다.
    final opts = Options(
      extra: {
        RetryInterceptor.startKey: h.clock.millisecondsSinceEpoch - 19900,
      },
    );
    await expectLater(
      h.dio.get<dynamic>('/v1/x', options: opts),
      throwsA(isA<DioException>()),
    );
    expect(h.adapter.calls, hasLength(1));
    expect(h.outages, 1);
  });

  test('연결 오류·SocketException(unknown)도 재시도한다', () async {
    final h = _Harness([connErr(), 200]);
    expect((await h.dio.get<dynamic>('/v1/x')).statusCode, 200);
    expect(h.adapter.calls, hasLength(2));

    final h2 = _Harness([
      DioException(
        requestOptions: RequestOptions(path: '/x'),
        type: DioExceptionType.unknown,
        error: const SocketException('down'),
      ),
      200,
    ]);
    expect((await h2.dio.get<dynamic>('/v1/x')).statusCode, 200);
    expect(h2.adapter.calls, hasLength(2));
  });

  test('POST는 Idempotency-Key 없으면 재시도 없음 — onOutage는 보고', () async {
    final h = _Harness([503, 200]);
    await expectLater(
      h.dio.post<dynamic>('/v1/x', data: {'a': 1}),
      throwsA(isA<DioException>()),
    );
    expect(h.adapter.calls, hasLength(1));
    expect(h.outages, 1);
  });

  test('POST + 키는 같은 키로 재시도한다', () async {
    final h = _Harness([html503, 200]);
    final res = await h.dio.post<dynamic>(
      '/v1/x',
      data: {'a': 1},
      options: Options(headers: {'Idempotency-Key': 'abc123'}),
    );
    expect(res.statusCode, 200);
    expect(h.adapter.calls, hasLength(2));
    expect(h.adapter.calls.map((c) => c.headers['Idempotency-Key']), [
      'abc123',
      'abc123',
    ]);
  });

  test('PUT·DELETE는 재시도한다', () async {
    final h = _Harness([503, 200]);
    await h.dio.put<dynamic>('/v1/x', data: {'a': 1});
    expect(h.adapter.calls, hasLength(2));
    final h2 = _Harness([503, 200]);
    await h2.dio.delete<dynamic>('/v1/x');
    expect(h2.adapter.calls, hasLength(2));
  });

  for (final s in [400, 401, 403, 404, 500]) {
    test('$s는 재시도하지 않고 onOutage도 아니다', () async {
      final h = _Harness([s, 200]);
      await expectLater(
        h.dio.get<dynamic>('/v1/x'),
        throwsA(isA<DioException>()),
      );
      expect(h.adapter.calls, hasLength(1));
      expect(h.outages, 0);
    });
  }

  test('Retry-After를 따른다 — 최대 5초로 자른다', () async {
    final h = _Harness([
      const ScriptedResponse(503, headers: {'retry-after': '2'}),
      const ScriptedResponse(503, headers: {'retry-after': '30'}),
      200,
    ]);
    await h.dio.get<dynamic>('/v1/x');
    expect(h.sleeps, [const Duration(seconds: 2), const Duration(seconds: 5)]);
  });

  test('429는 Retry-After가 있을 때만 재시도', () async {
    final h = _Harness([
      const ScriptedResponse(429, headers: {'retry-after': '1'}),
      200,
    ]);
    await h.dio.get<dynamic>('/v1/x');
    expect(h.adapter.calls, hasLength(2));

    final h2 = _Harness([429, 200]);
    await expectLater(
      h2.dio.get<dynamic>('/v1/x'),
      throwsA(isA<DioException>()),
    );
    expect(h2.adapter.calls, hasLength(1));
  });

  test('409 idempotency_in_progress는 재시도, 다른 409는 아니다', () async {
    final h = _Harness([
      const ScriptedResponse(
        409,
        body: {'code': 'idempotency_in_progress'},
        headers: {'retry-after': '1'},
      ),
      200,
    ]);
    await h.dio.post<dynamic>(
      '/v1/x',
      options: Options(headers: {'Idempotency-Key': 'k'}),
    );
    expect(h.adapter.calls, hasLength(2));
    expect(h.sleeps, [const Duration(seconds: 1)]);

    final h2 = _Harness([
      const ScriptedResponse(409, body: {'code': 'join_pending'}),
      200,
    ]);
    await expectLater(
      h2.dio.get<dynamic>('/v1/x'),
      throwsA(isA<DioException>()),
    );
    expect(h2.adapter.calls, hasLength(1));
  });

  test('no_retry extra는 존중한다', () async {
    final h = _Harness([503, 200]);
    await expectLater(
      h.dio.get<dynamic>('/v1/x', options: Options(extra: {'no_retry': true})),
      throwsA(isA<DioException>()),
    );
    expect(h.adapter.calls, hasLength(1));
  });

  group('POST 5xx — 핸들러가 실행됐는지에 따라', () {
    const keyed = {'Idempotency-Key': 'k1'};

    test(
      'JSON 503(temporarily_unavailable)은 재시도하지 않는다 — 정확히 1번, 에러 노출, onOutage',
      () async {
        final h = _Harness([
          const ScriptedResponse(
            503,
            body: {'code': 'temporarily_unavailable'},
          ),
          200,
        ]);
        await expectLater(
          h.dio.post<dynamic>(
            '/v1/x',
            data: {'a': 1},
            options: Options(headers: keyed),
          ),
          throwsA(
            isA<DioException>().having((e) => e.response?.statusCode, 's', 503),
          ),
        );
        expect(h.adapter.calls, hasLength(1));
        expect(h.outages, 1);
      },
    );

    test('HTML 503은 같은 키로 재시도한다', () async {
      final h = _Harness([
        html503,
        200,
      ]);
      final res = await h.dio.post<dynamic>(
        '/v1/x',
        data: {'a': 1},
        options: Options(headers: keyed),
      );
      expect(res.statusCode, 200);
      expect(h.adapter.calls.map((c) => c.headers['Idempotency-Key']), [
        'k1',
        'k1',
      ]);
    });

    test('GET + JSON 503은 재시도한다', () async {
      final h = _Harness([
        const ScriptedResponse(503, body: {'code': 'temporarily_unavailable'}),
        200,
      ]);
      expect((await h.dio.get<dynamic>('/v1/x')).statusCode, 200);
      expect(h.adapter.calls, hasLength(2));
    });
  });
}
