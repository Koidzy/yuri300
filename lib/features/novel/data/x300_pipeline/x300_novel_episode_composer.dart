// 数据流适配层：实现 yuri300 的 NovelEpisodeComposer 接口，内部整条跑移植的
// 300X 解析链——ThreadPost 经 X300PostAdapter 转成 SourcePost，交
// X300NovelChapterResolver 切章（块序列切章优先，单帖兜底一章），再由
// ChapterContentSelector 按 300X 判据提取正文，最后转成 yuri300 的
// NovelEpisodeDraft 入库。OP 判定、可读帖门槛、实质引用、权限壳拒绝全是
// 300X 原判据，uid 不参与。

import 'package:yuri300/features/novel/data/x300_pipeline/x300_chapter_content_selector.dart';
import 'package:yuri300/features/novel/data/x300_pipeline/x300_chapter_resolver.dart';
import 'package:yuri300/features/novel/data/x300_pipeline/x300_post_adapter.dart';
import 'package:yuri300/features/novel/data/x300_pipeline/x300_source_models.dart';
import 'package:yuri300/features/novel/domain/models/novel_thread_models.dart';
import 'package:yuri300/features/novel/domain/services/novel_episode_composer.dart';
import 'package:yamibo_forum_client/yamibo_forum_client_contracts.dart';

/// 不同译者/搬运账号发布的章节楼：以明确的章节标题 + 足够篇幅识别，
  /// 用于放宽“只认楼主 UID”的作者过滤，避免多译者作品丢章。
bool _looksLikeStrongChapterPost(ThreadPost post) {
  final text = post.message
      .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'</(p|div|li)>', caseSensitive: false), '\n')
      .replaceAll(RegExp(r'<[^>]+>'), '')
      .replaceAll('&nbsp;', ' ')
      .trim();
  if (text.length < 200) return false;
  for (final line in text.split(RegExp(r'[\r\n]+'))) {
    final candidate = line.trim();
    if (candidate.isEmpty) continue;
    if (candidate.length > 80) return false;
    return RegExp(
      r'^[【\[（(<《「『\s]*(第\s*[0-9零〇一二三四五六七八九十百千万两兩\d０-９]+\s*'
      r'[章节節回卷话話集部篇]|序章|楔子|引子|尾声|尾聲|终章|終章|番外|后记|後記)',
    ).hasMatch(candidate);
  }
  return false;
}

final class X300NovelEpisodeComposer implements NovelEpisodeComposer {
  const X300NovelEpisodeComposer();

  static bool looksLikeStrongChapterPost(ThreadPost post) =>
      _looksLikeStrongChapterPost(post);

  static const X300PostAdapter _adapter = X300PostAdapter();
  static const X300NovelChapterResolver _resolver = X300NovelChapterResolver();
  static const ChapterContentSelector _selector = ChapterContentSelector();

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
    final int tidInt = int.tryParse(tid) ?? 0;
    final Uri pageUri = Uri.parse(
      'https://bbs.yamibo.com/forum.php?mod=viewthread&tid=$tid&mobile=2',
    );

    // 300X 判据：OP = 首楼，或作者名等于首楼作者。续楼同作者一并纳入。
    final String opName = post.author.trim();
    final List<ThreadPost> rawGroup = <ThreadPost>[
      post,
      ...sameAuthorContinuations.where(
        (ThreadPost p) =>
            p.pid != post.pid &&
            (p.author.trim() == opName || _looksLikeStrongChapterPost(p)),
      ),
    ];
    // 楼层顺序必须按原帖顺序（楼层号）排列；锚点楼不一定是最前面一页的
    // 第一楼，旧实现把锚点硬拼在队首会把目录顺序打乱。
    final List<ThreadPost> group = <ThreadPost>[];
    final Set<String> seenPids = <String>{};
    for (int i = 0; i < rawGroup.length; i++) {
      final ThreadPost p = rawGroup[i];
      if (seenPids.add(p.pid.trim())) {
        group.add(p);
      }
    }
    final List<int> positions = List<int>.generate(group.length, (i) => i);
    if (group.every((ThreadPost p) => p.number > 0)) {
      positions.sort((int a, int b) {
        final int byNumber = group[a].number.compareTo(group[b].number);
        return byNumber != 0 ? byNumber : a.compareTo(b);
      });
    }
    final List<ThreadPost> orderedGroup = <ThreadPost>[
      for (final int i in positions) group[i],
    ];

