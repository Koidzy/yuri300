import 'package:yuri300/features/reader_shared/domain/rich_text/text_conversion/html_text_node_conversion_service.dart';
import 'package:yuri300/features/reader_shared/domain/rich_text/text_conversion/text_conversion_mode.dart';
import 'package:yuri300/features/reader_shared/domain/rich_text/text_conversion/text_converter_factory.dart';
import 'package:yuri300/features/novel/presentation/models/novel_reader_legacy_markup_normalization.dart';
import 'package:yuri300/features/novel/presentation/services/novel_reader_background_work.dart';
import 'package:yuri300/features/novel/presentation/services/novel_reader_legacy_markup_normalizer.dart';
import 'package:yuri300/features/content_rendering_shared/content_rendering.dart';

class NovelHtmlPreparedChapter {
  const NovelHtmlPreparedChapter({
    required this.html,
    required this.document,
    required this.convertedTextNodeCount,
    this.legacyMarkupNormalization =
        NovelReaderLegacyMarkupNormalizationSummary.none,
  });

  final String html;
  final ForumHtmlPreparedRenderDocument document;
  final int convertedTextNodeCount;
  final NovelReaderLegacyMarkupNormalizationSummary legacyMarkupNormalization;
}

abstract interface class NovelHtmlChapterPreparer {
  int get legacyMarkupNormalizerRevision;

  Future<NovelHtmlPreparedChapter> prepare({
    required String rawHtml,
    required ForumHtmlReaderPreferences preferences,
    required ForumHtmlThemeContext theme,
    required String sourceId,
    required String? threadId,
    required String? imageCacheOwnerId,
  });
}

class NovelHtmlChapterRenderPreparer implements NovelHtmlChapterPreparer {
  const NovelHtmlChapterRenderPreparer({
    HtmlTextNodeConversionService? conversionService,
    NovelReaderLegacyMarkupNormalizer legacyMarkupNormalizer =
        const DefaultNovelReaderLegacyMarkupNormalizer(),
    ForumHtmlRenderPreparer renderPreparer =
        const DefaultForumHtmlRenderPreparer(),
  }) : _conversionService = conversionService,
       _legacyMarkupNormalizer = legacyMarkupNormalizer,
       _renderPreparer = renderPreparer;

  final HtmlTextNodeConversionService? _conversionService;
  final NovelReaderLegacyMarkupNormalizer _legacyMarkupNormalizer;
  final ForumHtmlRenderPreparer _renderPreparer;

  // Hoisted to static finals so every chapter render reuses the compiled
  // patterns instead of rebuilding both regexes on each call.
  static final RegExp _editNoticeElementPattern = RegExp(
    r'<(?:div|span|p|small)[^>]*class="[^"]*(?:postedit|post-edit|editnote)[^"]*"[^>]*>.*?</(?:div|span|p|small)>',
    dotAll: true,
  );
  static final RegExp _editNoticeTextPattern = RegExp(
    r'(?:<br\s*/?>|\s)*本帖[最最後][后後]由.+?(?:编辑|編輯)\s*',
  );

  /// Removes Discuz "本帖最后由…编辑" notices from chapter HTML.
  /// These appear as a standalone block that the paginator gives a full page,
  /// which is pure noise for novel reading.
  static String _stripEditNotice(String html) {
    // Fast path: most chapters carry no edit notice, so skip both pattern
    // scans when none of the trigger substrings occur. Each pattern can only
    // match when its trigger substring is present, so this guard never changes
    // the output.
    if (!html.contains('postedit') &&
        !html.contains('post-edit') &&
        !html.contains('editnote') &&
        !html.contains('本帖')) {
      return html;
    }
    // Remove elements with edit-related classes.
    var result = html.replaceAll(_editNoticeElementPattern, '');
    // Remove bare edit-notice text (with optional surrounding <br/> or whitespace).
    result = result.replaceAll(_editNoticeTextPattern, '');
    return result;
  }

  @override
  int get legacyMarkupNormalizerRevision => _legacyMarkupNormalizer.revision;

  @override
  Future<NovelHtmlPreparedChapter> prepare({
    required String rawHtml,
    required ForumHtmlReaderPreferences preferences,
    required ForumHtmlThemeContext theme,
    required String sourceId,
    required String? threadId,
    required String? imageCacheOwnerId,
  }) => prepareAndProject(
    rawHtml: rawHtml,
    preferences: preferences,
    theme: theme,
    sourceId: sourceId,
    threadId: threadId,
    imageCacheOwnerId: imageCacheOwnerId,
    project: (chapter) => chapter,
  );

