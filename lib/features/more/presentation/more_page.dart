import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yamibo_forum_client/yamibo_forum_client_contracts.dart';
import 'package:yuri300/app/navigation/main_navigation_settings.dart';
import 'package:yuri300/app/navigation/main_navigation_settings_controller.dart';
import 'package:yuri300/app/theme/app_theme_semantics.dart';
import 'package:yuri300/core/config/app_config.dart';
import 'package:yuri300/features/auth/application/auth_session_controller.dart';
import 'package:yuri300/features/auth/presentation/login_webview_page.dart';
import 'package:yuri300/features/forum/presentation/forum_home_controller.dart';
import 'package:yuri300/features/forum/presentation/webview/forum_webview_driver.dart';
import 'package:yuri300/features/forum/presentation/webview/forum_webview_route_factory.dart';
import 'package:yuri300/features/messages/application/message_attention_providers.dart';
import 'package:yuri300/features/messages/presentation/widgets/message_attention_icon.dart';
import 'package:yuri300/features/more/presentation/data_storage_sheet.dart';
import 'package:yuri300/features/more/presentation/more_debug_tools.dart';
import 'package:yuri300/features/more/presentation/more_profile_identity_section.dart';
import 'package:yuri300/features/more/presentation/navigation_management_page.dart';
import 'package:yuri300/features/profile/presentation/current_account_summary_controller.dart';
import 'package:yuri300/features/profile/presentation/current_account_avatar_controller.dart';
import 'package:yuri300/features/profile/presentation/user_profile_controller.dart';
import 'package:yuri300/features/auth/application/verified_session_owner.dart';
import 'package:yuri300/features/profile/presentation/profile_action_navigation.dart';
import 'package:yuri300/features/profile/presentation/widgets/profile_content.dart';
import 'package:yuri300/l10n/app_localizations.dart';
import 'package:yuri300/shared/services/localized_error_summary.dart';
import 'package:yuri300/shared/widgets/glass_surface.dart';

class MorePage extends ConsumerStatefulWidget {
  const MorePage({super.key});

  @override
  ConsumerState<MorePage> createState() => _MorePageState();
}

class _MorePageState extends ConsumerState<MorePage> {
  final MoreDebugTools _debugTools = const MoreDebugTools();
  bool _openingMyContent = false;
  bool _openingMyCredits = false;
  bool _openingLogin = false;
  bool _confirmingLogout = false;

  bool get _accountActionPending =>
      _openingLogin ||
      _confirmingLogout ||
      _openingMyContent ||
      _openingMyCredits;

