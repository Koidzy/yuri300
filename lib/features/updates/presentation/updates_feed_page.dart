import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yuri300/app/navigation/thread_entry_opener.dart';
import 'package:yuri300/features/library_shared/domain/models/library_cover_asset.dart';
import 'package:yuri300/features/library_shared/presentation/images/library_cover_image.dart';
import 'package:yuri300/features/search/presentation/forum_search_page.dart';
import 'package:yuri300/features/thread/presentation/thread_detail_page.dart';
import 'package:yuri300/features/updates/domain/updates_feed_models.dart';
import 'package:yuri300/features/updates/domain/updates_feed_grouping.dart';
import 'package:yuri300/features/updates/data/providers/updates_providers.dart';
import 'package:yuri300/features/updates/presentation/updates_feed_controller.dart';
import 'package:yuri300/l10n/app_localizations.dart';
import 'package:yuri300/shared/widgets/glass_surface.dart';
import 'package:yamibo_forum_client/yamibo_forum_client_contracts.dart';

/// Real-time update feed ported from the 300X catalog: newly posted or newly
/// replied threads from the comic and novel boards, ordered and filtered
/// client-side on top of the server ordering.
class UpdatesFeedPage extends ConsumerStatefulWidget {
  const UpdatesFeedPage({super.key});

  @override
  ConsumerState<UpdatesFeedPage> createState() => _UpdatesFeedPageState();
}

class _UpdatesFeedPageState extends ConsumerState<UpdatesFeedPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(
      length: UpdatesFeedBoard.values.length,
      vsync: this,
    );
    _tabController.addListener(() {
      if (!_tabController.indexIsChanging) setState(() {});
    });
    // 不再在更新页自动把整份更新列表（可达几十本收藏）塞进后台串行
  // 预同步队列：它会让用户主动点开的小说排在长队后面，表现为“一直
  // 加载/无法同步”，并在后台持续抓论坛页放大内存与闪退风险。
  // 章节改为打开详情/阅读时按需同步，更新页只保留显式刷新按钮。
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  UpdatesFeedBoard get _activeBoard =>
      UpdatesFeedBoard.values[_tabController.index];

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    return GlassPageBackground(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          surfaceTintColor: Colors.transparent,
          scrolledUnderElevation: 0,
          titleSpacing: 18,
          title: Text(
            l10n.updatesPageTitle,
            style: Theme.of(context).textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w800,
              letterSpacing: 0.5,
            ),
          ),
          actions: [
            _GlassIconButton(
              icon: Icons.search,
              tooltip: l10n.updatesSiteSearchAction,
              onPressed: _openSiteSearch,
            ),
            const SizedBox(width: 6),
            _GlassIconButton(
              icon: Icons.refresh_rounded,
              tooltip: l10n.updatesRefreshAction,
              onPressed: () => ref
                  .read(updatesFeedControllerProvider(_activeBoard).notifier)
                  .refresh(forceNetwork: true),
            ),
            const SizedBox(width: 14),
          ],
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(52),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
              child: GlassSurface(
                borderRadius: 999,
                blurSigma: 12,
                padding: const EdgeInsets.all(4),
                child: TabBar(
                  controller: _tabController,
                  dividerColor: Colors.transparent,
                  indicatorSize: TabBarIndicatorSize.tab,
                  indicator: BoxDecoration(
                    color: scheme.primary,
                    borderRadius: BorderRadius.circular(999),
                    boxShadow: [
                      BoxShadow(
                        color: scheme.primary.withValues(alpha: 0.30),
                        blurRadius: 10,
                        offset: const Offset(0, 3),
                      ),
                    ],
                  ),
                  labelColor: scheme.onPrimary,
                  unselectedLabelColor: scheme.onSurfaceVariant,
                  labelStyle: Theme.of(context).textTheme.labelLarge
                      ?.copyWith(fontWeight: FontWeight.w800),
                  unselectedLabelStyle: Theme.of(context).textTheme.labelLarge
                      ?.copyWith(fontWeight: FontWeight.w600),
                  overlayColor: const WidgetStatePropertyAll(
                    Colors.transparent,
                  ),
                  splashFactory: NoSplash.splashFactory,
                  tabs: [
                    Tab(height: 38, text: l10n.updatesBoardComic),
                    Tab(height: 38, text: l10n.updatesBoardLightNovel),
                  ],
                ),
              ),
            ),
          ),
        ),
        body: TabBarView(
          controller: _tabController,
          children: const [
            UpdatesBoardFeedView(board: UpdatesFeedBoard.comic),
            UpdatesBoardFeedView(board: UpdatesFeedBoard.novel),
          ],
        ),
      ),
    );
  }

  void _openSiteSearch() {
    final board = _activeBoard;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => switch (board) {
          UpdatesFeedBoard.comic => const ForumSearchPage(
            scope: ForumSearchScope.currentForum,
            forumId: '30',
          ),
          // The novel feed is the single 轻小说 board, so a forum-scoped
          // search stays inside exactly the threads shown in the feed.
          UpdatesFeedBoard.novel => const ForumSearchPage(
            scope: ForumSearchScope.currentForum,
            forumId: '55',
          ),
        },
      ),
    );
  }
}

