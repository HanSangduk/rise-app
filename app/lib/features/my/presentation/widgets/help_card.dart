import 'package:flutter/material.dart';
import 'package:rise_member/core/config/legal_links.dart';
import 'package:rise_member/core/icons/rise_icon.dart';
import 'package:rise_member/core/icons/rise_icons.dart';
import 'package:rise_member/core/theme/app_colors.dart';
import 'package:rise_member/core/widgets/feedback_link.dart';
import 'package:rise_member/core/widgets/legal_document_link.dart';
import 'package:rise_member/core/widgets/rise_card.dart';

/// 도움말 · 의견 카드(P84).
///
/// 로그인한 회원에게는 의견을 보낼 길이 앱 안에 없었다 — 지원 페이지로 가는 링크가 대기실에만,
/// 그것도 센터 연락처가 비었을 때만 있었다. 회원 데이터를 한 글자도 안 쓰므로 약관 카드처럼
/// 요약 로드 상태와 **무관하게** 보인다: 화면이 안 떠서 문의하려는 사람이 바로 이 카드를 찾는다.
class HelpCard extends StatelessWidget {
  const HelpCard({super.key});

  @override
  Widget build(BuildContext context) {
    return RiseCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const RiseCardHeader(title: '도움말 · 의견'),
          _HelpRow('의견 보내기', onTap: () => openFeedback(context)),
          _HelpRow(
            '자주 묻는 질문',
            onTap: () => openLegalDocument(context, LegalLinks.support),
            last: true,
          ),
        ],
      ),
    );
  }
}

class _HelpRow extends StatelessWidget {
  const _HelpRow(this.label, {required this.onTap, this.last = false});

  final String label;
  final VoidCallback onTap;
  final bool last;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: RiseRow(
        showDivider: !last,
        minHeight: 44,
        trailing: const RiseIcon(RiseIcons.chevronRight, size: 14, color: AppColors.muted),
        child: Text(label),
      ),
    );
  }
}
