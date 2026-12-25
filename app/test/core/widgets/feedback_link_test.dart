// 의견 보내기(P84) — 로그인한 회원에게 의견을 보낼 길이 앱 안에 없었다.
//
// 진짜로 확인하는 것은 «무엇이 열리는가»다. 행이 있다는 것만 보면 엉뚱한 주소를 열거나
// 아무 반응이 없어도 통과한다 — 그래서 url_launcher가 OS에 넘기는 주소를 가로채 본다.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rise_member/core/config/legal_links.dart';
import 'package:rise_member/core/router/app_router.dart';
import 'package:rise_member/core/theme/app_theme.dart';
import 'package:rise_member/core/widgets/feedback_link.dart';
import 'package:rise_member/features/my/presentation/widgets/help_card.dart';

void main() {
  const channel = MethodChannel('plugins.flutter.io/url_launcher');

  /// OS에 넘어간 주소를 순서대로 모은다. [opens]가 false를 주면 «그 주소를 열 앱이 없다».
  List<String> captureLaunches(WidgetTester tester, {bool Function(String url)? opens}) {
    final urls = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'launch') return null;
      final url = (call.arguments as Map)['url'] as String;
      urls.add(url);
      return opens?.call(url) ?? true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    return urls;
  }

  Future<void> pumpCard(WidgetTester tester) => tester.pumpWidget(
        MaterialApp(theme: buildAppTheme(), home: const Scaffold(body: HelpCard())),
      );

  group('메일 초안 주소', () {
    test('공백이 +가 아니라 %20 — 메일 앱은 +를 글자 그대로 보여 준다', () {
      final raw = feedbackMailUri(platform: TargetPlatform.android).toString();
      expect(raw, startsWith('mailto:${LegalLinks.supportEmail}?subject='));
      expect(raw, isNot(contains('+')));
      expect(raw, contains('%20'));
    });

    test('제목에 어느 OS인지 실린다', () {
      String subject(TargetPlatform p) =>
          Uri.decodeComponent(feedbackMailUri(platform: p).query.split('&').first);
      expect(subject(TargetPlatform.android), 'subject=라이즈 앱 의견 (Android)');
      expect(subject(TargetPlatform.iOS), 'subject=라이즈 앱 의견 (iOS)');
    });

    test('지원 페이지에 적힌 주소와 같다 — 갈라지면 한쪽으로 온 의견을 아무도 안 읽는다', () {
      final page = File('../admin/public/legal/support.html').readAsStringSync();
      expect(page, contains('mailto:${LegalLinks.supportEmail}'));
    });
  });

  group('의견 보내기', () {
    testWidgets('메일 앱이 있으면 메일만 연다', (tester) async {
      final urls = captureLaunches(tester);
      await pumpCard(tester);
      await tester.tap(find.text('의견 보내기'));
      await tester.pumpAndSettle();

      expect(urls, [feedbackMailUri().toString()]);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('메일 앱이 없으면 지원 페이지로 넘어간다', (tester) async {
      final urls = captureLaunches(tester, opens: (url) => !url.startsWith('mailto:'));
      await pumpCard(tester);
      await tester.tap(find.text('의견 보내기'));
      await tester.pumpAndSettle();

      expect(urls, [feedbackMailUri().toString(), LegalLinks.support]);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('둘 다 안 열리면 주소를 화면에 남긴다 — 조용히 실패하지 않는다', (tester) async {
      captureLaunches(tester, opens: (_) => false);
      await pumpCard(tester);
      await tester.tap(find.text('의견 보내기'));
      await tester.pump();

      expect(find.textContaining(LegalLinks.supportEmail), findsOneWidget);
    });
  });

  testWidgets('자주 묻는 질문은 지원 페이지를 연다', (tester) async {
    final urls = captureLaunches(tester);
    await pumpCard(tester);
    await tester.tap(find.text('자주 묻는 질문'));
    await tester.pumpAndSettle();
    expect(urls, [LegalLinks.support]);
  });

  testWidgets('로그인 첫 화면에서도 지원 페이지에 닿는다 — 인증번호가 안 오는 사람이 물을 곳', (tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final urls = captureLaunches(tester);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp.router(theme: buildAppTheme(), routerConfig: createRouter()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('도움말·문의'));
    await tester.pumpAndSettle();

    expect(urls, [LegalLinks.support]);
    expect(tester.takeException(), isNull);
  });
}