class UpdatesBoardFeedView extends ConsumerStatefulWidget {
  const UpdatesBoardFeedView({super.key, required this.board});

  final UpdatesFeedBoard board;

  @override
  ConsumerState<UpdatesBoardFeedView> createState() =>
      _UpdatesBoardFeedViewState();
}

class _UpdatesBoardFeedViewState extends ConsumerState<UpdatesBoardFeedView> {
  static const double _autoLoadMoreThreshold = 240;

  final TextEditingController _searchController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  String _query = '';
  // 300X-style grid is the default view for the update feed; the toggle falls
  // back to the information-dense list. Kept per board tab, in memory only.
  bool _isGridView = true;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scrollController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) {
      return;
    }
    final position = _scrollController.position;
    if (position.pixels >= position.maxScrollExtent - _autoLoadMoreThreshold) {
      ref.read(updatesFeedControllerProvider(widget.board).notifier).loadMore();
    }
  }

  String _cleanFilterLabel(String raw) =>
      raw.replaceFirst(RegExp(r'^#'), '').trim();

  ForumDisplayFilterItem? _typeFilterFor(
    List<ForumDisplayFilterItem> filters,
    String label,
  ) {
    for (final filter in filters) {
      if (filter.typeid.trim().isNotEmpty &&
          _cleanFilterLabel(filter.label) == label) {
        return filter;
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final provider = updatesFeedControllerProvider(widget.board);
    final async = ref.watch(provider);
    final snapshot = async.value;
    final theme = Theme.of(context);

    if (snapshot == null) {
      if (async.hasError) {
        return _MessageView(
          message: l10n.updatesLoadFailed,
          actionLabel: l10n.updatesRetryAction,
          onAction: () => ref.invalidate(provider),
        );
      }
      return const Center(child: CircularProgressIndicator());
    }

    final merged = snapshot.mergedEntries;
    final visible = _query.isEmpty
        ? merged
        : merged
              .where((entry) {
                final needle = _query.toLowerCase();
                return entry.subject.toLowerCase().contains(needle) ||
                    entry.thread.author.toLowerCase().contains(needle);
              })
              .toList(growable: false);
    // Merge chapter threads of the same work the way 300X grouped its
    // updated section; runs locally on the loaded rows, no extra fetching.
    final items = UpdatesFeedGrouper.group(
      board: widget.board,
      entries: visible,
    );
    final searchField = TextField(
      controller: _searchController,
      style: theme.textTheme.bodyMedium,
      textAlignVertical: TextAlignVertical.center,
      decoration: InputDecoration(
        isDense: true,
        filled: false,
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        contentPadding: const EdgeInsets.symmetric(vertical: 10),
        hintText: l10n.updatesLocalSearchHint,
        prefixIcon: const Icon(Icons.search_rounded, size: 19),
        prefixIconConstraints: const BoxConstraints(minWidth: 36),
        suffixIcon: _query.isEmpty
            ? null
            : IconButton(
                icon: const Icon(Icons.close_rounded, size: 18),
                onPressed: () => setState(() {
                  _searchController.clear();
                  _query = '';
                }),
              ),
      ),
      onChanged: (value) => setState(() => _query = value.trim()),
    );

    Widget filterPill(
      String label, {
      required bool selected,
      required VoidCallback onTap,
    }) {
      // 统一固定高度 + 文本垂直居中/等高行盒，避免不同字数气泡看起来
      // 一边高一边低、上下留白不对称。
      return Padding(
        padding: const EdgeInsets.only(right: 8),
        child: SizedBox(
          height: 34,
          child: GlassPill(
            selected: selected,
            onTap: onTap,
            padding: const EdgeInsets.symmetric(horizontal: 15),
            child: Center(
              widthFactor: 1,
              child: Text(
                label,
                strutStyle: StrutStyle(
                  fontSize: theme.textTheme.labelMedium?.fontSize ?? 12,
                  height: 1.0,
                  forceStrutHeight: true,
                ),
                style: TextStyle(
                  fontSize: theme.textTheme.labelMedium?.fontSize ?? 12,
                  height: 1.0,
                ),
              ),
            ),
          ),
        ),
      );
    }

    final scheme = theme.colorScheme;
    return Column(
      children: [
        if (snapshot.todayPostsTotal > 0)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: scheme.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: scheme.primary.withValues(alpha: 0.20),
                    width: 0.8,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.today_outlined,
                      size: 13,
                      color: scheme.primary,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      l10n.updatesTodayStats(snapshot.todayPostsTotal),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.primary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        const SizedBox(height: 6),
        // 一行搜索 + 视图切换：搜索框做成胶囊玻璃条，右侧切换按钮与之同高。
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 2),
          child: Row(
            children: [
              Expanded(
                child: GlassSurface(
                  borderRadius: 999,
                  blurSigma: 12,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: searchField,
                ),
              ),
              const SizedBox(width: 8),
              GlassSurface(
                borderRadius: 999,
                blurSigma: 12,
                padding: const EdgeInsets.all(3),
                child: IconButton(
                  visualDensity: VisualDensity.compact,
                  iconSize: 20,
                  icon: Icon(
                    _isGridView ? Icons.view_list_rounded : Icons.grid_view,
                  ),
                  tooltip: _isGridView
                      ? l10n.updatesListViewAction
                      : l10n.updatesGridViewAction,
                  onPressed: () => setState(() => _isGridView = !_isGridView),
                ),
              ),
            ],
          ),
        ),
        // 漫画板块不提供筛选条；轻小说只保留约定的一组入口：
        // 全部 / 最新 / 热门 / 精华 / 轻小说 / 文艺 / 文学小说 / 其他小说 / 外文原文。
        if (widget.board == UpdatesFeedBoard.novel) ...[
          const SizedBox(height: 8),
          SizedBox(
            height: 34,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: <Widget>[
                filterPill(
                  l10n.updatesFilterAll,
                  selected:
                      snapshot.primaryFilterUrl == null &&
                      snapshot.typeId == null &&
                      snapshot.sort == UpdatesFeedSort.newThreads,
                  onTap: () => ref
                      .read(provider.notifier)
                      .updateSelection(
                        sort: UpdatesFeedSort.newThreads,
                        typeId: '',
                        primaryUrl: '',
                      ),
                ),
                filterPill(
                  '最新',
                  selected:
                      snapshot.primaryFilterUrl == null &&
                      snapshot.typeId == null &&
                      snapshot.sort == UpdatesFeedSort.lastReply,
                  onTap: () => ref
                      .read(provider.notifier)
                      .updateSelection(
                        sort: UpdatesFeedSort.lastReply,
                        typeId: '',
                        primaryUrl: '',
                      ),
                ),
                filterPill(
                  '热门',
                  selected:
                      snapshot.primaryFilterUrl == null &&
                      snapshot.typeId == null &&
                      snapshot.sort == UpdatesFeedSort.hot,
                  onTap: () => ref
                      .read(provider.notifier)
                      .updateSelection(
                        sort: UpdatesFeedSort.hot,
                        typeId: '',
                        primaryUrl: '',
                      ),
                ),
                filterPill(
                  '精华',
                  selected:
                      snapshot.primaryFilterUrl == null &&
                      snapshot.typeId == null &&
                      snapshot.sort == UpdatesFeedSort.digest,
                  onTap: () => ref
                      .read(provider.notifier)
                      .updateSelection(
                        sort: UpdatesFeedSort.digest,
                        typeId: '',
                        primaryUrl: '',
                      ),
                ),
                for (final label in const <String>[
                  '轻小说',
                  '文艺',
                  '文学小说',
                  '其他小说',
                  '外文原文',
                ])
                  if (_typeFilterFor(snapshot.typeFilters, label)
                      case final filter?)
                    filterPill(
                      label,
                      selected:
                          snapshot.primaryFilterUrl == null &&
                          snapshot.typeId == filter.typeid,
                      onTap: () => ref
                          .read(provider.notifier)
                          .updateSelection(
                            typeId: filter.typeid,
                            primaryUrl: '',
                          ),
                    ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 4),
        if (snapshot.errorMessage != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: Container(
              padding: const EdgeInsets.fromLTRB(12, 6, 6, 6),
              decoration: BoxDecoration(
                color: scheme.errorContainer.withValues(alpha: 0.85),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.error_outline_rounded,
                    size: 16,
                    color: scheme.onErrorContainer,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      snapshot.errorMessage!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onErrorContainer,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: () => ref
                        .read(provider.notifier)
                        .refresh(forceNetwork: true),
                    child: Text(l10n.updatesRetryAction),
                  ),
                ],
              ),
            ),
          ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: () =>
                ref.read(provider.notifier).refresh(forceNetwork: true),
            child: visible.isEmpty
                ? ListView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    children: [
                      const SizedBox(height: 72),
                      Icon(
                        merged.isEmpty
                            ? Icons.inbox_outlined
                            : Icons.search_off_rounded,
                        size: 44,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.55),
                      ),
                      const SizedBox(height: 12),
                      Center(
                        child: Text(
                          merged.isEmpty
                              ? l10n.updatesEmpty
                              : l10n.updatesNoLocalMatches,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  )
                : _isGridView
                ? _UpdatesGridView(
                    controller: _scrollController,
                    items: items,
                    board: widget.board,
                    hasMore: snapshot.hasMore,
                    onOpenEntry: (entry) => _openEntry(context, entry),
                  )
                : ListView.builder(
                    controller: _scrollController,
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
                    itemCount: items.length + (snapshot.hasMore ? 1 : 0),
                    itemBuilder: (context, index) {
                      if (index >= items.length) {
                        return const Padding(
                          padding: EdgeInsets.all(16),
                          child: Center(
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        );
                      }
                      final Widget child = switch (items[index]) {
                        UpdatesSingleFeedItem(:final entry) => _ThreadTile(
                          entry: entry,
                          board: widget.board,
                          onTap: () => _openEntry(context, entry),
                        ),
                        UpdatesWorkFeedItem(:final title, :final chapters) =>
                          _WorkGroupTile(
                            title: title,
                            chapters: chapters,
                            board: widget.board,
                            onTapEntry: (entry) => _openEntry(context, entry),
                          ),
                      };
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 10),
                        child: GlassSurface(borderRadius: 20, child: child),
                      );
                    },
                  ),
          ),
        ),
      ],
    );
  }

  Future<void> _openEntry(BuildContext context, UpdatesFeedEntry entry) async {
    // Tap lands on the work detail page (comic/novel) where the user can
    // favorite it or open the source thread; the opener provisions the work
    // without shelfing it. Anything that is not a library work — or a failed
    // resolution — falls back to the plain thread view. The detail fetch is
    // one network round trip, so a barrier spinner keeps repeated taps from
    // queueing multiple opens.
    final l10n = AppLocalizations.of(context);
    final navigator = Navigator.of(context);
    // Capture the barrier route from its builder context so removal targets
    // exactly this route. A bare canPop()+pop() is unsafe: the back button can
    // dismiss the barrier, after which pop() would close the feed page / main
    // shell instead.
    ModalRoute<void>? barrierRoute;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (barrierContext) {
        barrierRoute ??= ModalRoute.of<void>(barrierContext);
        return const Center(child: CircularProgressIndicator());
      },
    );
    Widget? page;
    try {
      page = await ref
          .read(threadEntryOpenerProvider)
          .openThreadEntry(
            tid: entry.thread.tid,
            initialTitle: entry.thread.subject,
            sourceTagName: entry.thread.sourceTagName,
          );
    } catch (_) {
      page = null;
    }
    // Remove the barrier before the mounted check so a mid-await dispose never
    // strands the spinner. removeRoute requires the route to still be installed;
    // the back button may have dismissed it already, so tolerate that and never
    // fall back to pop(), which would close an underlying page.
    final barrier = barrierRoute;
    if (barrier != null) {
      try {
        navigator.removeRoute(barrier);
      } catch (_) {
        // Barrier already left the stack; nothing left to remove.
      }
    }
    if (!mounted) {
      return;
    }
    final target =
        page ??
        ThreadDetailPage(
          tid: entry.thread.tid,
          subject: entry.thread.subject,
          initialForumName: _boardLabel(l10n, entry.fid),
        );
    navigator.push(MaterialPageRoute<void>(builder: (_) => target));
  }

  String _boardLabel(AppLocalizations l10n, String fid) => switch (fid) {
    '30' => l10n.updatesBoardComic,
    '55' => l10n.updatesBoardLightNovel,
    _ => '',
  };
}

