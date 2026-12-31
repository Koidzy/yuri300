import 'package:flutter_test/flutter_test.dart';
import 'package:yuri300/features/updates/domain/updates_thread_time_parser.dart';

void main() {
  const parser = UpdatesThreadTimeParser();
  final now = DateTime(2026, 12, 13, 18, 45);

  test('parses absolute stamps with and without a time', () {
    expect(parser.parse('2026-7-10 16:30'), DateTime(2026, 7, 10, 16, 30));
    expect(parser.parse('2026年7月10日 09:05'), DateTime(2026, 7, 10, 9, 5));
    expect(parser.parse('2026/7/10'), DateTime(2026, 7, 10));
  });

  test('resolves relative labels against the injected clock', () {
    expect(parser.parse('刚刚', clock: () => now), now);
    expect(
      parser.parse('5 分钟前', clock: () => now),
      now.subtract(const Duration(minutes: 5)),
    );
    expect(
      parser.parse('2 小時前', clock: () => now),
      now.subtract(const Duration(hours: 2)),
    );
    expect(
      parser.parse('3 天前', clock: () => now),
      now.subtract(const Duration(days: 3)),
    );
  });

  test('yesterday and前天 anchor to midnight, not the clock time', () {
    expect(
      parser.parse('昨天 09:05', clock: () => now),
      DateTime(2026, 12, 12),
    );
    expect(parser.parse('前天', clock: () => now), DateTime(2026, 12, 11));
  });

  test('unusable text returns null so the caller keeps row order', () {
    expect(parser.parse(null), isNull);
    expect(parser.parse(''), isNull);
    expect(parser.parse('半小时前'), isNull);
    expect(parser.parse('—'), isNull);
  });
}
