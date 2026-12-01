// P80 대표 검토 보강 — ① 신원 상실 토큰 실패는 일시 장애가 아니다 ② 멱등 키 기억은 dio 재생성에도 남는다.
import 'dart:async';

import 'package:dio/dio.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rise_member/core/network/dev_session.dart';
import 'package:rise_member/core/network/dio_client.dart';
import 'package:rise_member/core/network/idempotency_keys.dart';
import 'package:rise_member/core/network/server_recovery.dart';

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

  test('계정 정지·삭제·토큰 폐기는 신원 상실 — 종전처럼 401 경로(세션 정리)로 보낸다', () {
    for (final code in [
      'user-disabled',
      'user-not-found',
      'user-token-expired',
      'invalid-user-token',
    ]) {
      expect(isIdentityLostTokenError(code), isTrue, reason: code);
    }
  });

  test('네트워크·한도·내부 오류는 일시 장애 — 요청을 보류하고 재시도한다', () {
    for (final code in [
      'network-request-failed',
      'too-many-requests',
      'internal-error',
      'unknown',
    ]) {
      expect(isIdentityLostTokenError(code), isFalse, reason: code);
    }
  });

  test(
    '배선: getIdToken이 신원 상실로 던지면 null(401 경로), 네트워크 실패는 그대로 던진다(재시도 경로)',
    () async {
      expect(
        await resolveSignedInToken(
          () async => throw FirebaseAuthException(code: 'user-disabled'),
        ),
        isNull,
      );
      await expectLater(
        resolveSignedInToken(
          () async =>
              throw FirebaseAuthException(code: 'network-request-failed'),
        ),
        throwsA(isA<FirebaseAuthException>()),
      );
      await expectLater(
        resolveSignedInToken(() async => throw StateError('offline')),
        throwsA(isA<StateError>()),
      );
      expect(await resolveSignedInToken(() async => 'tok'), 'tok');
    },
  );

  test('dio가 다시 만들어져도 멱등 키 기억은 같은 것을 쓴다(재클릭 중복 방지가 화면 전환에 안 사라진다)', () {
    final c = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        idTokenFetcherProvider.overrideWithValue(() async => null),
        devSessionProvider.overrideWithValue(const DevSession(enabled: false)),
        serverProbeProvider.overrideWithValue(() async => false),
        recoveryTimerFactoryProvider.overrideWithValue((d, cb) => _NoTimer()),
      ],
    );
    addTearDown(c.dispose);
    IdempotencyKeyRegistry registryOf(Dio d) =>
        d.interceptors.whereType<IdempotencyInterceptor>().single.registry;

    final first = c.read(dioProvider);
    final reg1 = registryOf(first);
    reg1.rememberTransient(
      'POST /v1/bookings {} {"slot_key":"x"}',
      'k-remembered',
    );

    c.invalidate(dioProvider); // autoDispose·의존성 변경으로 dio가 새로 만들어지는 상황
    final second = c.read(dioProvider);
    expect(
      identical(second, first),
      isFalse,
      reason: 'dio 자체는 새로 만들어져야 시험이 의미가 있다',
    );
    final reg2 = registryOf(second);
    expect(identical(reg2, reg1), isTrue);
    expect(
      reg2.keyFor('POST /v1/bookings {} {"slot_key":"x"}'),
      'k-remembered',
    );
  });
}
