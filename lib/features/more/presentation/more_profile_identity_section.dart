import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yamibo_forum_client/yamibo_forum_client_contracts.dart';
import 'package:yuri300/app/theme/app_theme_semantics.dart';
import 'package:yuri300/core/network/yamibo_forum_transport_providers.dart';
import 'package:yuri300/features/auth/application/auth_session_controller.dart';
import 'package:yuri300/features/auth/application/verified_session_owner.dart';
import 'package:yuri300/features/content_rendering_shared/content_rendering.dart';
import 'package:yuri300/features/profile/presentation/daily_auto_sign_in_toggle.dart';
import 'package:yuri300/features/profile/presentation/user_profile_controller.dart';
import 'package:yuri300/features/profile/presentation/widgets/profile_identity_card.dart';
import 'package:yuri300/l10n/app_localizations.dart';
import 'package:yuri300/shared/widgets/glass_surface.dart';

/// 一级 MorePage 台面上的「个人资料」区块。
///
/// 复用 [ProfileIdentityCard] 与 [myUserProfileProvider]，不再跳转到二级页。
/// 身份卡、自动签到入口、签名、积分总览与详细资料都在此渲染。
class MoreProfileIdentitySection extends ConsumerWidget {
  const MoreProfileIdentitySection({
    super.key,
    required this.onOpenSignIn,
    required this.onLogin,
  });

  /// 打开 zqlj_sign 签到 webview（原 MoreAccountHeader 的 onOpenCredits）。
  final VoidCallback onOpenSignIn;

  /// 未登录时引导登录。
  final VoidCallback onLogin;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final owner = ref.watch(verifiedSessionOwnerProvider);
    final auth = ref.watch(authSessionControllerProvider);
    final asyncProfile = ref.watch(myUserProfileProvider);
    final state = asyncProfile.asData?.value;
    final belongs = state?.belongsToSession(owner) == true;
    final profile = belongs ? state!.data : null;
    final capabilities = belongs ? state!.capabilities : null;

    final waitingForOwner =
        owner == null &&
        (auth.isLoading || ref.watch(sessionRevisionProvider).isLoading);

    final Widget content;
    if (owner == null && !waitingForOwner) {
      content = _StatusCard(
        icon: Icons.person_outline_rounded,
        message: l10n.profileLoginRequired,
        actionLabel: l10n.moreLogin,
        onAction: onLogin,
        actionKey: const Key('more-login-entry'),
      );
    } else if (profile == null) {
      final unauthorized =
          state?.failure?.kind == DataReadFailureKind.unauthorized;
      if (waitingForOwner ||
          asyncProfile.isLoading ||
          (state == null && !asyncProfile.hasError)) {
        content = ProfileIdentitySkeleton(userId: owner?.uid);
      } else if (unauthorized) {
        content = _StatusCard(
          icon: Icons.person_outline_rounded,
          message: l10n.profileLoginRequired,
          actionLabel: l10n.moreLogin,
          onAction: onLogin,
          actionKey: const Key('more-login-entry'),
        );
      } else {
        content = _StatusCard(
          icon: Icons.person_search_outlined,
          message: l10n.moreAccountLoadFailed,
          actionLabel: l10n.commonRetry,
          onAction: () => ref.invalidate(myUserProfileProvider),
        );
      }
    } else {
      content = _ProfileBody(
        profile: profile,
        capabilities: capabilities,
        imageReferer: ref.watch(forumImageRefererProvider),
        onOpenSignIn: onOpenSignIn,
        onCopyUid: () => _copyUid(context, profile.identity.userId),
      );
    }

    return Padding(
      key: const Key('more-profile-section'),
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _MoreSectionHeading(title: l10n.moreProfileSection),
          content,
        ],
      ),
    );
  }

  Future<void> _copyUid(BuildContext context, String uid) async {
    await Clipboard.setData(ClipboardData(text: uid));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(AppLocalizations.of(context).profileUidCopied),
      ),
    );
  }
}

class _ProfileBody extends StatelessWidget {
  const _ProfileBody({
    required this.profile,
    required this.capabilities,
    required this.imageReferer,
    required this.onOpenSignIn,
    required this.onCopyUid,
  });

