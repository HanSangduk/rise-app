import 'dart:async';
import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rise_member/core/network/server_recovery.dart';

class _FakeTimer implements Timer {
  _FakeTimer(this.delay, this.cb);
  final Duration delay;
  final void Function() cb;
  bool cancelled = false;
  bool fired = false;
  @override
  void cancel() => cancelled = true;
  @override
  bool get isActive => !cancelled && !fired;
  @override
  int get tick => 0;
  void fire() {
    fired = true;
    cb();
  }
}

class _FixedRandom implements Random {
  _FixedRandom(this.v);
  double v;
  @override
  double nextDouble() => v;
  @override
  int nextInt(int max) => 0;
  @override
  bool nextBool() => false;
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  late List<_FakeTimer> timers;
  late List<bool> probeResults; // 순서대로 소비, 비면 false
  late int probes;
  late ProviderContainer c;
  late DateTime clock;
  late _FixedRandom rnd;

  setUp(() {
    timers = [];
    probeResults = [];
    probes = 0;
    clock = DateTime(2026, 12, 2);
    rnd = _FixedRandom(0.5); // 지터 1.0
    c = ProviderContainer(
      overrides: [
        recoveryClockProvider.overrideWithValue(() => clock),
        recoveryRandomProvider.overrideWithValue(rnd),
        serverProbeProvider.overrideWithValue(() async {
          probes++;
          return probeResults.isEmpty ? false : probeResults.removeAt(0);
        }),
        recoveryTimerFactoryProvider.overrideWithValue((d, cb) {
          final t = _FakeTimer(d, cb);
          timers.add(t);
          return t;
        }),
      ],
    );
    addTearDown(c.dispose);
  });

  ServerRecoveryState st() => c.read(serverRecoveryProvider);
  ServerRecovery n() => c.read(serverRecoveryProvider.notifier);
  Future<void> settle() => Future<void>.delayed(Duration.zero);

  test('장애 → 프로브 실패 → 프로브 성공 — epoch+1, outage 해제', () async {
    n().reportOutage();
    expect(st().outage, isTrue);
    expect(st().epoch, 0);
    expect(timers.single.delay, const Duration(seconds: 3));

    timers.last.fire(); // 실패
    await settle();
    expect(st().outage, isTrue);
    expect(timers.last.delay, const Duration(seconds: 6));

    probeResults = [true];
    timers.last.fire();
    await settle();
    expect(st().outage, isFalse);
    expect(st().epoch, 1);
    expect(probes, 2);
    expect(timers.every((t) => !t.isActive), isTrue);
  });

  test('프로브 간격 3,6,12,24 이후 30초 고정', () async {
    n().reportOutage();
    final delays = <Duration>[timers.last.delay];
    for (var i = 0; i < 6; i++) {
      timers.last.fire();
      await settle();
      delays.add(timers.last.delay);
    }
    expect(delays.map((d) => d.inSeconds), [3, 6, 12, 24, 30, 30, 30]);
  });

  test('장애가 아닐 때 reportSuccess는 아무 일도 없다 (epoch 유지)', () {
    n().reportSuccess();
    expect(st().epoch, 0);
    expect(st().outage, isFalse);
  });

  test('reportOutage는 중복 호출해도 타이머를 늘리지 않고, reportSuccess가 복구시킨다', () {
    n().reportOutage();
    n().reportOutage();
    expect(timers, hasLength(1));
    n().reportSuccess();
    expect(st().epoch, 1);
    expect(st().outage, isFalse);
    expect(timers.single.cancelled, isTrue);
  });

  test('복귀(resume) 시 장애 중이면 즉시 프로브, 성공하면 복구', () async {
    n().reportOutage();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    expect(timers.single.cancelled, isTrue, reason: '백그라운드에서는 타이머 중단');
    expect(probes, 0);

    probeResults = [true];
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle();
    expect(probes, 1);
    expect(st().outage, isFalse);
    expect(st().epoch, 1);
  });

  test('resume 프로브가 실패하면 다시 타이머로 이어진다', () async {
    n().reportOutage();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    final before = timers.length;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle();
    expect(probes, 1);
    expect(st().outage, isTrue);
    expect(timers.length, before + 1);
    expect(timers.last.isActive, isTrue);
  });

  test('dispose는 타이머를 정리한다', () {
    n().reportOutage();
    c.dispose();
    expect(timers.single.cancelled, isTrue);
  });

  group('flap 백오프·지터', () {
    // 장애 → 복구를 한 번 돌리고 그 장애의 첫 프로브 간격(초)을 돌려준다.
    int firstDelayAfterQuickFlap() {
      n().reportOutage();
      final d = timers.last.delay.inSeconds;
      n().reportSuccess();
      return d;
    }

    test('60초 안에 반복되는 장애는 첫 간격이 3 → 6 → 12초로 커진다', () {
      clock = clock.add(const Duration(seconds: 1));
      expect(firstDelayAfterQuickFlap(), 3);
      clock = clock.add(const Duration(seconds: 10));
      expect(firstDelayAfterQuickFlap(), 6);
      clock = clock.add(const Duration(seconds: 10));
      expect(firstDelayAfterQuickFlap(), 12);
    });

    test('복구 뒤 60초 넘게 잠잠하면 flap 카운터가 리셋된다', () {
      firstDelayAfterQuickFlap();
      clock = clock.add(const Duration(seconds: 5));
      expect(firstDelayAfterQuickFlap(), 6);
      clock = clock.add(const Duration(seconds: 61));
      expect(firstDelayAfterQuickFlap(), 3);
    });

    test('flap 중 간격은 계속 두 배, 상한 5분', () async {
      for (var i = 0; i < 3; i++) {
        firstDelayAfterQuickFlap();
        clock = clock.add(const Duration(seconds: 1));
      }
      n().reportOutage(); // flaps == 3 → 24초에서 시작
      final delays = <int>[timers.last.delay.inSeconds];
      for (var i = 0; i < 6; i++) {
        timers.last.fire();
        await settle();
        delays.add(timers.last.delay.inSeconds);
      }
      expect(delays, [24, 48, 96, 192, 300, 300, 300]);
    });

    test('지터는 ±20% 안이다', () {
      rnd.v = 0.0;
      n().reportOutage();
      expect(timers.last.delay, const Duration(milliseconds: 2400));
      n().reportSuccess();
      rnd.v = 0.999999;
      clock = clock.add(const Duration(minutes: 5));
      n().reportOutage();
      expect(timers.last.delay.inMilliseconds, inInclusiveRange(3590, 3600));
    });
  });
}