    // 首楼通常是楼主的话/简介/目录说明：已有元数据链路把它抽成作品简介，
    // 这里不再让它参与切章，避免目录里多出一个与简介/目录重复、点进去
    // 又没有正文的“章节”。仅当它是唯一可读帖（单帖小说）时才保留兜底。
    ThreadPost? openingPost;
    for (final ThreadPost p in orderedGroup) {
      if (p.isFirst || p.number == 1) {
        openingPost = p;
        break;
      }
    }
    List<ThreadPost> effectiveGroup = orderedGroup;
    if (openingPost != null && orderedGroup.length > 1) {
      final openingIndex = orderedGroup.indexWhere(
        (ThreadPost p) => p.pid.trim() == openingPost!.pid.trim(),
      );
      final nextPost = openingIndex >= 0 && openingIndex + 1 < orderedGroup.length
          ? orderedGroup[openingIndex + 1]
          : orderedGroup.firstWhere(
              (ThreadPost p) => p.pid.trim() != openingPost!.pid.trim(),
              orElse: () => openingPost!,
            );
      if (_looksLikeOpeningIntro(openingPost, nextPost: nextPost)) {
        final filtered = orderedGroup
            .where((ThreadPost p) => p.pid.trim() != openingPost!.pid.trim())
            .toList(growable: false);
        if (filtered.isNotEmpty) effectiveGroup = filtered;
      }
    }

    List<SourcePost> buildPosts(List<ThreadPost> source) => <SourcePost>[
      for (final ThreadPost p in source)
        _adapter.toSourcePost(
          post: p,
          tid: tidInt,
          page: authorFilteredPage,
          isOriginalPoster: true,
          retainSubstantiveQuotes: true,
          baseUri: pageUri,
        ),
    ];

    ForumThreadPage buildPage(List<SourcePost> sourcePosts) => ForumThreadPage(
      tid: tidInt,
      board: ForumBoard.literature,
      title: '',
      typeName: '',
      uri: pageUri,
      posts: sourcePosts,
      currentPage: authorFilteredPage,
      totalPages: 1,
    );

    var posts = buildPosts(effectiveGroup);
    if (posts.isEmpty) {
      return const <NovelEpisodeDraft>[];
    }
    var page = buildPage(posts);

    // 300X 切章：块序列切章优先（单帖多标题块），否则帖序列推章。
    var chapters = _resolver.resolveNovelChapters(
      typeName: '',
      page: page,
      posts: posts,
    );

    // 去掉首楼后若推不出章节（例如首楼其实是唯一正文、其余只是作者
    // 的谢谢/占楼层），回退到完整分组再解析。
    if (chapters.isEmpty && effectiveGroup != orderedGroup) {
      effectiveGroup = orderedGroup;
      posts = buildPosts(effectiveGroup);
      page = buildPage(posts);
      chapters = _resolver.resolveNovelChapters(
        typeName: '',
        page: page,
        posts: posts,
      );
    }

    // 兜底：单帖无多标题块、又不满足帖序列推章（需≥2可读帖）时，
    // 若正文有实质内容则按 300X 可读帖判据成一章。
    if (chapters.isEmpty) {
      final SourcePost anchor = posts.first;
      if (_isReadable(anchor)) {
        chapters = <Chapter>[
          Chapter(
            id: 'forum-post:$tid:${anchor.pid}',
            title: _titleFrom(
              post: effectiveGroup.first,
              override: titleOverride,
            ),
            sourceUri: pageUri,
            sourceTid: tidInt,
            sourcePid: anchor.pid,
            order: 1,
          ),
        ];
      }
    }
    if (chapters.isEmpty) {
      return const <NovelEpisodeDraft>[];
    }

    // 每章必须按章节自己的 pid 定位源楼：入库的 episodeId 与 sourcePid 用于
    // 目录去重和按需抓章。若误用锚点楼的 pid，同一锚点切出的所有章节会撞
    // 同一个 episodeId 互相覆盖（目录被最后一章刷屏），且按需抓取按 sourcePid
    // 会落到锚点/简介楼（文不对题）。
    final Map<String, ThreadPost> postByPid = <String, ThreadPost>{
      for (final ThreadPost p in orderedGroup)
        if (p.pid.trim().isNotEmpty) p.pid.trim(): p,
    };

