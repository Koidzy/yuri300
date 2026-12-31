import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yuri300/features/content_rendering_shared/content_rendering.dart';
import 'package:yuri300/features/novel/data/models/novel_models.dart';
import 'package:yuri300/features/novel/domain/models/novel_reader_marks.dart';
import 'package:yuri300/features/novel/domain/services/novel_reader_progress_policy.dart';
import 'package:yuri300/features/novel/presentation/models/novel_reader_page_fragment.dart';
import 'package:yuri300/features/novel/presentation/models/novel_reader_pagination_key.dart';
import 'package:yuri300/features/novel/presentation/models/novel_reader_pagination_plan.dart';
import 'package:yuri300/features/novel/presentation/models/novel_reader_pagination_progress.dart';
import 'package:yuri300/features/novel/presentation/models/novel_reader_prepared_chapter.dart';
import 'package:yuri300/features/novel/presentation/services/novel_forum_html_render_theme_factory.dart';
import 'package:yuri300/features/novel/presentation/services/novel_reader_display_resolvers.dart';
import 'package:yuri300/features/novel/presentation/services/novel_reader_pagination_coordinator.dart';
import 'package:yuri300/features/novel/presentation/widgets/novel_reader_html_paged_surface.dart';

import '../../../test_support/localized_test_app.dart';

// 阅读器横屏画幅回归：宽大于高的视口（横屏/分屏/自由窗口）里，分页正文
// 必须用满可用宽度（与 300X 一致），只由用户页边距收窄；contentMaxWidth
// 竖屏上限不得作用于横屏。竖屏行为保持原样。

const _episodeId = 'landscape-episode';
const _novelId = 'landscape-novel';

const _episode = NovelEpisodeItem(
  episodeId: _episodeId,
  novelId: _novelId,
  sourceTid: '6300',
  episodeTitle: '第一章',
  orderIndex: 0,
);