  final ForumUserProfileData profile;
  final ForumUserProfileReadCapabilities? capabilities;
  final String imageReferer;
  final VoidCallback onOpenSignIn;
  final VoidCallback onCopyUid;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final colors = Theme.of(context).yuri300NativeContent;
    bool supports(ForumUserProfileCapability capability) =>
        capabilities?.supports(capability) == true;
    final metrics = supports(ForumUserProfileCapability.orderedMetrics)
        ? profile.metrics
        : <ForumUserProfileMetric>[];
    final additionalMetrics = metrics.skip(3).toList(growable: false);
    final hasSignature =
        supports(ForumUserProfileCapability.signatureMarkup) &&
        profile.signatureHtml?.trim().isNotEmpty == true;
    final details = supports(ForumUserProfileCapability.orderedDetails)
        ? profile.details
              .where((entry) => entry.value.trim().isNotEmpty)
              .toList()
        : <ForumUserProfileDetail>[];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ProfileIdentityCard(
          profile: profile,
          metrics: metrics.take(3).toList(growable: false),
          avatarUrl: supports(ForumUserProfileCapability.avatarReference)
              ? profile.avatarUrl
              : null,
          imageReferer: imageReferer,
          onCopyUid: onCopyUid,
          // 自动签到开关：收进身份卡底部（头像 UID 底下），不再单独开一栏。
          footer: const DailyAutoSignInToggle(),
        ),
        const SizedBox(height: 12),
        // 自动签到入口：原头部积分统计点击打开的 zqlj_sign 签到页。
        GlassSurface(
          key: const Key('more-sign-in-entry'),
          padding: EdgeInsets.zero,
          borderRadius: 20,
          child: ListTile(
            leading: const Icon(Icons.event_available_outlined),
            title: Text(l10n.moreSignInEntry),
            trailing: const Icon(Icons.chevron_right_rounded, size: 20),
            onTap: onOpenSignIn,
          ),
        ),
        if (hasSignature) ...[
          const SizedBox(height: 12),
          _MoreSubHeading(title: l10n.profileSignature),
          GlassSurface(
            key: const Key('more-profile-signature'),
            padding: const EdgeInsets.all(16),
            child: ForumHtmlContentView(
              html: profile.signatureHtml!,
              sourceId: 'more-profile-signature-${profile.identity.userId}',
              imageCacheOwnerId: profile.identity.userId,
              imageReferer: imageReferer,
              surfaceColor: colors.card,
              foregroundColor: colors.body,
            ),
          ),
        ],
        if (additionalMetrics.isNotEmpty) ...[
          const SizedBox(height: 12),
          _MoreSubHeading(title: l10n.profileCreditOverview),
          _MoreMetrics(metrics: additionalMetrics),
        ],
        if (details.isNotEmpty) ...[
          const SizedBox(height: 12),
          _MoreDetails(details: details),
        ],
      ],
    );
  }
}

class _StatusCard extends StatelessWidget {
  const _StatusCard({
    required this.icon,
    required this.message,
    required this.actionLabel,
    required this.onAction,
    this.actionKey,
  });

  final IconData icon;
  final String message;
  final String actionLabel;
  final VoidCallback onAction;

  /// Optional key for the action button (e.g. the login entry) so shell tests
  /// can locate it stably across the MorePage restructure. The retry variant
  /// leaves this null so the login key is never duplicated.
  final Key? actionKey;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).yuri300NativeContent;
    return GlassSurface(
      padding: const EdgeInsets.all(20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 36, color: colors.accent),
          const SizedBox(height: 12),
          Text(
            message,
            textAlign: TextAlign.center,
            style: TextStyle(color: colors.body),
          ),
          const SizedBox(height: 16),
          FilledButton(
            key: actionKey,
            onPressed: onAction,
            child: Text(actionLabel),
          ),
        ],
      ),
    );
  }
}

class _MoreSectionHeading extends StatelessWidget {
  const _MoreSectionHeading({required this.title});
  final String title;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(2, 20, 2, 12),
    child: Text(
      title,
      style: Theme.of(context).textTheme.titleSmall?.copyWith(
        color: Theme.of(context).yuri300NativeContent.itemTitle,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}

class _MoreSubHeading extends StatelessWidget {
  const _MoreSubHeading({required this.title});
  final String title;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(2, 0, 2, 12),
    child: Text(
      title,
      style: Theme.of(context).textTheme.titleSmall?.copyWith(
        color: Theme.of(context).yuri300NativeContent.itemTitle,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}

class _MoreMetrics extends StatelessWidget {
  const _MoreMetrics({required this.metrics});
  final List<ForumUserProfileMetric> metrics;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).yuri300NativeContent;
    return GlassSurface(
      key: const Key('more-profile-additional-metrics'),
      padding: const EdgeInsets.all(18),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
          final columns = constraints.maxWidth >= 280 && scale < 1.4
              ? 3
              : constraints.maxWidth >= 200 && scale < 1.8
              ? 2
              : 1;
          final width = (constraints.maxWidth - (columns - 1) * 16) / columns;
          return Wrap(
            spacing: 16,
            runSpacing: 20,
            children: [
              for (final metric in metrics)
                SizedBox(
                  width: width,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        metric.value,
                        style: Theme.of(context).textTheme.titleLarge
                            ?.copyWith(
                              color: colors.itemTitle,
                              fontWeight: FontWeight.w700,
                            ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        metric.label,
                        style: Theme.of(context).textTheme.labelMedium
                            ?.copyWith(color: colors.supportingText),
                      ),
                    ],
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _MoreDetails extends StatelessWidget {
  const _MoreDetails({required this.details});
  final List<ForumUserProfileDetail> details;
  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).yuri300NativeContent;
    return GlassSurface(
      key: const Key('more-profile-details'),
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var index = 0; index < details.length; index++) ...[
            if (index > 0)
              Divider(height: 24, color: colors.accent.withValues(alpha: 0.08)),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 2,
                  child: Text(
                    details[index].label,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: colors.supportingText,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 3,
                  child: SelectableText(
                    details[index].value,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: colors.body,
                      height: 1.5,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
