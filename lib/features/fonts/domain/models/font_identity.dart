abstract final class FontIdentity {
  static const system = 'system';

  /// 引擎已全局注册的内置方正楷体。字体库不管理它的文件，阅读器可直接选用；
  /// 它既不是 system 也不是导入字体（非 64 位 hex），解析时走专门的 bundled 分支。
  static const bundledKaiti = 'FZKaitiSC';

  static final RegExp _importedId = RegExp(r'^[0-9a-f]{64}$');

  static bool isImported(String value) => _importedId.hasMatch(value);

  /// 该 id 是否是可选用、可持久化的字体身份。
  ///
  /// 持久化关口（小说阅读器偏好快照、论坛 HTML 阅读器偏好）必须用它把关：
  /// 内置楷体既不是 system 也不是导入的 64 位 hex id，只用 isImported 把关
  /// 会把用户的 bundledKaiti 选择在每次保存与读取时改写成 system，永远存不住。
  static bool isSelectable(String value) =>
      value == bundledKaiti || isImported(value);

  /// Content identity also isolates engine registrations with equal file names.
  static String runtimeFamily(String id) {
    if (!isImported(id)) {
      throw ArgumentError.value(id, 'id', 'Expected a font content hash');
    }
    return 'Yuri300ImportedFont_$id';
  }
}
