/// Rendering values projected from Host preferences, without persistence or
/// text conversion policy.
final class ForumHtmlRenderOptions {
  const ForumHtmlRenderOptions({
    required this.fontScale,
    required this.lineHeightScale,
    required this.paragraphSpacing,
    required this.preserveAuthorFontSize,
    this.preserveAuthorFontFamily = true,
    this.preserveAuthorColor = true,
    this.enablePlainTextLinks = false,
  });

  final double fontScale;
  final double lineHeightScale;
  final double paragraphSpacing;
  final bool preserveAuthorFontSize;

  /// False makes author face/font-family inherit the Host's selected body font.
  /// Size, weight, style and semantic code fonts keep their own policies.
  final bool preserveAuthorFontFamily;

  /// False drops author-chosen text color (inline `color` and `<font color>`)
  /// so body text renders in the reader theme foreground. Forum posts keep the
  /// default; continuous prose such as novels should not carry author color.
  final bool preserveAuthorColor;

  /// Display-only HTTP(S) linking. Readers using prepared HTML as semantic
  /// content keep the default to preserve their document and anchor identity.
  final bool enablePlainTextLinks;

  ForumHtmlRenderOptions copyWith({
    double? fontScale,
    double? lineHeightScale,
    double? paragraphSpacing,
    bool? preserveAuthorFontSize,
    bool? preserveAuthorFontFamily,
    bool? preserveAuthorColor,
    bool? enablePlainTextLinks,
  }) {
    return ForumHtmlRenderOptions(
      fontScale: fontScale ?? this.fontScale,
      lineHeightScale: lineHeightScale ?? this.lineHeightScale,
      paragraphSpacing: paragraphSpacing ?? this.paragraphSpacing,
      preserveAuthorFontSize:
          preserveAuthorFontSize ?? this.preserveAuthorFontSize,
      preserveAuthorFontFamily:
          preserveAuthorFontFamily ?? this.preserveAuthorFontFamily,
      preserveAuthorColor: preserveAuthorColor ?? this.preserveAuthorColor,
      enablePlainTextLinks: enablePlainTextLinks ?? this.enablePlainTextLinks,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is ForumHtmlRenderOptions &&
        fontScale == other.fontScale &&
        lineHeightScale == other.lineHeightScale &&
        paragraphSpacing == other.paragraphSpacing &&
        preserveAuthorFontSize == other.preserveAuthorFontSize &&
        preserveAuthorFontFamily == other.preserveAuthorFontFamily &&
        preserveAuthorColor == other.preserveAuthorColor &&
        enablePlainTextLinks == other.enablePlainTextLinks;
  }

  @override
  int get hashCode => Object.hash(
    fontScale,
    lineHeightScale,
    paragraphSpacing,
    preserveAuthorFontSize,
    preserveAuthorFontFamily,
    preserveAuthorColor,
    enablePlainTextLinks,
  );
}
