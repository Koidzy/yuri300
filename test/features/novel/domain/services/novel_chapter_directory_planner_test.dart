import 'package:flutter_test/flutter_test.dart';
import 'package:yuri300/features/novel/domain/services/novel_chapter_directory_planner.dart';

void main() {
  const planner = NovelChapterDirectoryPlanner();

  test('collects external chapter links from the first post', () {
    const html =
        '<p>目录</p>'
        '<a href="forum.php?mod=viewthread&tid=201">第1章 起风</a><br>'
        '<a href="thread-202-1-1.html">第2章 落雨</a><br>'
        '<a href="forum.php?mod=viewthread&tid=203&page=1">第3章 听雪</a><br>'
        '<a href="forum.php?mod=viewthread&tid=204">相关作品推荐</a>';

    final plan = planner.plan(tid: '100', firstPostHtml: html);

    expect(plan.hasExternalDirectory, isTrue);
    expect(plan.externalReferences, hasLength(3));
    expect(plan.externalReferences.map((e) => e.tid), <String>[
      '201',
      '202',
      '203',
    ]);
    expect(plan.externalReferences.first.title, '第1章 起风');
  });

  test('records titles for same-thread floor jumps', () {
    const html =
        '<p>目录</p>'
        '<a href="forum.php?mod=redirect&goto=findpost&ptid=100&pid=901">第5章 雪停</a><br>'
        '<a href="forum.php?mod=redirect&goto=findpost&ptid=100&pid=902">第6章 春至</a>';

    final plan = planner.plan(tid: '100', firstPostHtml: html);

    expect(plan.hasExternalDirectory, isFalse);
    expect(plan.titlesByPid, <String, String>{
      '901': '第5章 雪停',
      '902': '第6章 春至',
    });
  });

  test('ignores navigation words and weak text, anchors cross-thread jumps', () {
    const html =
        '<a href="forum.php?mod=viewthread&tid=201">下一页</a>'
        '<a href="forum.php?mod=redirect&goto=findpost&ptid=777&pid=5">第1章 越界</a>'
        '<a href="forum.php?mod=viewthread&tid=202">某个作者的其他帖子</a>';

    final plan = planner.plan(tid: '100', firstPostHtml: html);

    expect(plan.titlesByPid, isEmpty);
    // 300X reads a cross-thread findpost anchor as a chapter reference
    // carrying the anchored floor instead of dropping it.
    expect(plan.externalReferences, hasLength(1));
    final reference = plan.externalReferences.single;
    expect(reference.kind, NovelChapterReferenceKind.externalThread);
    expect(reference.tid, '777');
    expect(reference.pid, '5');
    expect(reference.title, '第1章 越界');
    // One anchored chapter is evidence, not yet a directory.
    expect(plan.hasExternalDirectory, isFalse);
  });

  test('a single external link is not treated as a directory', () {
    const html = '<a href="thread-201-1-1.html">第1章 孤篇</a>';

    final plan = planner.plan(tid: '100', firstPostHtml: html);

    expect(plan.externalReferences, hasLength(1));
    expect(plan.hasExternalDirectory, isFalse);
  });

  test('catalog-labeled tag links become the strongest directory evidence', () {
    const html =
        '<p>简介</p>'
        '<a href="misc.php?mod=tag&id=77">《测试小说》目录</a><br>'
        '<a href="misc.php?mod=tag&id=88">相关链接</a>';

    final plan = planner.plan(tid: '100', firstPostHtml: html);

    expect(plan.hasExternalDirectory, isTrue);
    expect(plan.tagReferences, hasLength(1));
    expect(plan.tagReferences.single.tagId, '77');
    expect(plan.tagReferences.single.title, '《测试小说》目录');
    expect(plan.externalReferences, isEmpty);
  });

  test('ignores tag pages without a catalog label and keeps inline links', () {
    const html =
        '<a href="misc.php?mod=tag&id=77">作品相关</a>'
        '<a href="thread-201-1-1.html">第1章 起风</a>'
        '<a href="thread-202-1-1.html">第2章 落雨</a>';

    final plan = planner.plan(tid: '100', firstPostHtml: html);

    expect(plan.tagReferences, isEmpty);
    expect(plan.hasExternalDirectory, isTrue);
    expect(plan.externalReferences.map((e) => e.tid), <String>['201', '202']);
  });
}
