// 验证 X300NovelEpisodeComposer 适配链：yuri300 ThreadPost 进 → 300X 解析链
// （X300PostAdapter → X300NovelChapterResolver → ChapterContentSelector）→
// NovelEpisodeDraft 出。断言对齐 300X 判据：OP 按作者名、可读帖门槛、
// 实质引用保留、权限壳拒绝、块序列切章。

import 'package:flutter_test/flutter_test.dart';
import 'package:yuri300/features/novel/data/x300_pipeline/x300_novel_episode_composer.dart';
import 'package:yamibo_forum_client/yamibo_forum_client_contracts.dart';

ThreadPost _post({
  required String pid,
  required String author,
  required String message,
  int number = 1,
  bool isFirst = false,
}) {
  return ThreadPost(
    pid: pid,
    author: author,
    authorId: 'uid-$pid',
    message: message,
    number: number,
    isFirst: isFirst,
    dateline: '2026-12-15 10:00',
  );
}

void main() {
  const composer = X300NovelEpisodeComposer();

  test('单帖正文成一章：ThreadPost → NovelEpisodeDraft', () {
    final body = '<p>第一章 启程</p>' + List.filled(120, '正文内容字数字数字。').join();
    final post = _post(
      pid: '1001',
      author: '作者甲',
      message: body,
      isFirst: true,
    );

    final drafts = composer.compose(
      novelId: 'novel-1',
      tid: '999',
      publisherId: 'uid-1001',
      post: post,
      authorFilteredPage: 1,
      orderIndexStart: 0,
    );

    expect(drafts, isNotEmpty);
    final draft = drafts.first;
    expect(draft.novelId, 'novel-1');
    expect(draft.sourceTid, '999');
    expect(draft.sourcePid, '1001');
    expect(draft.plainText, contains('正文内容'));
    expect(draft.episodeTitle, isNotEmpty);
  });

  test('单帖多章节标题块：块序列切章切出多章', () {
    final body = StringBuffer();
    for (var i = 1; i <= 3; i++) {
      body.write('<p>第$i章 标题$i</p>');
      body.write('<p>${List.filled(60, '这是第$i章的正文内容。').join()}</p>');
    }
    final post = _post(
      pid: '1001',
      author: '作者甲',
      message: body.toString(),
      isFirst: true,
    );

    final drafts = composer.compose(
      novelId: 'novel-1',
      tid: '999',
      publisherId: 'uid-1001',
      post: post,
      authorFilteredPage: 1,
      orderIndexStart: 0,
    );

    // 300X 判据：单帖多标题块 → 块序列切章，切出多章。
    expect(drafts.length, greaterThanOrEqualTo(2));
    // orderIndex 递增。
    expect(drafts[1].orderIndex, greaterThan(drafts[0].orderIndex));
  });

  test('权限壳（积分壳且无图且<200字）被拒绝', () {
    final post = _post(
      pid: '1001',
      author: '作者甲',
      message: '<p>需要积分 100 才能查看隐藏内容。</p>',
      isFirst: true,
    );

    final drafts = composer.compose(
      novelId: 'novel-1',
      tid: '999',
      publisherId: 'uid-1001',
      post: post,
      authorFilteredPage: 1,
      orderIndexStart: 0,
    );

    // 300X 判据：权限壳返回空。
    expect(drafts, isEmpty);
  });

  test('正文带图片：imageUrls 被收集', () {
    final body =
        '<p>第一章 插图章</p>'
        '<p>${List.filled(80, '正文内容字数字数字。').join()}</p>'
        '<p><img src="https://bbs.yamibo.com/data/attachment/forum/2026-cover.jpg" width="800" height="600" alt="封面"></p>';
    final post = _post(
      pid: '1001',
      author: '作者甲',
      message: body,
      isFirst: true,
    );

    final drafts = composer.compose(
      novelId: 'novel-1',
      tid: '999',
      publisherId: 'uid-1001',
      post: post,
      authorFilteredPage: 1,
      orderIndexStart: 0,
    );

    expect(drafts, isNotEmpty);
    expect(drafts.first.imageUrls, isNotEmpty);
    expect(drafts.first.imageUrls.first, contains('cover.jpg'));
  });

  test('同作者续楼合并：续楼正文并入章节', () {
    final main = _post(
      pid: '1001',
      author: '作者甲',
      message: '<p>第一章</p>' + List.filled(100, '主楼正文内容字数字。').join(),
      isFirst: true,
    );
    final cont = _post(
      pid: '1002',
      author: '作者甲',
      message: '<p>续楼正文内容。</p>',
      number: 2,
    );

    final drafts = composer.compose(
      novelId: 'novel-1',
      tid: '999',
      publisherId: 'uid-1001',
      post: main,
      sameAuthorContinuations: [cont],
      authorFilteredPage: 1,
      orderIndexStart: 0,
    );

    expect(drafts, isNotEmpty);
    // 续楼同作者，正文应被并入（300X 按作者名收续楼）。
    expect(drafts.first.plainText, contains('主楼正文'));
  });

  test('帖序列切章：多帖一帖一章，episodeId/sourcePid 各归其楼（目录污染回归）', () {
    // 同作者 3 个可读帖（各≥600字）→ 帖序列切章切出 3 章。回归保护：每章的
    // episodeId/sourcePid 必须指向章节自己的源楼，不能用锚点楼的 pid——否则
    // 同一锚点切出的所有章节会撞同一个 episodeId 互相覆盖，目录被最后一章刷屏，
    // 且按需抓取按 sourcePid 会落到锚点/简介楼（文不对题）。
    final post1 = _post(
      pid: '2001',
      author: '作者甲',
      message: '<p>第一章</p>' + List.filled(100, '第一章正文内容字数字。').join(),
      isFirst: true,
      number: 1,
    );
    final post2 = _post(
      pid: '2002',
      author: '作者甲',
      message: '<p>第二章</p>' + List.filled(100, '第二章正文内容字数字。').join(),
      number: 2,
    );
    final post3 = _post(
      pid: '2003',
      author: '作者甲',
      message: '<p>第三章</p>' + List.filled(100, '第三章正文内容字数字。').join(),
      number: 3,
    );

    final drafts = composer.compose(
      novelId: 'novel-1',
      tid: '999',
      publisherId: 'uid-2001',
      post: post1,
      sameAuthorContinuations: <ThreadPost>[post1, post2, post3],
      authorFilteredPage: 1,
      orderIndexStart: 0,
    );

    // 帖序列切章：3 个可读帖 → 3 章。
    expect(drafts.length, 3);
    // 每章 sourcePid 指向自己的楼，互不重复（目录未被污染）。
    final Set<String?> sourcePids = drafts.map((d) => d.sourcePid).toSet();
    expect(sourcePids, containsAll(<String>{'2001', '2002', '2003'}));
    expect(sourcePids.length, 3);
    // episodeId 互不相同（入 staging 表不会互相覆盖）。
    final Set<String> episodeIds = drafts.map((d) => d.episodeId).toSet();
    expect(episodeIds.length, 3);
    // 每章正文对应自己的楼，而不是锚点/简介楼。
    expect(
      drafts.firstWhere((d) => d.sourcePid == '2002').plainText,
      contains('第二章正文'),
    );
    expect(
      drafts.firstWhere((d) => d.sourcePid == '2003').plainText,
      contains('第三章正文'),
    );
  });

  test('块序列切章：单帖多章 episodeId 靠 blockIndex 互异（目录污染回归·块序列）', () {
    // 单帖含 3 个章节标题块 → 块序列切章切出多章。回归保护：块序列下所有章的
    // sourcePid 同为该单帖，但 episodeId 必须靠 sourceStartBlock 互不相同——
    // 否则同一帖切出的多章会撞同一个 episodeId 互相覆盖（目录污染）。这条与
    // 上一条「帖序列」回归一起，覆盖两种切章结构的普适性。
    final body = StringBuffer();
    for (var i = 1; i <= 3; i++) {
      body.write('<p>第$i章 标题$i</p>');
      body.write('<p>${List.filled(60, '这是第$i章的正文内容。').join()}</p>');
    }
    final post = _post(
      pid: '3001',
      author: '作者甲',
      message: body.toString(),
      isFirst: true,
    );

    final drafts = composer.compose(
      novelId: 'novel-1',
      tid: '999',
      publisherId: 'uid-3001',
      post: post,
      authorFilteredPage: 1,
      orderIndexStart: 0,
    );

    expect(drafts.length, greaterThanOrEqualTo(2));
    // 块序列：所有章 sourcePid 同为单帖 3001，但 episodeId 互不相同。
    expect(drafts.every((d) => d.sourcePid == '3001'), isTrue);
    final Set<String> episodeIds = drafts.map((d) => d.episodeId).toSet();
    expect(episodeIds.length, drafts.length);
    // 每章正文对应自己的块，而不是整帖混在一起。
    expect(
      drafts.firstWhere((d) => d.plainText.contains('这是第2章的正文')).sourcePid,
      '3001',
    );
  });
}
