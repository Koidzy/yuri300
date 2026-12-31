// 移植自 300X-1.0.11 lib/features/library/data/chapter_resolver.dart 的
// 小说章节解析核心：块序列切章（_chaptersFromSingleNovelPost）与帖序列推章
// （_chaptersFromNovelPosts），及全部标题识别辅助方法。原样保留 300X 判据：
// 可读帖门槛（≥600字，或≥80字带章节标题）、章节标题正则、目录排除、内容
// 实质性评分。仅把包名 x300 改写为 yuri300 内相对路径；原方法签名里的 Work
// 参数收窄为 typeName 字符串，避免拖入整个 Work 模型。

import 'x300_forum_parse_utils.dart';
import 'x300_source_models.dart';

/// 300X 小说章节解析器。输入一页帖子流，输出按 300X 判据切出的章节列表。
class X300NovelChapterResolver {
  const X300NovelChapterResolver();

  /// 300X 入口对应物：先试块序列切章（单帖多章），再试帖序列推章（一帖一章）。
  /// [typeName] 是作品类型名，300X 用它排除「其它/公告/讨论」等非作品分区。
  List<Chapter> resolveNovelChapters({
    required String typeName,
    required ForumThreadPage page,
    required List<SourcePost> posts,
  }) {
    final List<Chapter> blockChapters = _chaptersFromSingleNovelPost(
      typeName,
      page,
      posts,
    );
    if (blockChapters.isNotEmpty) {
      return blockChapters;
    }
    return _chaptersFromNovelPosts(typeName, page, posts);
  }

  List<Chapter> _chaptersFromSingleNovelPost(
    String typeName,
    ForumThreadPage page,
    List<SourcePost> posts,
  ) {
    if (_isNonWorkNovelType(typeName)) {
      return const <Chapter>[];
    }
    final List<SourcePost> readable = posts
        .where(_isReadableNovelPost)
        .toList(growable: false);
    if (readable.length != 1) {
      return const <Chapter>[];
    }

    final SourcePost post = readable.single;
    final List<_NovelBlockHeading> rawHeadings = <_NovelBlockHeading>[];
    for (int index = 0; index < post.blocks.length; index++) {
      final PostContentBlock block = post.blocks[index];
      if (block is! PostTextBlock) {
        continue;
      }
      final _NovelBlockHeading? heading = _novelBlockHeading(block, index);
      if (heading != null) {
        rawHeadings.add(heading);
      }
    }
    if (rawHeadings.length < 2) {
      return const <Chapter>[];
    }
    // 裸数字标题（"1 xxx / 2 xxx"）判据极宽，普通正文里的编号列表、楼层
    // 回复、数据清单都会命中，曾把单帖切出 8064 个假章节并撑爆落库内存。
    // 只有数字严格连续递增（1,2,3… 或重复编号但单调）时才视为章节标题。
    final List<_NovelBlockHeading> headings = _filterSequentialSectionHeadings(
      rawHeadings,
    );
    if (headings.length < 2) {
      return const <Chapter>[];
    }

    final Set<int> excluded = _directoryHeadingIndexes(headings, post.blocks);
    // 不再按标题 identity 只保留最后一次出现：多卷本里每卷都可能重新从
    // “第1章”编号，按 identity 去重会把前面整卷/整章的目录吃掉。真正的
    // 目录重复块由 _directoryHeadingIndexes 与 composer 的内容指纹处理。
    List<_NovelBlockHeading> selected = <_NovelBlockHeading>[
      for (int index = 0; index < headings.length; index++)
        if (!excluded.contains(index)) headings[index],
    ];
    selected = <_NovelBlockHeading>[
      for (int index = 0; index < selected.length; index++)
        if (_novelBlockRangeHasSubstance(
          post.blocks,
          selected[index].blockIndex,
          index + 1 < selected.length
              ? selected[index + 1].blockIndex
              : post.blocks.length,
        ))
          selected[index],
    ];
    if (selected.length > 3000) {
      selected = selected.sublist(0, 3000);
    }
    if (selected.length < 2) {
      return const <Chapter>[];
    }

    return <Chapter>[
      for (int index = 0; index < selected.length; index++)
        Chapter(
          id:
              'forum-post:${page.tid}:${post.pid}:block:'
              '${selected[index].blockIndex}',
          title: _shortTitle(selected[index].title),
          sourceUri: page.uri,
          sourceTid: page.tid,
          sourcePid: post.pid,
          sourceStartBlock: selected[index].blockIndex,
          sourceEndBlock: index + 1 < selected.length
              ? selected[index + 1].blockIndex
              : post.blocks.length,
          order: (index + 1).toDouble(),
        ),
    ];
  }