  /// Completes a data-only projection in the same worker as HTML preparation,
  /// without a second isolate startup or transferring the intermediate tree.
  Future<T> prepareAndProject<T>({
    required String rawHtml,
    required ForumHtmlReaderPreferences preferences,
    required ForumHtmlThemeContext theme,
    required String sourceId,
    required String? threadId,
    required String? imageCacheOwnerId,
    required T Function(NovelHtmlPreparedChapter) project,
  }) async {
    var html = rawHtml;
    var convertedTextNodeCount = 0;
    if (preferences.conversionMode != TextConversionMode.none) {
      final conversionService =
          _conversionService ?? DomHtmlTextNodeConversionService();
      final converted = await conversionService.convert(
        html: rawHtml,
        converter: resolveTextConverter(preferences.conversionMode),
      );
      html = converted.html;
      convertedTextNodeCount = converted.convertedTextNodeCount;
    }
    // Conversion may use OpenCC's platform channel, so it stays above this
    // data-only boundary. Do not capture this service (and its channel) below.
    // Strip Discuz edit notices before rendering — they take a full page in
    // the reader and are pure noise for novel reading.
    html = _stripEditNotice(html);
    return _prepareMarkup(
      html,
      convertedTextNodeCount,
      _legacyMarkupNormalizer,
      _renderPreparer,
      preferences,
      theme,
      sourceId,
      threadId,
      imageCacheOwnerId,
      project,
    );
  }
}

/// 将作者在帖子里用大量空行/空段落/连续 <br> 与 &nbsp; 撑出来的排版
/// 归一成正常阅读节奏，避免章内出现数屏空白和段距忽大忽小。只压缩
/// “明显过量”的空白，普通段落与图片块不受影响。
String _reflowExaggeratedReaderSpacing(String html) {
  if (html.isEmpty) return html;
  var result = html;
  final emptyBlock = RegExp(
    r'<(p|div)\b[^>]*>(?:\s|&nbsp;|&#160;|\u00a0|<br\s*/?>)*</\1>',
    caseSensitive: false,
  );
  for (var i = 0; i < 4; i++) {
    final next = result.replaceAll(emptyBlock, '');
    if (next == result) break;
    result = next;
  }
  // 连续 3 个以上 <br> 折叠为两个（一个空行）。
  result = result.replaceAll(
    RegExp(r'(?:<br\s*/?>\s*){3,}', caseSensitive: false),
    '<br><br>',
  );
  // 行首/行内成串的 &nbsp; 最多保留两个。
  result = result.replaceAll(
    RegExp(r'(?:&nbsp;|&#160;|\u00a0){4,}', caseSensitive: false),
    '&nbsp;&nbsp;',
  );
  // 夹在两个空行之间的纯空白段落（含全角空格）再次清理一遍。
  result = result.replaceAll(
    RegExp(r'<p\b[^>]*>[ \t\r\n\u3000\u00a0]*</p\s*>', caseSensitive: false),
    '',
  );
  return result;
}

Future<T> _prepareMarkup<T>(
  String html,
  int convertedTextNodeCount,
  NovelReaderLegacyMarkupNormalizer normalizer,
  ForumHtmlRenderPreparer preparer,
  ForumHtmlReaderPreferences preferences,
  ForumHtmlThemeContext theme,
  String sourceId,
  String? threadId,
  String? imageCacheOwnerId,
  T Function(NovelHtmlPreparedChapter) project,
) => NovelReaderBackgroundWork.run(
  codeUnits: html.length,
  transform: () {
    final reflowed = _reflowExaggeratedReaderSpacing(html);
    final normalization = normalizer.normalize(reflowed);
    final document = preparer.prepare(
      html: normalization.html,
      preferences: preferences,
      theme: theme,
      sourceId: sourceId,
      threadId: threadId,
      imageCacheOwnerId: imageCacheOwnerId,
    );
    return project(
      NovelHtmlPreparedChapter(
        html: normalization.html,
        document: document,
        convertedTextNodeCount: convertedTextNodeCount,
        legacyMarkupNormalization: normalization.summary,
      ),
    );
  },
);
