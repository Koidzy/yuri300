import 'package:html/parser.dart' as html_parser;
import 'package:yuri300/features/novel/domain/models/novel_thread_models.dart';
import 'package:yuri300/features/novel/domain/services/novel_episode_composer.dart';
import 'package:yamibo_forum_client/yamibo_forum_client_contracts.dart';

/// Test double for the novel episode composer used by the chapter-sync tests.
///
/// It reproduces the filtering contract the sync service relies on: a post
/// becomes one chapter unless it belongs to another author, is a metadata-only
/// first floor (简介/目录), is a Discuz quote reply, or carries no content at
/// all. The real 300X composer is covered by x300_episode_composer_test.dart;
/// these tests exercise the sync service's paging, staging, and fallback
/// logic, not chapter parsing.
class FakeEpisodeComposer implements NovelEpisodeComposer {
  const FakeEpisodeComposer();

  @override
  List<NovelEpisodeDraft> compose({
    required String novelId,
    required String tid,
    required String publisherId,
    required ThreadPost post,
    List<ThreadPost> sameAuthorContinuations = const <ThreadPost>[],
    String? titleOverride,
    bool firstPostIsChapter = false,
    required int authorFilteredPage,
    required int orderIndexStart,
  }) {
    // Author mismatch: the crawl is publisher-scoped, foreign floors are not
    // chapters of this novel.
    if (post.authorId.trim() != publisherId.trim()) {
      return const <NovelEpisodeDraft>[];
    }
    // The first floor of a Discuz novel thread is metadata (简介/目录). The
    // sync service only asks for it as a chapter when the directory crawl
    // proves it carries the opening (firstPostIsChapter).
    final bool isFirstFloor = post.isFirst || post.number == 1;
    if (isFirstFloor && !firstPostIsChapter) {
      return const <NovelEpisodeDraft>[];
    }
    // A Discuz quote reply is conversation around the work, not a chapter.
    final fragment = html_parser.parseFragment(post.message);
    if (fragment.querySelector('.quote') != null) {
      return const <NovelEpisodeDraft>[];
    }
    // Empty floors carry no readable body.
    if (post.message.trim().isEmpty) {
      return const <NovelEpisodeDraft>[];
    }
    return <NovelEpisodeDraft>[
      NovelEpisodeDraft(
        episodeId: '$novelId:${post.pid.trim()}',
        novelId: novelId,
        sourceTid: tid,
        sourcePid: post.pid.trim(),
        sourcePage: authorFilteredPage,
        episodeTitle: titleOverride ?? '第${orderIndexStart + 1}章',
        orderIndex: orderIndexStart,
        datelineText: post.dateline,
        rawHtml: post.message,
        plainText: post.message,
        paragraphs: <String>[post.message],
        imageUrls: const <String>[],
      ),
    ];
  }
}