  @override
  Widget build(BuildContext context) {
    ref.watch(
      currentAccountAvatarControllerProvider.select((state) => state.uid),
    );
    // Retain the summary while More is mounted, including when its header is
    // scrolled offscreen and the ListView disposes that child.
    ref.watch(
      currentAccountSummaryControllerProvider.select((state) => state.owner),
    );
    final auth = ref.watch(authSessionControllerProvider);
    final authSession =
        auth.asData?.value ?? const AuthSessionViewState.signedOut();
    final owner = ref.watch(verifiedSessionOwnerProvider);
    final canOpenAccountActions =
        !_accountActionPending &&
        !auth.isLoading &&
        !auth.hasError &&
        !authSession.verificationInconclusive &&
        !authSession.isLoggingOut &&
        (!authSession.isLoggedIn || owner != null);
    final navigationState = ref
        .watch(mainNavigationSettingsControllerProvider)
        .value;
    final l10n = AppLocalizations.of(context);
    final messagesVisible =
        (navigationState?.settings ?? MainNavigationSettings.defaults())
            .isVisible(MainShellDestination.messages);
    final hasMessageAttention = ref.watch(
      messageAttentionStateProvider.select(
        (state) =>
            state.project(messagesVisible: messagesVisible).myMessagesDot,
      ),
    );

    return Scaffold(
      extendBodyBehindAppBar: false,
      appBar: AppBar(
        title: Text(l10n.moreTitle),
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        scrolledUnderElevation: 0,
      ),
      body: GlassPageBackground(
        child: RefreshIndicator(
          onRefresh: _handlePullToRefresh,
          child: ListView(
            key: const Key('more-page-list'),
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.only(
              bottom: 32 + MediaQuery.paddingOf(context).bottom,
            ),
            children: [
              const SizedBox(height: 4),
              MoreProfileIdentitySection(
                onOpenSignIn: _openMyCreditsPage,
                onLogin: () => _openLoginPage(context),
              ),
              const SizedBox(height: 4),
              _MoreSectionTitle(title: l10n.moreAccountAndSettings),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: GlassSurface(
                  borderRadius: 24,
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Column(
                    children: [
                      ListTile(
                        key: const Key('more-account-action-messages'),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14,
                        ),
                        shape: const RoundedRectangleBorder(
                          borderRadius: BorderRadius.all(Radius.circular(18)),
                        ),
                        leading: _MoreLeadingIcon(
                          child: MessageAttentionIcon(
                            icon: Icons.mail_outline,
                            showAttention: hasMessageAttention,
                          ),
                        ),
                        title: Text(l10n.profileMessages),
                        trailing: const Icon(
                          Icons.chevron_right_rounded,
                          size: 20,
                        ),
                        onTap: canOpenAccountActions
                            ? () => _openAccountAction(
                                ForumUserProfileActionKind.messages,
                              )
                            : null,
                      ),
                      ..._buildAccountActionTiles(
                        context,
                        const [
                          ForumUserProfileActionKind.forumFavorites,
                          ForumUserProfileActionKind.friends,
                          ForumUserProfileActionKind.creditHistory,
                        ],
                        canOpen: canOpenAccountActions,
                      ),
                      const _MoreTileDivider(),
                      ListTile(
                        key: const Key('more-navigation-management-entry'),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14,
                        ),
                        shape: const RoundedRectangleBorder(
                          borderRadius: BorderRadius.all(Radius.circular(18)),
                        ),
                        leading: const _MoreLeadingIcon(
                          child: Icon(Icons.view_week_outlined, size: 20),
                        ),
                        title: Text(l10n.moreNavigationManagement),
                        trailing: const Icon(
                          Icons.chevron_right_rounded,
                          size: 20,
                        ),
                        onTap: navigationState == null
                            ? null
                            : () {
                                Navigator.of(context).push(
                                  MaterialPageRoute<void>(
                                    builder: (_) =>
                                        const NavigationManagementPage(),
                                  ),
                                );
                              },
                      ),
                      ListTile(
                        key: const Key('more-data-storage-entry'),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14,
                        ),
                        shape: const RoundedRectangleBorder(
                          borderRadius: BorderRadius.all(Radius.circular(18)),
                        ),
                        leading: const _MoreLeadingIcon(
                          child: Icon(Icons.storage_outlined, size: 20),
                        ),
                        title: Text(l10n.moreDataAndStorage),
                        trailing: const Icon(
                          Icons.chevron_right_rounded,
                          size: 20,
                        ),
                        onTap: () => _showDataStorageSheet(context),
                      ),
                      const _MoreTileDivider(),
                      // 退出登录：红色 + 离开图标，置于卡片最底部。
                      ListTile(
                        key: const Key('more-logout-bottom-entry'),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14,
                        ),
                        shape: const RoundedRectangleBorder(
                          borderRadius: BorderRadius.all(Radius.circular(18)),
                        ),
                        leading: const _MoreLeadingIcon(
                          tone: Colors.red,
                          child: Icon(
                            Icons.logout_rounded,
                            size: 20,
                            color: Colors.red,
                          ),
                        ),
                        title: Text(
                          l10n.moreLogout,
                          style: const TextStyle(color: Colors.red),
                        ),
                        onTap: canOpenAccountActions
                            ? () => _confirmAndLogout(context, ref)
                            : null,
                      ),
                    ],
                  ),
                ),
              ),
              ..._debugTools.buildTiles(context, l10n),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _buildAccountActionTiles(
    BuildContext context,
    List<ForumUserProfileActionKind> actions, {
    required bool canOpen,
  }) {
    return [
      for (final action in actions)
        ListTile(
          key: Key('more-account-action-${action.name}'),
          contentPadding: const EdgeInsets.symmetric(horizontal: 14),
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(18)),
          ),
          leading: _MoreLeadingIcon(
            child: Icon(profileActionIcon(action), size: 20),
          ),
          title: Text(profileActionLabel(context, action, isMyProfile: true)),
          trailing: Icon(
            profileActionUsesWeb(action)
                ? Icons.open_in_new_rounded
                : Icons.chevron_right_rounded,
            size: 20,
          ),
          onTap: canOpen ? () => _openAccountAction(action) : null,
        ),
    ];
  }

  /// Opens one「账号与设置」entry. Web-backed destinations (论坛收藏 / 积分明细)
  /// need the verified profile's action links; native ones only need the owner.
  Future<void> _openAccountAction(
    ForumUserProfileActionKind action,
  ) async {
    if (!mounted ||
        _accountActionPending ||
        ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    var session = ref.read(authSessionControllerProvider).asData?.value;
    if (session == null || session.isLoggingOut) return;
    if (!session.isLoggedIn) {
      // The login flow holds its own pending state until this visit resumes.
      final loggedIn = await _openLoginPage(context);
      if (!mounted || !loggedIn) return;
      session = ref.read(authSessionControllerProvider).asData?.value;
    }
    if (session == null ||
        !session.isLoggedIn ||
        session.isLoggingOut ||
        _accountActionPending ||
        ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    final owner = ref.read(verifiedSessionOwnerProvider);
    if (owner == null) return;
    final usesProfileAction =
        action == ForumUserProfileActionKind.forumFavorites ||
        action == ForumUserProfileActionKind.creditHistory;
    final state = ref.read(myUserProfileProvider).asData?.value;
    final profile = state?.belongsToSession(owner) == true ? state!.data : null;
    if (usesProfileAction && profile == null) return;

    setState(() => _openingMyContent = true);
    var shouldRefreshAccount = false;
    try {
      if (usesProfileAction) {
        await openProfileAction(
          context: context,
          ref: ref,
          action: action,
          profile: profile!,
          isMyProfile: true,
          isCurrentOwner: () =>
              mounted && ref.read(verifiedSessionOwnerProvider) == owner,
        );
      } else {
        await openProfileNativeAction(
          context: context,
          ref: ref,
          action: action,
          userId: owner.uid,
          isMyProfile: true,
          isCurrentOwner: () =>
              mounted && ref.read(verifiedSessionOwnerProvider) == owner,
        );
      }
      shouldRefreshAccount = true;
    } finally {
      if (mounted) setState(() => _openingMyContent = false);
    }
    if (shouldRefreshAccount) {
      // Refresh summary and the full profile in the background so returning to
      // More never locks account entries behind a slow network request.
      unawaited(_refreshAccountAfterVisit(owner));
    }
  }

  Future<void> _openMyCreditsPage() async {
    if (!mounted ||
        _accountActionPending ||
        ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    final owner = ref.read(verifiedSessionOwnerProvider);
    if (owner == null) return;
    setState(() => _openingMyCredits = true);
    var shouldRefreshAccount = false;
    try {
      await Navigator.of(context).push<Object?>(
        ref.read(forumWebViewRouteFactoryProvider)(
          ForumWebViewLaunchConfig(
            initialUri: Uri.parse(AppConfig.siteBaseUrl).replace(
              path: '/plugin.php',
              queryParameters: {'id': 'zqlj_sign', 'mobile': '2'},
            ),
            popOnRootBack: true,
            purpose: ForumWebViewHostPurpose.form,
            navigationPolicy: ForumWebViewNavigationPolicy.keepWebView,
            expectedAccountId: owner.uid,
          ),
        ),
      );
      shouldRefreshAccount = true;
    } finally {
      if (mounted) setState(() => _openingMyCredits = false);
    }
    if (shouldRefreshAccount) {
      unawaited(_refreshAccountAfterVisit(owner));
    }
  }

  // 内容含迁移状态卡与总览，可能超过默认半屏高度，允许抽屉撑满。
  Future<void> _showDataStorageSheet(BuildContext context) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const DataStorageSheet(),
    );
  }

  Future<bool> _openLoginPage(BuildContext context) async {
    if (_openingLogin ||
        _confirmingLogout ||
        _openingMyContent ||
        _openingMyCredits) {
      return false;
    }
    setState(() => _openingLogin = true);
    try {
      final result = await Navigator.of(context).push<bool>(
        MaterialPageRoute<bool>(
          settings: const RouteSettings(name: LoginWebViewPage.routeName),
          builder: (_) => const LoginWebViewPage(),
        ),
      );
      return result == true;
    } finally {
      if (mounted) setState(() => _openingLogin = false);
    }
  }

  Future<void> _handlePullToRefresh() async {
    final auth = ref.read(authSessionControllerProvider);
    final session = auth.asData?.value;
    final owner = ref.read(verifiedSessionOwnerProvider);
    if (owner == null &&
        !auth.isLoading &&
        (auth.hasError || session?.verificationInconclusive == true)) {
      await ref.read(authSessionControllerProvider.notifier).refresh();
      if (!mounted) return;
    }
    await ref.read(currentAccountSummaryControllerProvider.notifier).refresh();
    if (!mounted) return;
    if (ref.read(verifiedSessionOwnerProvider) != null) {
      try {
        await ref.read(myUserProfileProvider.notifier).refresh();
      } on Object {
        // Best-effort; the section keeps its previous frame on failure.
      }
    }
  }

  Future<void> _refreshAccountAfterVisit(VerifiedSessionOwner? owner) async {
    // A different session already starts its own initial read. Do not refresh
    // that new account on behalf of the route opened by the previous owner.
    if (!mounted ||
        owner == null ||
        ref.read(verifiedSessionOwnerProvider) != owner) {
      return;
    }
    try {
      await ref
          .read(currentAccountSummaryControllerProvider.notifier)
          .refresh();
    } on Object {
      // Post-visit summary refresh is best-effort and must not surface an
      // unhandled async error or block More navigation.
    }
    if (!mounted || ref.read(verifiedSessionOwnerProvider) != owner) return;
    try {
      await ref.read(myUserProfileProvider.notifier).refresh();
    } on Object {
      // Best-effort profile refresh after a visit.
    }
  }

  Future<void> _confirmAndLogout(BuildContext context, WidgetRef ref) async {
    final initialSession = ref
        .read(authSessionControllerProvider)
        .asData
        ?.value;
    if (_confirmingLogout ||
        _openingLogin ||
        _openingMyContent ||
        _openingMyCredits ||
        initialSession == null ||
        !initialSession.isLoggedIn ||
        initialSession.isLoggingOut) {
      return;
    }
    final initialOwner = ref.read(verifiedSessionOwnerProvider);
    setState(() => _confirmingLogout = true);
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(AppLocalizations.of(context).moreLogoutConfirmTitle),
          content: Text(AppLocalizations.of(context).moreLogoutConfirmBody),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(AppLocalizations.of(context).commonCancel),
            ),
            FilledButton(
              key: const Key('more-logout-confirm-button'),
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(AppLocalizations.of(context).moreLogout),
            ),
          ],
        ),
      );
      if (!context.mounted ||
          confirmed != true ||
          ref.read(authSessionControllerProvider).asData?.value.uid !=
              initialSession.uid ||
          ref.read(verifiedSessionOwnerProvider) != initialOwner) {
        return;
      }

      final success = await ref
          .read(authSessionControllerProvider.notifier)
          .logout();
      if (!context.mounted) {
        return;
      }

      if (success) {
        ref.invalidate(forumHomeControllerProvider);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(AppLocalizations.of(context).moreLogoutSuccess),
          ),
        );
        return;
      }

      final l10n = AppLocalizations.of(context);
      final failure = ref
          .read(authSessionControllerProvider)
          .asData
          ?.value
          .logoutFailure;
      final message = l10n.moreLogoutFailed(
        LocalizedErrorSummary.resolve(l10n, failure),
      );
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    } finally {
      if (mounted) setState(() => _confirmingLogout = false);
    }
  }
}

