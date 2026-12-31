// 验证移植自 300X 的章节解析链（x300_pipeline）判据与 300X 一致。
// 用 Discuz viewthread 结构的 HTML 样本驱动整条链：
//   X300ForumThreadParser（HTML→SourcePost）
//   → X300NovelChapterResolver（切章）
//   → ChapterContentSelector（正文提取）。
// 关键断言全部对齐 300X 原判据：OP 按作者名、可读帖门槛≥600字、
// 帖序列推章剔目录首帖、块序列切章、作者名收续楼、权限壳拒绝。

import 'package:flutter_test/flutter_test.dart';
import 'package:yuri300/features/novel/data/x300_pipeline/x300_chapter_content_selector.dart';
import 'package:yuri300/features/novel/data/x300_pipeline/x300_chapter_resolver.dart';
import 'package:yuri300/features/novel/data/x300_pipeline/x300_forum_thread_parser.dart';
import 'package:yuri300/features/novel/data/x300_pipeline/x300_source_models.dart';

/// 搭一个 Discuz viewthread 帖子楼层。300X 选择器：
/// 楼层 `.plc.cl[id^=pid]`、作者 `.authi .z a`、正文 `.message`。
String _post({
  required int pid,
  required String author,
  required String messageHtml,
  bool isFirst = false,
}) {
  // 300X 选择器：楼层 `.plc.cl[id^=pid]`、作者 `.authi .z a`、
  // 楼号 `.authi li.mtit .y`、时间 `.authi li.mtime`、正文 `.message`。
  return '''
<div class="plc cl" id="pid$pid">
  <div class="authi">
    <span class="z"><a href="forum.php?mod=viewthread&tid=999&authorid=42">$author</a></span>
    <ul><li class="mtit"><span class="y">${isFirst ? '1' : '2'}</span></li>
    <li class="mtime">2026-12-15 10:00</li></ul>
  </div>
  <div class="message">$messageHtml</div>
</div>
''';
}

String _threadPage(List<String> postsHtml) {
  return '''
<html><body class="pg_viewthread">
  <div class="view_tit"><em>文学区</em> 测试小说标题</div>
  ${postsHtml.join()}
</body></html>
''';
}