class _ThreadTile extends StatelessWidget {
  const _ThreadTile({
    required this.entry,
    required this.board,
    required this.onTap,
  });

  final UpdatesFeedEntry entry;
  final UpdatesFeedBoard board;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final thread = entry.thread;
    final l10n = AppLocalizations.of(context);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Comic entries carry a cover thumbnail resolved from the
            // thread's first post images; novel rows stay text-only.
            if (board == UpdatesFeedBoard.comic) ...[
              _UpdatesCoverImage(tid: entry.thread.tid),
              const SizedBox(width: 10),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    thread.subject,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyLarge,
                  ),
                  const SizedBox(height: 6),
                  DefaultTextStyle(
                    style: theme.textTheme.bodySmall!.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    child: Wrap(
                      spacing: 10,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        // The novel feed merges two boards, so mark the source.
                        if (board == UpdatesFeedBoard.novel)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: theme.colorScheme.secondaryContainer,
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              switch (entry.fid) {
                                '55' => l10n.updatesBoardLightNovel,
                                _ => entry.fid,
                              },
                              style: theme.textTheme.labelSmall!.copyWith(
                                color: theme.colorScheme.onSecondaryContainer,
                              ),
                            ),
                          ),
                        if (thread.sourceTagName?.trim().isNotEmpty ?? false)
                          Text('#${thread.sourceTagName!.trim()}'),
                        if (thread.author.trim().isNotEmpty)
                          Text(thread.author),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const Icon(Icons.mode_comment_outlined, size: 14),
                            const SizedBox(width: 2),
                            Text('${thread.replies}'),
                            const SizedBox(width: 6),
                            const Icon(Icons.visibility_outlined, size: 14),
                            const SizedBox(width: 2),
                            Text('${thread.views}'),
                          ],
                        ),
                        if (thread.dateline.trim().isNotEmpty)
                          Text(thread.dateline.trim()),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Work group header + chapter rows, mirroring how 300X merged updated