void main() {
  testWidgets('paged surface paginates at full width in landscape', (
    tester,
  ) async {
    final coordinator = _KeyCapturingPaginationCoordinator();
    await tester.binding.setSurfaceSize(const Size(900, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_buildSurface(coordinator: coordinator));
    await tester.pumpAndSettle();

    // 900 - 2 * pagePadding(8) = 884：横屏画幅用满，不套 720 上限。
    const expectedWidthPx = 884;
    expect(coordinator.keys, isNotEmpty);
    expect(coordinator.keys.last.viewportWidthPx, expectedWidthPx);
    // 回归护栏：修复前横屏会被 contentMaxWidth 压回 720。
    expect(coordinator.keys.every((key) => key.viewportWidthPx > 720), isTrue);
  });

  testWidgets('paged surface keeps user padding as the only landscape bound', (
    tester,
  ) async {
    final coordinator = _KeyCapturingPaginationCoordinator();
    await tester.binding.setSurfaceSize(const Size(900, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _buildSurface(coordinator: coordinator, pagePadding: 40),
    );
    await tester.pumpAndSettle();

    // DIY 页边距仍然生效：900 - 2 * 40 = 820。
    expect(coordinator.keys, isNotEmpty);
    expect(coordinator.keys.last.viewportWidthPx, 820);
  });

  testWidgets('paged surface keeps the contentMaxWidth cap in portrait', (
    tester,
  ) async {
    final coordinator = _KeyCapturingPaginationCoordinator();
    await tester.binding.setSurfaceSize(const Size(900, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_buildSurface(coordinator: coordinator));
    await tester.pumpAndSettle();

    // 竖屏路径逐字保留：min(900 - 16, 720) = 720。
    expect(coordinator.keys, isNotEmpty);
    expect(coordinator.keys.last.viewportWidthPx, 720);
  });

  testWidgets('paged surface uses full width on narrow portrait screens', (
    tester,
  ) async {
    final coordinator = _KeyCapturingPaginationCoordinator();
    await tester.binding.setSurfaceSize(const Size(400, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_buildSurface(coordinator: coordinator));
    await tester.pumpAndSettle();

    // 窄屏竖屏本就不触顶：min(400 - 16, 720) = 384。
    expect(coordinator.keys, isNotEmpty);
    expect(coordinator.keys.last.viewportWidthPx, 384);
  });
}

Widget _buildSurface({
  required NovelReaderPaginationCoordinator coordinator,
  double? pagePadding,
}) {
  final preferences = NovelReaderPreferences.defaults().copyWith(
    flowMode: NovelReaderFlowMode.pagedLtr,
    pagePadding: pagePadding,
  );
  final theme = ThemeData.light();
  final palette = const NovelReaderThemeResolver().resolve(
    preferences: preferences,
    theme: theme,
  );
  return LocalizedTestApp(
    theme: theme,
    home: Scaffold(
      body: NovelReaderHtmlPagedSurface(
        rawHtml: '<p>横屏画幅正文</p>',
        episode: _episode,
        preferences: preferences,
        typography: const NovelReaderTypographyResolver().resolve(
          preferences: preferences,
          theme: theme,
          palette: palette,
        ),
        theme: const NovelForumHtmlRenderThemeFactory().fromPalette(palette),
        imageReferer: 'https://bbs.yamibo.com/',
        progressSnapshot: const NovelReaderProgressSnapshot(
          novelId: _novelId,
          episodeId: _episodeId,
          flowMode: NovelReaderFlowMode.pagedLtr,
          scrollOffset: 0,
          pageIndex: 0,
          progressPercent: 0,
        ),
        coordinatorBuilder: ({
          required BuildContext context,
          required ForumHtmlThemeContext theme,
          required ForumHtmlReaderPreferences preferences,
          required String sourceId,
          required String? threadId,
          required String? imageCacheOwnerId,
          required String? imageReferer,
        }) => coordinator,
      ),
    ),
  );
}

/// Records every pagination key the surface asks for, so width-chain tests
/// can assert the measured viewport without running the real paginator.
final class _KeyCapturingPaginationCoordinator
    implements NovelReaderPaginationCoordinator {
  final List<NovelReaderPaginationKey> keys = <NovelReaderPaginationKey>[];

  @override
  Future<NovelReaderPaginationPlan> paginate({
    required NovelReaderPreparedChapter chapter,
    required NovelReaderPaginationKey key,
  }) async {
    keys.add(key);
    return _plan(chapter: chapter, key: key);
  }

  @override
  Stream<NovelReaderPaginationProgress> paginateIncrementally({
    required NovelReaderPreparedChapter chapter,
    required NovelReaderPaginationKey key,
  }) {
    keys.add(key);
    return Stream<NovelReaderPaginationProgress>.value(
      NovelReaderPaginationProgress(
        plan: _plan(chapter: chapter, key: key),
        isComplete: true,
        processedAtomCount: 1,
        totalAtomCount: 1,
      ),
    );
  }

  @override
  bool isCached(NovelReaderPaginationKey key) => false;

  @override
  void cancelPending() {}

  @override
  void clear() {}

  @override
  void clearEpisode(String episodeId) {}
}

NovelReaderPaginationPlan _plan({
  required NovelReaderPreparedChapter chapter,
  required NovelReaderPaginationKey key,
}) {
  return NovelReaderPaginationPlan(
    key: key,
    episodeId: chapter.episodeId,
    pages: <NovelReaderPageFragment>[
      NovelReaderPageFragment(
        index: 0,
        html: '<p>第 1 页</p>',
        startAnchor: NovelReaderTextAnchor(
          episodeId: _episode.episodeId,
          nodeId: 'paragraph-0',
        ),
        endAnchor: NovelReaderTextAnchor(
          episodeId: _episode.episodeId,
          nodeId: 'paragraph-0',
          textOffset: 4,
        ),
        imageIndices: const <int>[],
        usedHeight: 80,
        availableHeight: 600,
      ),
    ],
    atomCount: 1,
  );
}
