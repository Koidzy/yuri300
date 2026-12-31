import 'package:yuri300/features/novel/data/models/novel_models.dart';
import 'package:yuri300/features/reader_shared/domain/rich_text/text_conversion/text_conversion_mode.dart';
import 'package:yuri300/features/reader_shared/domain/rich_text/typography/rich_text_typography.dart';
import 'package:yuri300/features/content_rendering_shared/content_rendering.dart';

class NovelHtmlReaderPreferencesAdapter {
  const NovelHtmlReaderPreferencesAdapter();

  ForumHtmlReaderPreferences map(NovelReaderPreferences preferences) {
    return ForumHtmlReaderPreferences(
      typography: RichTextTypography(
        fontScale: preferences.fontSize / 14,
        lineHeightScale: preferences.lineHeight,
        paragraphSpacing: preferences.paragraphSpacing,
      ),
      conversionMode: _conversionMode(preferences.conversionMode),
      // Novels are continuous prose: the author's inline font-size and color
      // are legacy forum styling, not reading intent. Drop both so the
      // reader's font controls apply uniformly (300X renders plain text this
      // way). Forum posts keep author styling through their own preferences.
      preserveAuthorFontSize: false,
      preserveAuthorColor: false,
    );
  }

  TextConversionMode _conversionMode(NovelReaderConversionMode mode) {
    switch (mode) {
      case NovelReaderConversionMode.none:
        return TextConversionMode.none;
      case NovelReaderConversionMode.toSimplified:
        return TextConversionMode.toSimplified;
      case NovelReaderConversionMode.toTraditional:
        return TextConversionMode.toTraditional;
    }
  }
}