  _NovelBlockHeading? _novelBlockHeading(PostTextBlock block, int blockIndex) {
    String candidate = block.text
        .split(RegExp(r'[\r\n]+'))
        .map(normalizeForumText)
        .map((String value) => value.trim())
        .firstWhere((String value) => value.isNotEmpty, orElse: () => '');
    if (candidate.isEmpty || candidate.length > 100) {
      return null;
    }
    final Match? quoted = RegExp(
      r'^[《【「『]\s*(.*?)\s*[》】」』]$',
    ).firstMatch(candidate);
    candidate = quoted?.group(1)?.trim() ?? candidate;

    final Match? numbered = RegExp(
      r'^(?:第\s*)?([零〇一二三四五六七八九十百两兩\d０-９]+)\s*'
      r'(章|话|話|回|节|節)(?:\s+|[:：、.．-]|$)',
    ).firstMatch(candidate);
    if (numbered != null) {
      return _NovelBlockHeading(
        blockIndex: blockIndex,
        title: candidate,
        identity: 'numbered:${_normalizedHeadingNumber(numbered.group(1)!)}',
      );
    }

    final Match? bareNumber = RegExp(
      r'^([\d０-９]{1,3})(?:\s+|[、.．]\s*)\S',
    ).firstMatch(candidate);
    if (bareNumber != null) {
      return _NovelBlockHeading(
        blockIndex: blockIndex,
        title: candidate,
        identity: 'section:${_normalizedHeadingNumber(bareNumber.group(1)!)}',
      );
    }

    final Match? special = RegExp(
      r'^(序章|终章|終章|尾声|尾聲|后记|後記|'
      r'幕间|幕間|间章|間章|番外(?:篇)?)'
      r'\s*([零〇一二三四五六七八九十百两兩\d０-９]*)',
    ).firstMatch(candidate);
    if (special == null) {
      return null;
    }
    final String marker = special.group(1)!;
    final String number = special.group(2)!.isEmpty
        ? ''
        : _normalizedHeadingNumber(special.group(2)!);
    return _NovelBlockHeading(
      blockIndex: blockIndex,
      title: candidate,
      identity: 'special:$marker:$number',
    );
  }

  Set<int> _directoryHeadingIndexes(
    List<_NovelBlockHeading> headings,
    List<PostContentBlock> blocks,
  ) {
    final Set<int> excluded = <int>{};
    int start = 0;
    while (start < headings.length) {
      int end = start + 1;
      while (end < headings.length &&
          headings[end].blockIndex == headings[end - 1].blockIndex + 1) {
        end++;
      }
      if (end - start >= 3) {
        final Map<String, int> seen = <String, int>{};
        int? firstRepeat;
        for (int index = start; index < end; index++) {
          if (seen.containsKey(headings[index].identity)) {
            firstRepeat = index;
            break;
          }
          seen[headings[index].identity] = index;
        }
        if (firstRepeat != null) {
          excluded.addAll(<int>[
            for (int index = start; index < firstRepeat; index++) index,
          ]);
        } else if (_hasContentsMarkerBefore(
          blocks,
          headings[start].blockIndex,
        )) {
          excluded.addAll(<int>[
            for (int index = start; index < end; index++) index,
          ]);
        }
      }
      start = end;
    }
    return excluded;
  }

  bool _hasContentsMarkerBefore(List<PostContentBlock> blocks, int blockIndex) {
    final int first = blockIndex > 3 ? blockIndex - 3 : 0;
    for (int index = first; index < blockIndex; index++) {
      final PostContentBlock block = blocks[index];
      if (block is PostTextBlock &&
          RegExp(
            r'^(?:contents|目录|目錄)$',
            caseSensitive: false,
          ).hasMatch(normalizeForumText(block.text).trim())) {
        return true;
      }
    }
    return false;
  }

