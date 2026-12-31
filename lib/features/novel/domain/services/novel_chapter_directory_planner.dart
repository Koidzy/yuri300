import 'package:yuri300/features/thread/domain/services/forum_post_dom_extractor.dart';
import 'package:yamibo_forum_client/yamibo_forum_client_contracts.dart';

/// Reference kinds discovered inside a novel's first post.
enum NovelChapterReferenceKind { externalThread, sameThreadPost }

/// One chapter reference parsed out of the first post's links.
class NovelChapterReference {
  const NovelChapterReference({
    required this.kind,
    required this.title,
    this.tid,
    this.pid,
  });

  final NovelChapterReferenceKind kind;
  final String title;
  final String? tid;
  final String? pid;
}

/// One tag directory link (misc.php?mod=tag&id=..) found in the first post.
///
/// 300X treats such pages as the strongest directory evidence: the tag page
/// lists the chapter threads, so the sync layer expands them through the
/// tag directory contract instead of trusting inline links alone.
class NovelChapterTagReference {
  const NovelChapterTagReference({required this.tagId, required this.title});

  final String tagId;
  final String title;
}

/// Chapter-directory evidence extracted from a thread's first post.
///
/// The plan is intentionally advisory: the synchronization layer keeps the
/// author-floor crawl as the fallback whenever these references turn out to
/// be unusable.
class NovelChapterDirectoryPlan {
  const NovelChapterDirectoryPlan({
    required this.externalReferences,
    required this.titlesByPid,
    this.tagReferences = const <NovelChapterTagReference>[],
  });

  /// Chapter links that point at other threads (multi-thread novels).
  final List<NovelChapterReference> externalReferences;

  /// Titles for floors inside the current thread (inline catalogs).
  final Map<String, String> titlesByPid;

  /// Tag directory pages linked from the first post (300X's primary
  /// directory evidence).
  final List<NovelChapterTagReference> tagReferences;

  bool get hasExternalDirectory =>
      externalReferences.length >= 2 || tagReferences.isNotEmpty;
}

/// Ported from the 300X client's first-post directory detection: anchors in
/// the first post whose text looks like a chapter heading define either an
/// external chapter list or better titles for floors in this thread.
final class NovelChapterDirectoryPlanner {
  const NovelChapterDirectoryPlanner({
    ForumPostDomExtractor domExtractor = const ForumPostDomExtractor(),
    ForumReferenceResolver referenceResolver = const ForumReferenceResolver(),
    this.maxExternalReferences = 2000,
    this.maxTagReferences = 8,
  }) : _domExtractor = domExtractor,
       _referenceResolver = referenceResolver;

  final ForumPostDomExtractor _domExtractor;
  final ForumReferenceResolver _referenceResolver;
  final int maxExternalReferences;
  final int maxTagReferences;

  /// Discuz floor-jump anchor: mod=redirect&goto=findpost&ptid=..&pid=..
  static final RegExp _findpostAnchor = RegExp(
    r'goto=findpost&ptid=(\d+)(?:&pid=(\d+))?',
  );
  static final RegExp _pidParameter = RegExp(r'[?&#]pid=(\d+)');

  /// Chapter-like anchor text (第X章/话/回…, 序章/番外/特典…, "001 title").
  static final RegExp _chapterText = RegExp(
    r'第\s*[0-9０-９〇零一二三四五六七八九十百千两①-⑳Ⅰ-Ⅹⅰ-ⅹIVXivx]{1,12}\s*[章回節节话話卷捲篇幕折]'
    r'|序章|序言|前言|楔子|終章|终章|尾聲|尾声|番外|特典|附錄|附录|後記|后记'
    r'|(?:^|\s)[0-9０-９]{1,4}\s*[、.．:：\-—]',
  );