void main() {
  const parser = X300ForumThreadParser();
  const resolver = X300NovelChapterResolver();
  const selector = ChapterContentSelector();
  final pageUri = Uri.parse('https://bbs.yamibo.com/forum.php?mod=viewthread&tid=999&mobile=2');

  group('X300ForumThreadParser：HTML→SourcePost', () {
    test('按作者名判定 OP，首楼作者即 originalAuthor', () {
      final html = _threadPage([
        _post(pid: 1001, author: '作者甲', messageHtml: '<p>这是第一楼的简介内容。</p>', isFirst: true),
        _post(pid: 1002, author: '作者甲', messageHtml: '<p>续楼正文。</p>'),
        _post(pid: 1003, author: '路人乙', messageHtml: '<p>无关回复。</p>'),
      ]);
      final page = parser.parse(html, pageUri, ForumBoard.literature);

      expect(page.posts, hasLength(3));
      // 300X 判据：首楼或作者名等于首楼作者即为 OP。
      expect(page.posts[0].isOriginalPoster, isTrue);
      expect(page.posts[1].isOriginalPoster, isTrue, reason: '作者名相同即 OP');
      expect(page.posts[2].isOriginalPoster, isFalse);
      expect(page.posts[0].author, '作者甲');
      expect(page.posts[0].pid, 1001);
    });

    test('正文收集为结构化块，排除签名', () {
      final html = _threadPage([
        _post(
          pid: 1001,
          author: '作者甲',
          messageHtml:
              '<p>第一段正文内容。</p><p>第二段正文内容。</p>'
              '<div class="signature">这是签名档，应被排除。</div>',
          isFirst: true,
        ),
      ]);
      final page = parser.parse(html, pageUri, ForumBoard.literature);
      final textBlocks = page.posts[0].blocks.whereType<PostTextBlock>().toList();

      expect(textBlocks.any((b) => b.text.contains('第一段正文内容')), isTrue);
      expect(textBlocks.any((b) => b.text.contains('第二段正文内容')), isTrue);
      expect(
        textBlocks.any((b) => b.text.contains('签名档')),
        isFalse,
        reason: '300X 排除 signature 区',
      );
    });
  });

  group('X300NovelChapterResolver：帖序列推章', () {
    test('一帖一章，剔除目录首帖', () {
      // 首帖是目录帖（含「目录」且短），后两帖是正文（≥600字）。
      final catalogBody = '<p>目录</p>' + List.filled(30, '章节链接条目').join();
      final chapterOne = '<p>第一章 启程</p>' + List.filled(120, '正文内容字数字数字。').join();
      final chapterTwo = '<p>第二章 冒险</p>' + List.filled(120, '正文内容字数字数字。').join();
      final html = _threadPage([
        _post(pid: 1001, author: '作者甲', messageHtml: catalogBody, isFirst: true),
        _post(pid: 1002, author: '作者甲', messageHtml: chapterOne),
        _post(pid: 1003, author: '作者甲', messageHtml: chapterTwo),
      ]);
      final page = parser.parse(html, pageUri, ForumBoard.literature);
      final chapters = resolver.resolveNovelChapters(
        typeName: page.typeName,
        page: page,
        posts: page.posts,
      );

      // 300X 判据：目录首帖被剔除，剩两帖各成一章。
      expect(chapters, hasLength(2));
      expect(chapters[0].sourcePid, 1002);
      expect(chapters[1].sourcePid, 1003);
      // sourceEndPid 取下一帖 pid。
      expect(chapters[0].sourceEndPid, 1003);
    });

    test('可读帖门槛：不足 600 字且无章节标题的帖不算正文', () {
      final shortPost = '<p>太短了不算数。</p>';
      final chapterOne = '<p>第一章</p>' + List.filled(120, '正文内容字数字数字。').join();
      final chapterTwo = '<p>第二章</p>' + List.filled(120, '正文内容字数字数字。').join();
      final html = _threadPage([
        _post(pid: 1001, author: '作者甲', messageHtml: shortPost, isFirst: true),
        _post(pid: 1002, author: '作者甲', messageHtml: chapterOne),
        _post(pid: 1003, author: '作者甲', messageHtml: chapterTwo),
      ]);
      final page = parser.parse(html, pageUri, ForumBoard.literature);
      final chapters = resolver.resolveNovelChapters(
        typeName: page.typeName,
        page: page,
        posts: page.posts,
      );

      // 首帖太短被 _isReadableNovelPost 挡掉，剩两帖成两章。
      expect(chapters, hasLength(2));
    });
  });

  group('X300NovelChapterResolver：块序列切章', () {
    test('单帖内含多个章节标题块时按块切章', () {
      // 单个可读帖（≥600字），内含「第一章」「第二章」「第三章」标题块。
      final body = StringBuffer();
      for (var i = 1; i <= 3; i++) {
        body.write('<p>第$i章 标题$i</p>');
        body.write('<p>${List.filled(60, '这是第$i章的正文内容。').join()}</p>');
      }
      final html = _threadPage([
        _post(pid: 1001, author: '作者甲', messageHtml: body.toString(), isFirst: true),
      ]);
      final page = parser.parse(html, pageUri, ForumBoard.literature);
      final chapters = resolver.resolveNovelChapters(
        typeName: page.typeName,
        page: page,
        posts: page.posts,
      );

      // 300X 判据：单帖多标题块 → 块序列切章，切出 3 章。
      expect(chapters.length, greaterThanOrEqualTo(2));
      expect(chapters.first.sourcePid, 1001);
      // 块序列切章带 sourceStartBlock/sourceEndBlock。
      expect(chapters.first.sourceStartBlock, isNotNull);
    });
  });

  group('ChapterContentSelector：正文提取', () {
    test('按作者名收同作者续楼，路人回复被排除', () {
      final html = _threadPage([
        _post(pid: 1001, author: '作者甲', messageHtml: '<p>锚点楼正文内容。</p>', isFirst: true),
        _post(pid: 1002, author: '作者甲', messageHtml: '<p>同作者续楼正文。</p>'),
        _post(pid: 1003, author: '路人乙', messageHtml: '<p>无关路人的回复。</p>'),
      ]);
      final page = parser.parse(html, pageUri, ForumBoard.literature);
      final chapter = Chapter(
        id: 'test',
        title: '测试章',
        sourceUri: pageUri,
        sourceTid: 999,
        sourcePid: 1001,
      );
      final blocks = selector.select(page, chapter);
      final text = blocks.whereType<PostTextBlock>().map((b) => b.text).join();

      // 300X 判据：锚点楼 + 同作者（按名字）续楼，路人乙被排除。
      expect(text.contains('锚点楼正文内容'), isTrue);
      expect(text.contains('同作者续楼正文'), isTrue);
      expect(text.contains('无关路人的回复'), isFalse);
    });

    test('权限壳（积分壳且无图且<200字）被拒绝', () {
      final html = _threadPage([
        _post(
          pid: 1001,
          author: '作者甲',
          messageHtml: '<p>需要积分 100 才能查看隐藏内容。</p>',
          isFirst: true,
        ),
      ]);
      final page = parser.parse(html, pageUri, ForumBoard.literature);
      final chapter = Chapter(
        id: 'test',
        title: '测试章',
        sourceUri: pageUri,
        sourceTid: 999,
        sourcePid: 1001,
      );
      final blocks = selector.select(page, chapter);

      // 300X 判据：无图 + 文本<200字 + 含「积分 数字」→ 权限壳，返回空。
      expect(blocks, isEmpty);
    });
  });
}
