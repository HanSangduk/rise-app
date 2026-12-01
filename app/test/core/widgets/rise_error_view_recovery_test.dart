import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rise_member/core/network/server_recovery.dart';
import 'package:rise_member/core/widgets/rise_error_view.dart';

const _hint = '연결되면 자동으로 다시 불러와요';

void main() {
  late ProviderContainer c;
  setUp(() {
    c = ProviderContainer(
      overrides: [
        serverProbeProvider.overrideWithValue(() async => false),
        recoveryTimerFactoryProvider.overrideWithValue(
          (d, cb) => Timer(const Duration(days: 1), cb),
        ),
      ],
    );
    addTearDown(c.dispose);
  });

  Future<int Function()> pump(WidgetTester t) async {
    var retries = 0;
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          home: Scaffold(
            body: RiseErrorView(message: 'x', onRetry: () => retries++),
          ),
        ),
      ),
    );
    return () => retries;
  }

  testWidgets('epoch가 오르면 onRetry를 정확히 한 번 부른다', (t) async {
    final retries = await pump(t);
    expect(retries(), 0);
    c.read(serverRecoveryProvider.notifier).reportOutage();
    await t.pump();
    expect(retries(), 0);
    c.read(serverRecoveryProvider.notifier).reportSuccess();
    await t.pump();
    expect(retries(), 1);
    await t.pump();
    expect(retries(), 1);
  });

  testWidgets('안내 문구는 장애 중에만 보인다', (t) async {
    await pump(t);
    expect(find.text(_hint), findsNothing);
    c.read(serverRecoveryProvider.notifier).reportOutage();
    await t.pump();
    expect(find.text(_hint), findsOneWidget);
    c.read(serverRecoveryProvider.notifier).reportSuccess();
    await t.pump();
    expect(find.text(_hint), findsNothing);
  });

  testWidgets('수동 다시 시도 버튼은 그대로', (t) async {
    final retries = await pump(t);
    await t.tap(find.text('다시 시도'));
    expect(retries(), 1);
  });
}
