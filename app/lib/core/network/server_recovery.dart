import 'dart:async';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:rise_member/core/network/api_config.dart';

part 'server_recovery.g.dart';

/// 서버 장애/복구 상태. [epoch]는 복구될 때마다 1씩 오른다 — 화면은 이 값이 오르면
/// 실패한 요청을 스스로 다시 불러온다(`RiseErrorView`).
class ServerRecoveryState {
  const ServerRecoveryState({this.outage = false, this.epoch = 0});

  final bool outage;
  final int epoch;

  @override
  bool operator ==(Object other) =>
      other is ServerRecoveryState &&
      other.outage == outage &&
      other.epoch == epoch;

  @override
  int get hashCode => Object.hash(outage, epoch);
}

/// `/health`가 200이면 true. 인터셉터 없는 별도 Dio로 — 재시도·세션 처리와 얽히지 않는다.
typedef ServerProbe = Future<bool> Function();

/// 테스트에서 타이머를 갈아끼우는 자리.
typedef RecoveryTimerFactory =
    Timer Function(Duration delay, void Function() callback);

final serverProbeProvider = Provider<ServerProbe>((ref) => defaultServerProbe);

final recoveryTimerFactoryProvider = Provider<RecoveryTimerFactory>(
  (ref) => Timer.new,
);

/// 테스트에서 시계·난수를 갈아끼우는 자리.
final recoveryClockProvider = Provider<DateTime Function()>(
  (ref) => DateTime.now,
);

final recoveryRandomProvider = Provider<Random>((ref) => Random());

/// 복구 직후 이 시간 안에 또 장애면 "flap"(서버는 200인데 특정 호출이 계속 실패) — 백오프를 키운다.
const flapWindow = Duration(seconds: 60);
const flapMaxDelay = Duration(minutes: 5);

Future<bool> defaultServerProbe() async {
  final dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 5),
      sendTimeout: const Duration(seconds: 5),
      receiveTimeout: const Duration(seconds: 5),
      validateStatus: (_) => true,
    ),
  );
  try {
    final res = await dio.get<dynamic>('${ApiConfig.baseUrl}/health');
    return res.statusCode == 200;
  } catch (_) {
    return false;
  } finally {
    dio.close(force: true);
  }
}

/// 프로브 간격(지터 전): 평소 3·6·12·24초 뒤 30초. flap 중([flaps] > 0)이면 첫 간격이
/// 3초×2^flaps이고 거기서 계속 두 배, 상한 5분.
Duration probeDelay(int failures, {int flaps = 0}) {
  if (flaps == 0) {
    return failures < 4
        ? Duration(seconds: 3 * (1 << failures))
        : const Duration(seconds: 30);
  }
  final exp = (flaps + failures).clamp(0, 20);
  final d = Duration(seconds: 3 * (1 << exp));
  return d > flapMaxDelay ? flapMaxDelay : d;
}

/// 서버 장애를 감지하면 `/health`를 두드려 복구를 알아낸다.
///
/// [reportOutage]는 요청 인터셉터가 재시도를 포기했을 때, [reportSuccess]는 성공 응답이나
/// 프로브 성공 때 불린다. 복구 시 [epoch]를 올려 화면이 스스로 재조회하게 한다.
/// 앱이 백그라운드면 프로브를 멈추고, 앞으로 돌아오면 즉시 한 번 확인한다.
@Riverpod(keepAlive: true)
class ServerRecovery extends _$ServerRecovery {
  Timer? _timer;
  AppLifecycleListener? _lifecycle;
  int _failures = 0;
  int _flaps = 0;
  DateTime? _lastRecovery;
  bool _probing = false;
  bool _paused = false;
  bool _disposed = false;

  @override
  ServerRecoveryState build() {
    ref.onDispose(() {
      _disposed = true;
      _stop();
    });
    return const ServerRecoveryState();
  }

  void reportOutage() {
    if (_disposed || state.outage) return;
    state = ServerRecoveryState(outage: true, epoch: state.epoch);
    final last = _lastRecovery;
    _flaps =
        (last != null &&
            ref.read(recoveryClockProvider)().difference(last) < flapWindow)
        ? _flaps + 1
        : 0;
    _failures = 0;
    _paused = false;
    _lifecycle ??= AppLifecycleListener(
      onResume: _onResume,
      onPause: _onBackground,
      onHide: _onBackground,
    );
    _schedule();
  }

  void reportSuccess() {
    if (_disposed || !state.outage) return;
    _stop();
    _lastRecovery = ref.read(recoveryClockProvider)();
    state = ServerRecoveryState(outage: false, epoch: state.epoch + 1);
  }

  void _schedule() {
    _timer?.cancel();
    if (_disposed || !state.outage || _paused) return;
    // ±20% 지터 — 모든 클라이언트가 같은 순간에 재조회하지 않게.
    final jitter = 0.8 + ref.read(recoveryRandomProvider).nextDouble() * 0.4;
    final base = probeDelay(_failures, flaps: _flaps);
    final delay = Duration(
      microseconds: (base.inMicroseconds * jitter).round(),
    );
    _timer = ref.read(recoveryTimerFactoryProvider)(delay, _tick);
  }

  Future<void> _tick() async {
    if (_disposed || !state.outage || _probing) return;
    _probing = true;
    bool ok;
    try {
      ok = await ref.read(serverProbeProvider)();
    } catch (_) {
      ok = false;
    }
    _probing = false;
    if (_disposed || !state.outage) return;
    if (ok) {
      reportSuccess();
    } else {
      _failures++;
      _schedule();
    }
  }

  void _onResume() {
    if (_disposed || !state.outage) return;
    _paused = false;
    _timer?.cancel();
    unawaited(_tick());
  }

  void _onBackground() {
    _paused = true;
    _timer?.cancel();
    _timer = null;
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
    _lifecycle?.dispose();
    _lifecycle = null;
    _failures = 0;
    _paused = false;
  }
}
