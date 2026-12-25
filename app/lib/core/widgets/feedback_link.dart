import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:rise_member/core/config/legal_links.dart';
import 'package:rise_member/core/widgets/rise_snack_bar.dart';
import 'package:url_launcher/url_launcher.dart';

/// 의견 메일의 초안 주소(P84) — 받는 사람·제목·물어볼 것을 채워 둔다.
///
/// `Uri(queryParameters:)`를 쓰지 않는다: 그쪽은 공백을 `+`로 적는데 메일 앱은 그걸 글자
/// 그대로 보여 줘 제목이 "라이즈+앱+의견"이 된다. `mailto`는 `%20`이어야 한다(RFC 6068).
///
/// 회원 이름·번호는 **넣지 않는다** — 본인이 적지 않은 개인정보를 메일에 실어 보내지 않는다.
Uri feedbackMailUri({TargetPlatform? platform}) {
  final os = (platform ?? defaultTargetPlatform) == TargetPlatform.iOS ? 'iOS' : 'Android';
  final subject = Uri.encodeComponent('라이즈 앱 의견 ($os)');
  final body = Uri.encodeComponent(
    '어떤 화면에서 무엇을 하셨나요?\r\n\r\n\r\n'
    '불편했던 점이나 바라는 점을 적어주세요.\r\n\r\n\r\n',
  );
  return Uri.parse('mailto:${LegalLinks.supportEmail}?subject=$subject&body=$body');
}

/// 의견 보내기 — 메일 앱을 먼저 열고, 메일 앱이 없으면 지원 페이지를 연다.
///
/// 둘 다 안 열려도 **조용히 실패하지 않는다**(`openLegalDocument`와 같은 규약). 의견을 보내려고
/// 누른 사람에게 아무 반응이 없으면 그 의견은 영영 오지 않는다 — 주소를 화면에 남긴다.
Future<void> openFeedback(BuildContext context) async {
  // 메신저는 await 전에 잡는다 — 돌아왔을 때 context가 죽어 있을 수 있다.
  final messenger = ScaffoldMessenger.of(context);
  for (final uri in [feedbackMailUri(), Uri.parse(LegalLinks.support)]) {
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      // 다음 후보로.
    }
  }
  messenger.showSnackBar(
    riseSnackBar(
      '메일 앱을 열지 못했어요 — 주소: ${LegalLinks.supportEmail}',
      kind: RiseSnackKind.danger,
    ),
  );
}
