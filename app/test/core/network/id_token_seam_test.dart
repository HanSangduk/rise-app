import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rise_member/core/network/dio_client.dart';
import 'package:rise_member/core/network/dev_session.dart';
import 'package:rise_member/core/network/server_recovery.dart';
import 'package:rise_member/core/session/session_provider.dart';

import 'scripted_adapter.dart';

ProviderContainer _container(IdTokenFetcher fetcher) => ProviderContainer(
  retry: (_, _) => null,
  overrides: [
    idTokenFetcherProvider.overrideWithValue(fetcher),
    devSessionProvider.overrideWithValue(const DevSession(enabled: false)),
    serverProbeProvider.overrideWithValue(() async => false),
    recoveryTimerFactoryProvider.overrideWithValue((d, cb) => _NoTimer()),
  ],
);

class _NoTimer implements Timer {
  @override
  void cancel() {}
  @override
  bool get isActive => false;
  @override
  int get tick => 0;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('로그인돼 있고 토큰이 던지면 — connectionError로 거절, Bearer 없이 나가지 않는다', () async {
    var fetches = 0;
    final c = _container(() async {
      fetches++;
      throw StateError('network down');
    });
    addTearDown(c.dispose);
    final adapter = ScriptedAdapter([200]);
    final dio = c.read(dioProvider)..httpClientAdapter = adapter;

    await expectLater(
      dio.get<dynamic>('/v1/me', options: Options(extra: {'no_retry': true})),
      throwsA(
        isA<DioException>().having(
          (e) => e.type,
          'type',
          DioExceptionType.connectionError,
        ),
      ),
    );
    expect(adapter.calls, isEmpty);
    expect(fetches, 1);
    expect(c.read(serverRecoveryProvider).outage, isTrue);
  });

  test('토큰 실패는 재시도되고, 회복하면 Bearer를 달고 나간다 — 세션은 안 지워진다', () async {
    var n = 0;
    final c = _container(() async {
      if (++n < 3) throw StateError('network down');
      return 'tok';
    });
    addTearDown(c.dispose);
    final adapter = ScriptedAdapter([200]);
    final dio = c.read(dioProvider)..httpClientAdapter = adapter;
    c.read(sessionProvider); // 세션 구독 유지

    // 재시도 대기(0.5s+1s)를 실제로 기다린다.
    final res = await dio.get<dynamic>('/v1/me');
    expect(res.statusCode, 200);
    expect(adapter.calls, hasLength(1));
    expect(adapter.calls.single.headers['Authorization'], 'Bearer tok');
  });

  test('로그인 안 됨(null) — 종전처럼 헤더 없이 나간다', () async {
    final c = _container(() async => null);
    addTearDown(c.dispose);
    final adapter = ScriptedAdapter([200]);
    final dio = c.read(dioProvider)..httpClientAdapter = adapter;
    await dio.get<dynamic>('/v1/me');
    expect(adapter.calls.single.headers.containsKey('Authorization'), isFalse);
  });

  test('401은 재시도하지 않는다', () async {
    final c = _container(() async => 'tok');
    addTearDown(c.dispose);
    final adapter = ScriptedAdapter([401, 200]);
    final dio = c.read(dioProvider)..httpClientAdapter = adapter;
    await expectLater(dio.get<dynamic>('/v1/me'), throwsA(isA<DioException>()));
    expect(adapter.calls, hasLength(1));
  });

  test('POST는 자동 Idempotency-Key가 붙고 503 재시도에서 같은 키', () async {
    final c = _container(() async => null);
    addTearDown(c.dispose);
    final adapter = ScriptedAdapter([html503, 200]);
    final dio = c.read(dioProvider)..httpClientAdapter = adapter;
    await dio.post<dynamic>('/v1/bookings', data: {'slot': 1});
    expect(adapter.calls, hasLength(2));
    final k0 = adapter.calls[0].headers['Idempotency-Key'];
    expect(k0, matches(RegExp(r'^[0-9a-f]{32}$')));
    expect(adapter.calls[1].headers['Idempotency-Key'], k0);
  });
}
