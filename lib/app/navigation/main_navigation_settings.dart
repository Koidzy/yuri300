import 'package:flutter/foundation.dart';

enum MainShellDestination {
  forum,
  favorites,
  comic,
  novel,
  updates,
  // 日志：随便看看（公开博客流）从「我的日志」摘出后的独立底部入口。
  journal,
  history,
  blogs,
  messages,
  more;

  // Yuri300X: "更新" (updates) sits directly after 论坛 in the default order.
  // 漫画/小说 default to hidden (re-enableable in 导航管理) per the 2026-12
  // nav simplification. 日志（journal/blogs）已于 2026-12 整体下线。
  static const List<MainShellDestination> defaultManagedOrder =
      <MainShellDestination>[
        forum,
        updates,
        favorites,
        comic,
        novel,
        history,
        messages,
      ];

  static const defaultHiddenDestinations = <MainShellDestination>{
    blogs,
    messages,
    comic,
    novel,
  };

  // 2026-12：日志功能整体下线（「随便看看」journal 与「我的日志」blogs）。
  // 枚举值保留以兼容既有 switch 与测试；被 retire 后不再进入默认导航顺序、
  // 用户已保存的导航顺序，也不再出现在导航管理列表中。
  static const Set<MainShellDestination> retiredDestinations =
      <MainShellDestination>{journal, blogs};

  bool get isManaged => this != MainShellDestination.more;
}

@immutable
final class MainNavigationSettings {
  factory MainNavigationSettings({
    required Iterable<MainShellDestination> managedOrder,
    required Iterable<MainShellDestination> hiddenDestinations,
  }) {
    final normalizedOrder = _normalizeOrder(managedOrder);
    final normalizedHidden = hiddenDestinations
        .where((destination) => destination.isManaged)
        .toSet();
    // At least one managed destination must remain visible. The old
    // length-equality proxy broke once destinations were retired: a legacy
    // hidden set can still carry retired entries (journal/blogs), inflating
    // it past the managed-order length while every managed destination
    // stays hidden. Test the actual condition instead.
    if (normalizedOrder.isNotEmpty &&
        normalizedOrder.every(normalizedHidden.contains)) {
      normalizedHidden.remove(normalizedOrder.first);
    }
    return MainNavigationSettings._(
      List<MainShellDestination>.unmodifiable(normalizedOrder),
      Set<MainShellDestination>.unmodifiable(normalizedHidden),
    );
  }

  factory MainNavigationSettings.defaults() {
    return MainNavigationSettings(
      managedOrder: MainShellDestination.defaultManagedOrder,
      hiddenDestinations: MainShellDestination.defaultHiddenDestinations,
    );
  }

  const MainNavigationSettings._(this.managedOrder, this.hiddenDestinations);

  final List<MainShellDestination> managedOrder;
  final Set<MainShellDestination> hiddenDestinations;

  List<MainShellDestination> get visibleManagedDestinations =>
      List<MainShellDestination>.unmodifiable(
        managedOrder.where(
          (destination) => !hiddenDestinations.contains(destination),
        ),
      );

  List<MainShellDestination> get visibleDestinations =>
      List<MainShellDestination>.unmodifiable(<MainShellDestination>[
        ...visibleManagedDestinations,
        MainShellDestination.more,
      ]);

  bool isVisible(MainShellDestination destination) {
    return destination == MainShellDestination.more ||
        !hiddenDestinations.contains(destination);
  }

  MainNavigationSettings copyWith({
    Iterable<MainShellDestination>? managedOrder,
    Iterable<MainShellDestination>? hiddenDestinations,
  }) {
    return MainNavigationSettings(
      managedOrder: managedOrder ?? this.managedOrder,
      hiddenDestinations: hiddenDestinations ?? this.hiddenDestinations,
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        other is MainNavigationSettings &&
            listEquals(other.managedOrder, managedOrder) &&
            setEquals(other.hiddenDestinations, hiddenDestinations);
  }

  @override
  int get hashCode => Object.hash(
    Object.hashAll(managedOrder),
    Object.hashAllUnordered(hiddenDestinations),
  );

  static List<MainShellDestination> _normalizeOrder(
    Iterable<MainShellDestination> candidates,
  ) {
    final seen = <MainShellDestination>{};
    final normalized = <MainShellDestination>[];
    for (final destination in candidates) {
      if (destination.isManaged &&
          !MainShellDestination.retiredDestinations.contains(destination) &&
          seen.add(destination)) {
        normalized.add(destination);
      }
    }
    for (final destination in MainShellDestination.defaultManagedOrder) {
      if (!MainShellDestination.retiredDestinations.contains(destination) &&
          seen.add(destination)) {
        normalized.add(destination);
      }
    }
    return normalized;
  }
}

final class MainNavigationMinimumVisibleException implements Exception {
  const MainNavigationMinimumVisibleException();

  @override
  String toString() =>
      'At least one managed navigation destination is required';
}

final class MainNavigationMutationInProgressException implements Exception {
  const MainNavigationMutationInProgressException();

  @override
  String toString() => 'A navigation settings mutation is already in progress';
}
