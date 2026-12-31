import 'package:flutter/material.dart';
import 'package:yuri300/app/navigation/main_navigation_settings.dart';
import 'package:yuri300/l10n/app_localizations.dart';

extension MainShellDestinationPresentation on MainShellDestination {
  String localizedLabel(AppLocalizations l10n) {
    return switch (this) {
      MainShellDestination.forum => l10n.appNavigationForum,
      MainShellDestination.favorites => l10n.appNavigationFavorites,
      MainShellDestination.comic => l10n.appNavigationComic,
      MainShellDestination.novel => l10n.appNavigationNovel,
      MainShellDestination.updates => l10n.appNavigationUpdates,
      MainShellDestination.journal => l10n.appNavigationJournal,
      MainShellDestination.history => l10n.appNavigationHistory,
      // 随便看看 moved to the journal tab (日志); the blogs destination keeps
      // only the author's own feed, so it is labelled 我的日志 to avoid
      // colliding with the journal tab's 日志 label.
      MainShellDestination.blogs => l10n.profileBlogMine,
      MainShellDestination.messages => l10n.appNavigationMessages,
      MainShellDestination.more => l10n.appNavigationMore,
    };
  }

  IconData get icon {
    return switch (this) {
      MainShellDestination.forum => Icons.forum_outlined,
      MainShellDestination.favorites => Icons.explore_outlined,
      MainShellDestination.comic => Icons.collections_bookmark_outlined,
      MainShellDestination.novel => Icons.local_library_outlined,
      MainShellDestination.updates => Icons.update_outlined,
      MainShellDestination.journal => Icons.menu_book_outlined,
      MainShellDestination.history => Icons.history_outlined,
      MainShellDestination.blogs => Icons.article_outlined,
      MainShellDestination.messages => Icons.mail_outline,
      MainShellDestination.more => Icons.more_horiz_outlined,
    };
  }

  IconData get selectedIcon {
    return switch (this) {
      MainShellDestination.forum => Icons.forum,
      MainShellDestination.favorites => Icons.explore,
      MainShellDestination.comic => Icons.collections_bookmark,
      MainShellDestination.novel => Icons.local_library,
      MainShellDestination.updates => Icons.update,
      MainShellDestination.journal => Icons.menu_book,
      MainShellDestination.history => Icons.history,
      MainShellDestination.blogs => Icons.article,
      MainShellDestination.messages => Icons.mail,
      MainShellDestination.more => Icons.more_horiz,
    };
  }
}