  bool _novelBlockRangeHasSubstance(
    List<PostContentBlock> blocks,
    int start,
    int end,
  ) {
    int score = 0;
    for (int index = start; index < end; index++) {
      final PostContentBlock block = blocks[index];
      if (block is PostTextBlock) {
        score += normalizeForumText(
          block.text,
        ).replaceAll(RegExp(r'\s+'), '').length;
      } else if (block is PostImageBlock) {
        score += 200;
      }
      if (score >= 80) {
        return true;
      }
    }
    return false;
  }

  /// 校验裸数字章节标题的连续性：只保留从 1（或 2/3 以内的起始号）开始、
  /// 逐项 +1（允许重复编号）的 `section:` 标题；一旦出现跳号/乱序就全部
  /// 丢弃，退回显式「第 N 章」/特殊章标题。普通文本里的随机编号列表几乎
  /// 不可能满足该条件，从源头杜绝单帖指数级假章节。
  List<_NovelBlockHeading> _filterSequentialSectionHeadings(
    List<_NovelBlockHeading> headings,
  ) {
    final List<_NovelBlockHeading> sections = headings
        .where((_NovelBlockHeading h) => h.identity.startsWith('section:'))
        .toList(growable: false);
    if (sections.isEmpty) return headings;

    // 逐项容错而不是“一处跳号全部丢弃”：允许同一编号重复、允许小幅
    // 前进（缺章/缺号不超过 3），也允许多卷重新从 1 开始编号；只剔除
    // 明显回退或乱序的孤立数字标题。这样既不会因为缺了某一章就把整本
    // 小说的目录全部清空，也不会把普通正文里的随机数字列表全当章节。
    final List<_NovelBlockHeading> accepted = <_NovelBlockHeading>[];
    int? previous;
    var sectionRun = 0;
    for (final _NovelBlockHeading heading in headings) {
      if (!heading.identity.startsWith('section:')) {
        accepted.add(heading);
        continue;
      }
      final int? number = int.tryParse(
        heading.identity.substring('section:'.length),
      );
      if (number == null || number <= 0) continue;
      if (previous == null) {
        // 允许从 1/2/3 开始（有的书从序章或第 0 回起）；
        // 更大的起始号仍是可疑正文编号列表，先跳过，等真正的 1 出现。
        if (number <= 3) {
          accepted.add(heading);
          previous = number;
          sectionRun = 1;
        }
        continue;
      }
      if (number == previous || (number > previous && number <= previous + 3)) {
        accepted.add(heading);
        previous = number;
        sectionRun++;
        continue;
      }
      if (number == 1 && sectionRun >= 3) {
        // 多卷本从 1 重新编号。
        accepted.add(heading);
        previous = 1;
        sectionRun = 1;
      }
      // 其余孤立回退编号直接忽略，不牵连其它已识别章节。
    }
    final acceptedSections = accepted
        .where((_NovelBlockHeading h) => h.identity.startsWith('section:'))
        .length;
    if (acceptedSections < 2) {
      return headings
          .where((_NovelBlockHeading h) => !h.identity.startsWith('section:'))
          .toList(growable: false);
    }
    return accepted;
  }

  String _normalizedHeadingNumber(String value) {
    final String ascii = value.replaceAllMapped(
      RegExp(r'[０-９]'),
      (Match match) =>
          String.fromCharCode(match.group(0)!.codeUnitAt(0) - 0xfee0),
    );
    final int? numeric = int.tryParse(ascii);
    return numeric?.toString() ?? ascii;
  }