class _MoreSectionTitle extends StatelessWidget {
  const _MoreSectionTitle({required this.title});
  final String title;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 18, 16, 10),
      child: Row(
        children: [
          Container(
            width: 3,
            height: 14,
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.85),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            title,
            style: Theme.of(context).textTheme.titleSmall?.copyWith(
              color: Theme.of(context).yuri300NativeContent.itemTitle,
              fontWeight: FontWeight.w700,
              letterSpacing: 0.4,
            ),
          ),
        ],
      ),
    );
  }
}

class _MoreTileDivider extends StatelessWidget {
  const _MoreTileDivider();

  @override
  Widget build(BuildContext context) {
    return Divider(
      height: 1,
      thickness: 0.6,
      indent: 56,
      endIndent: 14,
      color: Theme.of(context).colorScheme.outlineVariant.withValues(
        alpha: 0.35,
      ),
    );
  }
}

class _MoreLeadingIcon extends StatelessWidget {
  const _MoreLeadingIcon({required this.child, this.tone});

  final Widget child;
  final Color? tone;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = tone ?? scheme.primary;
    return Container(
      width: 34,
      height: 34,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(11),
        border: Border.all(color: color.withValues(alpha: 0.18), width: 0.8),
      ),
      child: IconTheme.merge(
        data: IconThemeData(color: tone ?? scheme.onSurfaceVariant),
        child: child,
      ),
    );
  }
}