    final List<NovelEpisodeDraft> drafts = <NovelEpisodeDraft>[];
    final Set<String> seenDraftIds = <String>{};
    final Set<String> seenContents = <String>{};
    for (int i = 0; i < chapters.length; i++) {
      final Chapter chapter = chapters[i];
      // 兜底：切章器偶尔会把“前言 / 作者的话 / 简介 / 目录说明”识别成
      // 第一个正文块并给出错误编号。多章作品里这类条目一律不进章节目录
      // （简介另由元数据链路展示）。
      if (chapters.length > 1 &&
          _looksLikeIntroChapterTitle(chapter.title)) {
        continue;
      }
      final List<PostContentBlock> blocks = _selector.select(page, chapter);
      if (blocks.isEmpty) {
        continue;
      }
      final draft = _toDraft(
        novelId: novelId,
        tid: tid,
        post: post,
        postByPid: postByPid,
        page: authorFilteredPage,
        orderIndex: orderIndexStart + drafts.length,
        chapter: chapter,
        blocks: blocks,
      );
      if (draft == null) {
        continue;
      }
      // 目录污染兜底：同一 episodeId，或不同 floor 却产出完全同名的正文，
      // 只保留最先出现的一章（空正文章已在 _toDraft 过滤）。
      final String body = draft.plainText.trim().replaceAll(RegExp(r'\s+'), '');
      final String sample = body.length <= 96 ? body : body.substring(0, 96);
      final String contentKey =
          '${draft.episodeTitle.trim()}|${body.length}|$sample';
      if (!seenDraftIds.add(draft.episodeId)) {
        continue;
      }
      if (!seenContents.add(contentKey)) {
        continue;
      }
      drafts.add(draft);
    }
    return drafts;
  }

  bool _looksLikeIntroChapterTitle(String rawTitle) {
    final title = rawTitle.trim();
    if (title.isEmpty) return false;
    if (RegExp(r'第\s*[0-9零〇一二三四五六七八九十百千万两兩\d０-９]+\s*[章节節回]')
        .hasMatch(title)) {
      return false;
    }
    return RegExp(
      r'^(前言|序言|序文|作者的话|作者的話|作者有话说|写在前面|寫在前面|'
      r'简介|簡介|文案|内容简介|內容簡介|作品简介|作品簡介|目录|目錄|索引|'
      r'说明|說明|公告|收录|收錄|阅读指南|閱讀指南|食用指南|免责声明|免責聲明)',
    ).hasMatch(title);
  }

  /// 判断首楼是不是“楼主的话/简介/目录说明”而非正文第一章。若首楼带
    /// 明确章节标题（第X章/序章/楔子/数字序号等），或篇幅很长又无简介/
    /// 目录特征，则视为正文保留；否则从章节目录中剔除（简介链路仍会用
    /// 首楼内容生成作品简介）。
  bool _looksLikeOpeningIntro(ThreadPost post, {ThreadPost? nextPost}) {
    String stripHtml(String raw) => raw
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'</(p|div|li)>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'<[^>]+>'), '')
        .replaceAll('&nbsp;', ' ')
        .replaceAll('&#160;', ' ')
        .replaceAll('\u3000', ' ')
        .trim();
    String firstLineOf(String text) {
      for (final line in text.split(RegExp(r'[\r\n]+'))) {
        final trimmed = line.trim();
        if (trimmed.isNotEmpty) return trimmed;
      }
      return '';
    }

    final text = stripHtml(post.message);
    if (text.isEmpty) return false;
    final firstLine = firstLineOf(text);
    final head = text.length <= 140 ? text : text.substring(0, 140);

    // 明确的前言/作者说明/简介/目录标题，即使篇幅很长也归入简介。
    final introTitle = RegExp(
      r'^[【\[（(<《「『\s]*(前言|序言|序文|作者的话|作者的話|作者有话说|写在前面|寫在前面|'
      r'简介|簡介|文案|内容简介|內容簡介|作品简介|作品簡介|目录|目錄|索引|'
      r'说明|說明|公告|收录|收錄|阅读指南|閱讀指南|食用指南|阅读须知|閱讀須知|注意事项|'
      r'搬运说明|搬運說明|汉化说明|漢化說明|翻译说明|翻譯說明|免责声明|免責聲明)',
    );
    if (introTitle.hasMatch(firstLine)) return true;

    // 真正以“第 N 章 / 序章 / 楔子 / 番外”开头的首楼是正文第一章，保留。
    final chapterHeading = RegExp(
      r'^[【\[（(<《「『\s]*(第\s*[0-9零〇一二三四五六七八九十百千万两兩\d０-９]+\s*'
      r'[章节節回卷话話集部篇]|序章|楔子|引子|序幕|尾声|尾聲|终章|終章|番外|后记|後記)',
    );
    if (chapterHeading.hasMatch(firstLine)) return false;

    // 首楼篇幅很短且没有章节标题：基本是楼主的话/占楼说明。
    if (text.length < 600) return true;

    final introKeywords = RegExp(
      r'目录|目錄|索引|简介|簡介|文案|作者的话|作者的話|说明|說明|公告|收录|收錄|'
      r'食用指南|阅读指南|閱讀指南|设定|設定|搬运|搬運|汉化|漢化|翻译|翻譯',
    );
    if (introKeywords.hasMatch(head)) return true;

    // 若下一楼明确从第二章/第2章开始，则首楼即便没有规范标题，
    // 也很可能是被排版成普通文字的第一章，不能误删。
    if (nextPost != null) {
      final nextFirst = firstLineOf(stripHtml(nextPost.message));
      final numbered = RegExp(
        r'第\s*([0-9零〇一二三四五六七八九十百千万两兩\d０-９]+)\s*[章节節回]',
      ).firstMatch(nextFirst);
      final nextNumber = numbered == null
          ? null
          : _chineseOrArabicNumber(numbered.group(1)!);
      if (nextNumber != null && nextNumber >= 2) return false;
      // 下一楼从“第一章”重新开始，首楼更像总目录/前言。
      if (nextNumber == 1) return true;
    }
    // 无章节标题的长首楼默认当正文保留，避免丢章。
    return false;
  }

  int? _chineseOrArabicNumber(String raw) {
    final ascii = raw.replaceAllMapped(
      RegExp(r'[０-９]'),
      (m) => String.fromCharCode(m.group(0)!.codeUnitAt(0) - 0xfee0),
    );
    final direct = int.tryParse(ascii);
    if (direct != null) return direct;
    const digits = <String, int>{
      '零': 0, '〇': 0, '一': 1, '二': 2, '两': 2, '兩': 2, '三': 3, '四': 4,
      '五': 5, '六': 6, '七': 7, '八': 8, '九': 9,
    };
    const units = <String, int>{'十': 10, '百': 100, '千': 1000, '万': 10000};
    var total = 0;
    var section = 0;
    var number = 0;
    for (var i = 0; i < ascii.length; i++) {
      final ch = ascii[i];
      if (digits.containsKey(ch)) {
        number = digits[ch]!;
      } else if (units.containsKey(ch)) {
        final unit = units[ch]!;
        if (unit == 10000) {
          section = (section + number) * unit;
          total += section;
          section = 0;
        } else {
          section += (number == 0 ? 1 : number) * unit;
        }
        number = 0;
      } else {
        return null;
      }
    }
    return total + section + number;
  }

  /// 300X 可读帖判据：正文≥600字，或≥80字且带章节标题。
  bool _isReadable(SourcePost post) {
    final String text = post.plainText.trim();
    return text.length >= 600 || text.length >= 80;
  }

  String _titleFrom({required ThreadPost post, String? override}) {
    final String value = (override ?? '').trim();
    if (value.isNotEmpty) {
      return value;
    }
    return '第${post.number}楼';
  }

  NovelEpisodeDraft? _toDraft({
    required String novelId,
    required String tid,
    required ThreadPost post,
    required Map<String, ThreadPost> postByPid,
    required int page,
    required int orderIndex,
    required Chapter chapter,
    required List<PostContentBlock> blocks,
  }) {
    final List<String> paragraphs = <String>[];
    final List<String> imageUrls = <String>[];
    final StringBuffer plain = StringBuffer();
    for (final PostContentBlock block in blocks) {
      if (block is PostTextBlock) {
        final String text = block.text.trim();
        if (text.isEmpty) {
          continue;
        }
        paragraphs.add(text);
        plain.write(text);
        plain.write('\n');
      } else if (block is PostImageBlock) {
        imageUrls.add(block.uri.toString());
      }
    }
    final String plainText = plain.toString().trim();
    if (plainText.isEmpty && imageUrls.isEmpty) {
      return null;
    }
    // 章节自己的源楼：按章节 sourcePid 定位，找不到时退回锚点楼。episodeId /
    // sourcePid / rawHtml 都指向这一楼，保证目录条目互不碰撞、按需抓取落到
    // 正确的章节楼。
    final ThreadPost chapterPost =
        postByPid[chapter.sourcePid?.toString() ?? ''] ?? post;
    // 块序列切章时 chapterPost.message 是整栋楼（可能装着整本书的全部章节），
    // 直接入库会让每一章点开都渲染整帖；这里只把该块范围的段落拼成本章 HTML。
    final String rawHtml = chapter.sourceStartBlock == null
        ? chapterPost.message
        : paragraphs.map(_escapeHtmlParagraph).join();
    // 按楼层换算真实线程页码（移动版每页 20 楼），供章末评论定位与图片
    // referer 使用；authorFilteredPage 只是作者流分页号，不是线程页码。
    final int threadPage = chapterPost.number > 0
        ? ((chapterPost.number - 1) ~/ 20) + 1
        : page;
    return NovelEpisodeDraft(
      episodeId:
          'x300:$tid:${chapterPost.pid}:${chapter.sourceStartBlock ?? -1}',
      novelId: novelId,
      sourceTid: tid,
      sourcePid: chapterPost.pid,
      sourcePage: threadPage,
      episodeTitle: chapter.title,
      orderIndex: orderIndex,
      datelineText: chapterPost.dateline,
      rawHtml: rawHtml,
      plainText: plainText,
      paragraphs: paragraphs,
      imageUrls: imageUrls,
    );
  }

  static String _escapeHtmlParagraph(String text) {
    final escaped = text
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;');
    return '<p>$escaped</p>';
  }
}
