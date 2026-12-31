/// Permission-shell detection for novel chapter content.
///
/// Yamibo/Discuz answers threads (or single posts) the viewer may not read
/// with a short shell — e.g. 「本帖为密码帖」, 「需要积分 N 查看」, 「回帖后可见」
/// — in place of the real body. 300X rejects its own variant in
/// `ChapterContentSelector._isPermissionStub` (text under 200 chars plus a
/// 积分 marker) and renders nothing for it. Yuri300 previously let these shells
/// pass into the episode pipeline, so the directory filled with 密码帖
/// entries and the reader rendered the server shell as chapter text.
abstract interface class NovelPermissionStubPolicy {
  /// Whether [plainText] is a permission shell rather than chapter content.
  /// [imageCount] is the number of body images; an image-bearing post is
  /// never a shell (300X parity).
  bool isStub({required String plainText, required int imageCount});
}

/// Marker-based shell detection covering Yamibo's mobile shells and the
/// Discuz 积分/readperm variants 300X already handles.
class DiscuzNovelPermissionStubPolicy implements NovelPermissionStubPolicy {
  const DiscuzNovelPermissionStubPolicy();

  /// A real chapter opening outlives every shell wording; 300X uses 200
  /// chars for its 积分 variant, the extra band covers Yamibo's longer
  /// mobile shell sentences.
  static const int maxStubChars = 300;

  static final RegExp _shellMarker = RegExp(
    r'积分\s*\d+|點數\s*\d+|密码帖|密碼帖|本帖为密码|本帖是密码|'
    r'回帖后可见|回帖後可見|回复后可见|回覆後可見|回复才可浏览|'
    r'阅读权限|閱讀权限|阅读权限|readperm',
    caseSensitive: false,
  );

  @override
  bool isStub({required String plainText, required int imageCount}) {
    if (imageCount > 0) {
      return false;
    }
    final text = plainText.trim();
    if (text.isEmpty || text.length > maxStubChars) {
      return false;
    }
    return _shellMarker.hasMatch(text);
  }
}