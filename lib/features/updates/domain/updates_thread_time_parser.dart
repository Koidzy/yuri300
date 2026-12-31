/// Parses the human-readable time string shown on a forumdisplay list row.
///
/// The mobile list mixes absolute stamps (`2026-7-10 16:30`) with relative
/// labels (`刚刚`, `2 小时前`, `昨天 09:05`). The result is only used to sort
/// merged boards, so unparseable text returns null and the caller keeps the
/// original row order.
class UpdatesThreadTimeParser {
  const UpdatesThreadTimeParser();

  static final RegExp _absolute = RegExp(
    r'(\d{4})[-/.年](\d{1,2})[-/.月](\d{1,2})日?(?:\s+(\d{1,2}):(\d{2}))?',
  );
  static final RegExp _relativeMinutes = RegExp(r'(\d+)\s*(?:分钟|分鐘)前');
  static final RegExp _relativeHours = RegExp(r'(\d+)\s*(?:小时|小時)前');
  static final RegExp _relativeDays = RegExp(r'(\d+)\s*天前');
  static final RegExp _yesterday = RegExp(r'昨天|昨天');
  static final RegExp _twoDaysAgo = RegExp(r'前天|前天');

  DateTime? parse(String? text, {DateTime Function()? clock}) {
    final value = text?.trim();
    if (value == null || value.isEmpty) {
      return null;
    }
    final now = (clock ?? DateTime.now)();

    final absolute = _absolute.firstMatch(value);
    if (absolute != null) {
      final year = int.tryParse(absolute.group(1) ?? '');
      final month = int.tryParse(absolute.group(2) ?? '');
      final day = int.tryParse(absolute.group(3) ?? '');
      if (year == null || month == null || day == null) {
        return null;
      }
      return DateTime(
        year,
        month,
        day,
        int.tryParse(absolute.group(4) ?? '') ?? 0,
        int.tryParse(absolute.group(5) ?? '') ?? 0,
      );
    }

    if (value.contains('刚刚') || value.contains('剛剛')) {
      return now;
    }
    final minutes = _relativeMinutes.firstMatch(value);
    if (minutes != null) {
      final amount = int.tryParse(minutes.group(1) ?? '');
      return amount == null ? null : now.subtract(Duration(minutes: amount));
    }
    final hours = _relativeHours.firstMatch(value);
    if (hours != null) {
      final amount = int.tryParse(hours.group(1) ?? '');
      return amount == null ? null : now.subtract(Duration(hours: amount));
    }
    if (_yesterday.hasMatch(value)) {
      return DateTime(now.year, now.month, now.day).subtract(
        const Duration(days: 1),
      );
    }
    if (_twoDaysAgo.hasMatch(value)) {
      return DateTime(now.year, now.month, now.day).subtract(
        const Duration(days: 2),
      );
    }
    final days = _relativeDays.firstMatch(value);
    if (days != null) {
      final amount = int.tryParse(days.group(1) ?? '');
      return amount == null ? null : now.subtract(Duration(days: amount));
    }
    return null;
  }
}
