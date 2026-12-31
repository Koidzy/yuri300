// 移植自 300X-1.0.11 lib/features/library/domain/thread_models.dart 与
// library_models.dart 的章节解析相关模型。原样保留 300X 的判据与结构，
// 仅把包名 x300 改写为 yuri300 内的相对路径。此模块是 300X 移动端 HTML
// 解析链的移植体，与 yuri300 既有 novel 链路并存，后续由数据流适配层接入。

/// 帖子内容块基类。300X 用 sealed class 区分文本块与图片块。
sealed class PostContentBlock {
  const PostContentBlock({this.substantiveQuote = false});

  final bool substantiveQuote;
}

class PostTextBlock extends PostContentBlock {
  const PostTextBlock({
    required this.text,
    this.heading = false,
    super.substantiveQuote,
  });

  final String text;
  final bool heading;
}

class PostImageBlock extends PostContentBlock {
  const PostImageBlock({
    required this.uri,
    this.alt = '',
    super.substantiveQuote,
  });

  final Uri uri;
  final String alt;
}

enum ThreadLinkKind { previous, next, chapter, directory, related }

class ThreadLink {
  const ThreadLink({
    required this.label,
    required this.uri,
    required this.kind,
    this.tid,
    this.pid,
  });

  final String label;
  final Uri uri;
  final ThreadLinkKind kind;
  final int? tid;
  final int? pid;
}

/// 论坛版块。300X 用它区分漫画区/文学区/轻小说，章节解析按版块走不同分支。
enum ForumBoard {
  comic(fid: 30, label: '漫画区', kind: LibraryKind.comic),
  literature(fid: 49, label: '文学区', kind: LibraryKind.novel),
  lightNovel(fid: 55, label: '轻小说', kind: LibraryKind.novel);

  const ForumBoard({
    required this.fid,
    required this.label,
    required this.kind,
  });

  final int fid;
  final String label;
  final LibraryKind kind;

  static ForumBoard? fromFid(int fid) {
    for (final ForumBoard board in values) {
      if (board.fid == fid) {
        return board;
      }
    }
    return null;
  }
}

enum LibraryKind { comic, novel }

/// 单条帖子。300X 的章节正文匹配以 [author]（作者名）为判据，绝不依赖 uid。
class SourcePost {
  const SourcePost({
    required this.pid,
    required this.tid,
    required this.page,
    required this.floor,
    required this.author,
    required this.timeLabel,
    required this.isOriginalPoster,
    required this.blocks,
    required this.links,
  });

  final int pid;
  final int tid;
  final int page;
  final int floor;
  final String author;
  final String timeLabel;
  final bool isOriginalPoster;
  final List<PostContentBlock> blocks;
  final List<ThreadLink> links;

  List<Uri> get imageUris => blocks
      .whereType<PostImageBlock>()
      .map((PostImageBlock block) => block.uri)
      .toList(growable: false);

  String get plainText => blocks
      .whereType<PostTextBlock>()
      .map((PostTextBlock block) => block.text)
      .join('\n\n');
}

/// 一整页帖子流。300X 的章节解析以页为单位读取帖子。
class ForumThreadPage {
  const ForumThreadPage({
    required this.tid,
    required this.board,
    required this.title,
    required this.uri,
    required this.posts,
    required this.currentPage,
    required this.totalPages,
    this.typeName = '',
    this.nextPageUri,
    this.originalPosterUri,
  });

  final int tid;
  final ForumBoard board;
  final String title;
  final Uri uri;
  final List<SourcePost> posts;
  final int currentPage;
  final int totalPages;
  final String typeName;
  final Uri? nextPageUri;
  final Uri? originalPosterUri;

  SourcePost? get originalPost {
    for (final SourcePost post in posts) {
      if (post.isOriginalPoster && post.floor == 1) {
        return post;
      }
    }
    for (final SourcePost post in posts) {
      if (post.isOriginalPoster) {
        return post;
      }
    }
    return posts.isEmpty ? null : posts.first;
  }
}

/// 章节。300X 用 sourcePid/sourceEndPid 定位章节楼范围，用
/// sourceStartBlock/sourceEndBlock 定位单帖内的块范围（块序列切章）。
class Chapter {
  const Chapter({
    required this.id,
    required this.title,
    required this.sourceUri,
    required this.sourceTid,
    this.sourcePid,
    this.sourceEndPid,
    this.sourceStartBlock,
    this.sourceEndBlock,
    this.order,
  });

  final String id;
  final String title;
  final Uri sourceUri;
  final int sourceTid;
  final int? sourcePid;
  final int? sourceEndPid;
  final int? sourceStartBlock;
  final int? sourceEndBlock;
  final double? order;
}