/// entries of the same work. The header thumbnail uses the first chapter's
/// cover; chapter rows open their own work detail page like single entries.
class _WorkGroupTile extends StatelessWidget {
  const _WorkGroupTile({
    required this.title,
    required this.chapters,
    required this.board,
    required this.onTapEntry,
  });

  final String title;
  final List<UpdatesFeedChapter> chapters;
  final UpdatesFeedBoard board;
  final ValueChanged<UpdatesFeedEntry> onTapEntry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: () => onTapEntry(chapters.first.entry),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (board == UpdatesFeedBoard.comic) ...[
                  _UpdatesCoverImage(tid: chapters.first.entry.thread.tid),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            for (final chapter in chapters)
              _ChapterRow(
                chapter: chapter,
                onTap: () => onTapEntry(chapter.entry),
              ),
          ],
        ),
      ),
    );
  }
}

class _ChapterRow extends StatelessWidget {
  const _ChapterRow({required this.chapter, required this.onTap});

  final UpdatesFeedChapter chapter;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final entry = chapter.entry;
    final thread = entry.thread;
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.only(left: 8, top: 4, bottom: 4),
        child: Row(
          children: [
            const Icon(Icons.chevron_right, size: 16),
            const SizedBox(width: 4),
            Expanded(
              child: Text(
                chapter.label ?? thread.subject,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium,
              ),
            ),
            if (thread.dateline.trim().isNotEmpty) ...[
              const SizedBox(width: 6),
              Text(
                thread.dateline.trim(),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Resolves and renders the first-post cover image of a thread through the
/// shared LibraryCoverImage pipeline; shows a neutral placeholder when no
/// cover URL is known.
class _UpdatesCoverImage extends ConsumerWidget {
  const _UpdatesCoverImage({required this.tid});

  final String tid;

  static const double _width = 56;
  static const double _height = 74;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final url = ref.watch(
      updatesThreadCoverUrlProvider(tid).select((value) => value.value),
    );
    final placeholder = Container(
      width: _width,
      height: _height,
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Icon(
        Icons.image_outlined,
        size: 20,
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
    if (url == null || url.trim().isEmpty) {
      return placeholder;
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: LibraryCoverImage(
        asset: LibraryCoverAssetRef(
          assetId: LibraryCoverAssetIds.source(
            ownerType: 'updates',
            ownerId: tid,
          ),
          revision: 1,
          kind: LibraryCoverAssetKind.source,
          sourceUrl: url,
        ),
        fit: BoxFit.cover,
        placeholder: placeholder,
        width: _width,
        height: _height,
      ),
    );
  }
}

/// 300X-style grid for the update feed: cover cards in a responsive
/// 3/4/5-column layout (phones/small tablets/wide), matching the 300X
/// library grid's spacing and 0.62 aspect ratio.
class _UpdatesGridView extends StatelessWidget {
  const _UpdatesGridView({
    required this.controller,
    required this.items,
    required this.board,
    required this.hasMore,
    required this.onOpenEntry,
  });

  final ScrollController controller;
  final List<UpdatesFeedItem> items;
  final UpdatesFeedBoard board;
  final bool hasMore;
  final ValueChanged<UpdatesFeedEntry> onOpenEntry;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final int columns = constraints.maxWidth < 600
            ? 3
            : constraints.maxWidth < 900
            ? 4
            : 5;
        return CustomScrollView(
          controller: controller,
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: <Widget>[
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
              sliver: SliverGrid(
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  mainAxisSpacing: 18,
                  crossAxisSpacing: 12,
                  childAspectRatio: 0.58,
                ),
                delegate: SliverChildBuilderDelegate((context, index) {
                  return switch (items[index]) {
                    UpdatesSingleFeedItem(:final entry) => _UpdatesGridCard(
                      tid: entry.thread.tid,
                      title: entry.thread.subject,
                      subtitle: _singleSubtitle(entry),
                      board: board,
                      onTap: () => onOpenEntry(entry),
                    ),
                    UpdatesWorkFeedItem(:final title, :final chapters) =>
                      _UpdatesGridCard(
                        tid: chapters.first.entry.thread.tid,
                        title: title,
                        subtitle: chapters.length > 1
                            ? l10n.updatesGridUpdatedCount(chapters.length)
                            : (chapters.first.label ?? title),
                        board: board,
                        onTap: () => onOpenEntry(chapters.first.entry),
                      ),
                  };
                }, childCount: items.length),
              ),
            ),
            if (hasMore)
              const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.all(20),
                  child: Center(
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  String _singleSubtitle(UpdatesFeedEntry entry) {
    final thread = entry.thread;
    return <String>[
      if (thread.author.trim().isNotEmpty) thread.author.trim(),
      if (thread.dateline.trim().isNotEmpty) thread.dateline.trim(),
    ].join(' · ');
  }
}

/// One grid cell: a large cover over a one-line title and a muted subtitle,
/// mirroring the 300X WorkGridCard shape.
class _UpdatesGridCard extends StatelessWidget {
  const _UpdatesGridCard({
    required this.tid,
    required this.title,
    required this.subtitle,
    required this.board,
    required this.onTap,
  });

  final String tid;
  final String title;
  final String subtitle;
  final UpdatesFeedBoard board;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: scheme.shadow.withValues(
                        alpha: dark ? 0.34 : 0.12,
                      ),
                      blurRadius: 14,
                      offset: const Offset(0, 5),
                    ),
                  ],
                  border: Border.all(
                    color: dark
                        ? Colors.white.withValues(alpha: 0.10)
                        : Colors.white.withValues(alpha: 0.70),
                    width: 0.9,
                  ),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: SizedBox.expand(
                    child: _UpdatesGridCover(
                      tid: tid,
                      title: title,
                      board: board,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                height: 1.2,
                fontWeight: FontWeight.w700,
              ),
            ),
            if (subtitle.trim().isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontSize: 10.5,
                    height: 1.2,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Resolves the thread's first-post cover through the shared pipeline; both
/// boards show covers now (300X parity). Falls back to the text cover while
/// unresolved or when the thread carries no image.
class _UpdatesGridCover extends ConsumerWidget {
  const _UpdatesGridCover({
    required this.tid,
    required this.title,
    required this.board,
  });

  final String tid;
  final String title;
  final UpdatesFeedBoard board;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final url = ref.watch(
      updatesThreadCoverUrlProvider(tid).select((value) => value.value),
    );
    final fallback = _UpdatesTextCover(title: title, board: board);
    if (url == null || url.trim().isEmpty) {
      return fallback;
    }
    return LibraryCoverImage(
      asset: LibraryCoverAssetRef(
        assetId: LibraryCoverAssetIds.source(
          ownerType: 'updates',
          ownerId: tid,
        ),
        revision: 1,
        kind: LibraryCoverAssetKind.source,
        sourceUrl: url,
      ),
      fit: BoxFit.cover,
      placeholder: fallback,
    );
  }
}

/// Text-only cover in the 300X WorkTextCover shape: a board-type icon
/// top-left and the title centered, themed for light/dark. Shown whenever a
/// thread has no cover image.
class _UpdatesTextCover extends StatelessWidget {
  const _UpdatesTextCover({required this.title, required this.board});

  final String title;
  final UpdatesFeedBoard board;

  @override
  Widget build(BuildContext context) {
    final bool dark = Theme.of(context).brightness == Brightness.dark;
    final Color accent = dark
        ? const Color(0xff9ec5ff)
        : const Color(0xff4f6f9f);
    final Color accentSoft = dark
        ? const Color(0xff7fa9e8)
        : const Color(0xff7c97bf);
    final Color foreground = dark
        ? const Color(0xffeef3fa)
        : const Color(0xff2f3b4c);
    final bool isComic = board == UpdatesFeedBoard.comic;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool compact = constraints.maxWidth < 100;
        return DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: dark
                  ? const <Color>[
                      Color(0xff3a4350),
                      Color(0xff2b323d),
                      Color(0xff232932),
                    ]
                  : const <Color>[
                      Color(0xfff2f7ff),
                      Color(0xffe6effc),
                      Color(0xffdbe7f7),
                    ],
            ),
          ),
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              // 书脊：左侧一条淡淡的装订阴影，让占位封更像一本纸质书。
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: compact ? 5 : 7,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: <Color>[
                        accent.withValues(alpha: dark ? 0.34 : 0.22),
                        accent.withValues(alpha: 0.0),
                      ],
                    ),
                  ),
                ),
              ),
              Positioned(
                right: compact ? -22 : -30,
                bottom: compact ? -20 : -26,
                child: Icon(
                  isComic
                      ? Icons.auto_stories_rounded
                      : Icons.menu_book_rounded,
                  size: compact ? 72 : 92,
                  color: accent.withValues(alpha: dark ? 0.13 : 0.10),
                ),
              ),
              Padding(
                padding: EdgeInsets.fromLTRB(
                  compact ? 11 : 14,
                  compact ? 9 : 12,
                  compact ? 9 : 12,
                  compact ? 9 : 11,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Container(
                          width: 6,
                          height: 6,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: accentSoft,
                          ),
                        ),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            isComic ? '漫画' : '轻小说',
                            maxLines: 1,
                            overflow: TextOverflow.clip,
                            style: TextStyle(
                              color: accent,
                              fontSize: compact ? 7.5 : 9,
                              fontWeight: FontWeight.w700,
                              letterSpacing: 1.0,
                              height: 1.0,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    // 伪章节装饰线：两条短横线模拟封面上的书名排版层次。
                    Container(
                      width: compact ? 16 : 22,
                      height: 2,
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.55),
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    const Spacer(),
                    Text(
                      title,
                      maxLines: compact ? 3 : 4,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: foreground,
                        fontSize: compact ? 11 : 13,
                        fontWeight: FontWeight.w800,
                        height: 1.32,
                        letterSpacing: 0.2,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Container(
                      height: 1,
                      width: double.infinity,
                      color: accent.withValues(alpha: dark ? 0.20 : 0.16),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '在论坛查看原帖',
                      maxLines: 1,
                      overflow: TextOverflow.clip,
                      style: TextStyle(
                        color: accent.withValues(alpha: 0.78),
                        fontSize: compact ? 7 : 8.5,
                        fontWeight: FontWeight.w600,
                        height: 1.0,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _MessageView extends StatelessWidget {
  const _MessageView({
    required this.message,
    required this.actionLabel,
    required this.onAction,
  });

  final String message;
  final String actionLabel;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.cloud_off_rounded,
            size: 40,
            color: Theme.of(
              context,
            ).colorScheme.onSurfaceVariant.withValues(alpha: 0.55),
          ),
          const SizedBox(height: 12),
          Text(
            message,
            style: Theme.of(
              context,
            ).textTheme.bodyMedium?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: 12),
          FilledButton.tonal(onPressed: onAction, child: Text(actionLabel)),
        ],
      ),
    );
  }
}

/// 顶部动作按钮的玻璃圆底。
class _GlassIconButton extends StatelessWidget {
  const _GlassIconButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return GlassSurface(
      borderRadius: 999,
      blurSigma: 12,
      padding: const EdgeInsets.all(2),
      child: IconButton(
        visualDensity: VisualDensity.compact,
        iconSize: 20,
        icon: Icon(icon),
        tooltip: tooltip,
        onPressed: onPressed,
      ),
    );
  }
}