  List<Chapter> _chaptersFromNovelPosts(
    String typeName,
    ForumThreadPage page,
    List<SourcePost> posts,
  ) {
    if (_isNonWorkNovelType(typeName)) {
      return const <Chapter>[];
    }
    final List<SourcePost> readable = posts
        .where(_isReadableNovelPost)
        .toList(growable: true);
    if (readable.length < 2) {
      return const <Chapter>[];
    }
    final SourcePost first = readable.first;
    if (RegExp(r'(目录|目錄|索引)').hasMatch(first.plainText) &&
        first.plainText.length < 800) {
      readable.removeAt(0);
    }
    if (readable.length < 2) {
      return const <Chapter>[];
    }

    final List<Chapter> result = <Chapter>[];
    final Map<int, int?> nextPostPid = <int, int?>{
      for (int index = 0; index < posts.length; index++)
        posts[index].pid: index + 1 < posts.length
            ? posts[index + 1].pid
            : null,
    };
    final Set<String> seenFingerprints = <String>{};
    for (int index = 0; index < readable.length; index++) {
      final SourcePost post = readable[index];
      final String title = _novelPostTitle(post, index);
      // 同一章被复制/引用多次会出现同名同文重复楼（目录被拉长、点进去
      // 内容还一样）；用标题 + 正文前 80 字作为指纹去重。
      final String body = post.plainText.trim().replaceAll(RegExp(r'\s+'), '');
      final String sample = body.length <= 80 ? body : body.substring(0, 80);
      if (!seenFingerprints.add('$title|${body.length}|$sample')) {
        continue;
      }
      result.add(
        Chapter(
          id: 'forum-post:${page.tid}:${post.pid}',
          title: title,
          sourceUri: page.uri,
          sourceTid: page.tid,
          sourcePid: post.pid,
          sourceEndPid: nextPostPid[post.pid],
          order: (result.length + 1).toDouble(),
        ),
      );
    }
    return result;
  }

  bool _isNonWorkNovelType(String value) {
    return RegExp(
      r'(其它|其他|公告|推荐|推薦|讨论|討論|求助|资料|資料|综合|綜合)',
    ).hasMatch(normalizeForumText(value));
  }

  bool _isReadableNovelPost(SourcePost post) {
    final String text = post.plainText.trim();
    return text.length >= 600 ||
        text.length >= 80 && _novelHeading(post) != null;
  }

  String _novelPostTitle(SourcePost post, int index) {
    return _novelHeading(post) ?? _postTitle(post, index, LibraryKind.novel);
  }

  String? _novelHeading(SourcePost post) {
    for (final PostTextBlock block in post.blocks.whereType<PostTextBlock>()) {
      for (final String line in block.text.split(RegExp(r'[\r\n]+'))) {
        String candidate = normalizeForumText(line).trim();
        if (candidate.isEmpty || candidate.length > 80) {
          continue;
        }
        final Match? quoted = RegExp(
          r'^[《【「『]\s*(.*?)\s*[》】」』]$',
        ).firstMatch(candidate);
        candidate = quoted?.group(1)?.trim() ?? candidate;
        if (RegExp(
          r'^(?:(?:第\s*)?[零〇一二三四五六七八九十百两兩\d０-９]+\s*(?:章|话|話|回|节|節)(?:\s|$)|[零〇一二三四五六七八九十百两兩\d０-９]{1,4}[、.．]\s*\S|(?:序章|终章|終章|尾声|尾聲|后记|後記|幕间|幕間|间章|間章|番外)(?:\s|$))',
        ).hasMatch(candidate)) {
          return _shortTitle(candidate);
        }
      }
    }
    return null;
  }

  String _postTitle(SourcePost? post, int index, LibraryKind kind) {
    if (post != null) {
      final List<PostTextBlock> blocks = post.blocks
          .whereType<PostTextBlock>()
          .toList(growable: false);
      for (final PostTextBlock block in blocks) {
        if (block.heading) {
          return _shortTitle(block.text);
        }
      }
      if (blocks.isNotEmpty) {
        return _shortTitle(blocks.first.text);
      }
    }
    final String unit = kind == LibraryKind.comic ? '话' : '章';
    return '第${index + 1}$unit';
  }

  String _shortTitle(String value) {
    final String normalized = normalizeForumText(value);
    final Match? quoted = RegExp(
      r'^[『《【「]([^』》】」]{1,40})[』》】」]',
    ).firstMatch(normalized);
    if (quoted != null) {
      return quoted.group(1)!;
    }
    final Match? sentence = RegExp(
      r'^(.{1,40}?)(?:[。！？]|$)',
    ).firstMatch(normalized);
    final String title = sentence?.group(1)?.trim() ?? normalized;
    return title.length <= 40 ? title : '${title.substring(0, 40)}…';
  }
}

class _NovelBlockHeading {
  const _NovelBlockHeading({
    required this.blockIndex,
    required this.title,
    required this.identity,
  });

  final int blockIndex;
  final String title;
  final String identity;
}
