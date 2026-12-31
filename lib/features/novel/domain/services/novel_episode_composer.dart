import 'package:yamibo_forum_client/yamibo_forum_client_contracts.dart';

import '../models/novel_thread_models.dart';

/// Turns one raw author post, plus any continuations detected on the thread,
/// into the structured chapter drafts that persistence and readers consume.
/// Implementations may split a post into multiple chapters; the sync service
/// treats the returned list as the authoritative result.
abstract interface class NovelEpisodeComposer {
  /// Compose chapter drafts for one authored post.
  ///
  /// [post] is the raw forum post owned by the novel author. [tid],
  /// [publisherId], and [novelId] provide the source and library context.
  /// [sameAuthorContinuations] contains later posts in the same authored run;
  /// implementations may ignore them when every post should remain separate.
  /// [titleOverride] is an optional directory-supplied title that takes
  /// precedence over generated titles. [firstPostIsChapter] marks the first
  /// authored post in an external-directory crawl, where callers know it is
  /// the book opening. [authorFilteredPage] is the thread page containing the
  /// OP and is used for first-page source attribution. [orderIndexStart] is
  /// the first chapter ordinal for this request; implementations must preserve
  /// relative order inside one post but may ignore the absolute baseline.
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
  });
}