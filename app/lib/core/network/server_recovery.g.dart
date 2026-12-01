// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'server_recovery.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// 서버 장애를 감지하면 `/health`를 두드려 복구를 알아낸다.
///
/// [reportOutage]는 요청 인터셉터가 재시도를 포기했을 때, [reportSuccess]는 성공 응답이나
/// 프로브 성공 때 불린다. 복구 시 [epoch]를 올려 화면이 스스로 재조회하게 한다.
/// 앱이 백그라운드면 프로브를 멈추고, 앞으로 돌아오면 즉시 한 번 확인한다.

@ProviderFor(ServerRecovery)
const serverRecoveryProvider = ServerRecoveryProvider._();

/// 서버 장애를 감지하면 `/health`를 두드려 복구를 알아낸다.
///
/// [reportOutage]는 요청 인터셉터가 재시도를 포기했을 때, [reportSuccess]는 성공 응답이나
/// 프로브 성공 때 불린다. 복구 시 [epoch]를 올려 화면이 스스로 재조회하게 한다.
/// 앱이 백그라운드면 프로브를 멈추고, 앞으로 돌아오면 즉시 한 번 확인한다.
final class ServerRecoveryProvider
    extends $NotifierProvider<ServerRecovery, ServerRecoveryState> {
  /// 서버 장애를 감지하면 `/health`를 두드려 복구를 알아낸다.
  ///
  /// [reportOutage]는 요청 인터셉터가 재시도를 포기했을 때, [reportSuccess]는 성공 응답이나
  /// 프로브 성공 때 불린다. 복구 시 [epoch]를 올려 화면이 스스로 재조회하게 한다.
  /// 앱이 백그라운드면 프로브를 멈추고, 앞으로 돌아오면 즉시 한 번 확인한다.
  const ServerRecoveryProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'serverRecoveryProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$serverRecoveryHash();

  @$internal
  @override
  ServerRecovery create() => ServerRecovery();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(ServerRecoveryState value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<ServerRecoveryState>(value),
    );
  }
}

String _$serverRecoveryHash() => r'4c354a586c57b3fd3844f4908ac680c9b78c0791';

/// 서버 장애를 감지하면 `/health`를 두드려 복구를 알아낸다.
///
/// [reportOutage]는 요청 인터셉터가 재시도를 포기했을 때, [reportSuccess]는 성공 응답이나
/// 프로브 성공 때 불린다. 복구 시 [epoch]를 올려 화면이 스스로 재조회하게 한다.
/// 앱이 백그라운드면 프로브를 멈추고, 앞으로 돌아오면 즉시 한 번 확인한다.

abstract class _$ServerRecovery extends $Notifier<ServerRecoveryState> {
  ServerRecoveryState build();
  @$mustCallSuper
  @override
  void runBuild() {
    final created = build();
    final ref = this.ref as $Ref<ServerRecoveryState, ServerRecoveryState>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<ServerRecoveryState, ServerRecoveryState>,
              ServerRecoveryState,
              Object?,
              Object?
            >;
    element.handleValue(ref, created);
  }
}