  /// Pagination/navigation anchors that may match the chapter pattern.
  static const Set<String> _navigationWords = <String>{
    '上一页',
    '上一頁',
    '下一页',
    '下一頁',
    '回复',
    '回覆',
    '举报',
    '返回列表',
    '返回目录',
    '返回目錄',
  };

  /// Link labels that mark a tag page as a chapter directory (300X's
  /// `_isDirectoryLink` rule).
  static const Set<String> _catalogLabelWords = <String>{
    '目录',
    '目錄',
    '索引',
    '合集',
    '合輯',
  };

  NovelChapterDirectoryPlan plan({
    required String tid,
    required String firstPostHtml,
  }) {
    final normalizedTid = tid.trim();
    if (normalizedTid.isEmpty) {
      return const NovelChapterDirectoryPlan(
        externalReferences: <NovelChapterReference>[],
        titlesByPid: <String, String>{},
      );
    }

    final external = <NovelChapterReference>[];
    final tags = <NovelChapterTagReference>[];
    final titlesByPid = <String, String>{};
    final seenTids = <String>{normalizedTid};
    final seenPids = <String>{};
    final seenTagIds = <String>{};

    for (final anchor in _domExtractor.extractAnchors(firstPostHtml)) {
      final text = _normalize(anchor.text);
      if (text.isEmpty || text.length > 80 || _navigationWords.contains(text)) {
        continue;
      }

      // Tag directories carry no tid, so they must be recognized before the
      // chapter-text filter; only catalog-labeled tag pages count.
      final tagId = _referenceResolver.extractTagId(anchor.normalizedUrl);
      if (tagId != null) {
        if (_catalogLabelWords.any(text.contains) &&
            seenTagIds.add(tagId) &&
            tags.length < maxTagReferences) {
          tags.add(NovelChapterTagReference(tagId: tagId, title: text));
        }
        continue;
      }

      if (!_chapterText.hasMatch(text)) {
        continue;
      }

      final findpost = _findpostAnchor.firstMatch(anchor.rawHref);
      if (findpost != null) {
        final anchorThreadTid = findpost.group(1);
        final pid = findpost.group(2);
        if (anchorThreadTid == normalizedTid) {
          if (pid != null && seenPids.add(pid)) {
            titlesByPid[pid] = text;
          }
          continue;
        }
        // 300X reads a cross-thread findpost anchor as a chapter reference
        // carrying the anchored floor: the sync layer resolves it through
        // the post-locator redirect (one request) instead of guessing which
        // floor starts the chapter.
        if (pid != null &&
            anchorThreadTid != null &&
            seenTids.add(anchorThreadTid) &&
            external.length < maxExternalReferences) {
          external.add(
            NovelChapterReference(
              kind: NovelChapterReferenceKind.externalThread,
              title: text,
              tid: anchorThreadTid,
              pid: pid,
            ),
          );
        }
        continue;
      }

      final anchorTid = anchor.tid;
      if (anchorTid == null) {
        continue;
      }
      if (anchorTid == normalizedTid) {
        final pid = _pidParameter.firstMatch(anchor.rawHref)?.group(1);
        if (pid != null && seenPids.add(pid)) {
          titlesByPid[pid] = text;
        }
        continue;
      }
      if (seenTids.add(anchorTid) && external.length < maxExternalReferences) {
        // A same-format thread link may still carry the anchored floor in
        // its fragment (thread-…-1.html#pid); 300X uses that pid for the
        // single-request redirect fetch.
        final anchorPid = _pidParameter.firstMatch(anchor.rawHref)?.group(1);
        external.add(
          NovelChapterReference(
            kind: NovelChapterReferenceKind.externalThread,
            title: text,
            tid: anchorTid,
            pid: anchorPid,
          ),
        );
      }
    }

    return NovelChapterDirectoryPlan(
      externalReferences: external,
      titlesByPid: titlesByPid,
      tagReferences: tags,
    );
  }

  String _normalize(String value) {
    return value
        .replaceAll(' ', ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }
}
