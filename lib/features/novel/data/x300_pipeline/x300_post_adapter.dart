// 数据流适配层：把 yuri300 的 ThreadPost（移动端 HTML 链路产物）转成 300X 的
// SourcePost，供移植的 300X 章节解析链（X300NovelChapterResolver +
// ChapterContentSelector）消费。正文 HTML 用 300X 原样的 X300PostContentCollector
// 收成正文/图片块——OP 判定、实质引用保留、签名排除、小图过滤全是 300X 判据。

import 'package:html/parser.dart' as html_parser;
import 'package:yamibo_forum_client/yamibo_forum_client_contracts.dart';

import 'x300_forum_thread_parser.dart';
import 'x300_source_models.dart';

class X300PostAdapter {
  const X300PostAdapter();

  /// 把一个 yuri300 ThreadPost 转成 300X SourcePost。
  ///
  /// [isOriginalPoster] 由调用方按 300X 判据（首楼或作者名等于首楼作者）传入；
  /// [retainSubstantiveQuotes] 对应 300X「小说分区且 OP 才保留≥600字实质引用」。
  SourcePost toSourcePost({
    required ThreadPost post,
    required int tid,
    required int page,
    required bool isOriginalPoster,
    required bool retainSubstantiveQuotes,
    Uri? baseUri,
  }) {
    final Uri uri =
        baseUri ?? Uri.parse('https://bbs.yamibo.com/');
    // 用 html 包把正文片段解析成 DOM，交给 300X 原样的收集器。
    final fragment = html_parser.parseFragment(post.message);
    final collector = X300PostContentCollector(
      uri,
      retainSubstantiveQuotes: retainSubstantiveQuotes,
    );
    collector.collect(fragment);

    return SourcePost(
      pid: int.tryParse(post.pid) ?? 0,
      tid: tid,
      page: page,
      floor: post.number > 0 ? post.number : 1,
      author: post.author,
      timeLabel: post.dateline,
      isOriginalPoster: isOriginalPoster,
      blocks: collector.blocks,
      links: const <ThreadLink>[],
    );
  }
}
