import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// 统一的「液态玻璃」卡片：半透明底 + 背景模糊 + 高光描边 + 柔和投影。
///
/// 用在更新页、我的页等大面积套卡场景；列表里只放少量卡片，避免每行都开
/// BackdropFilter 造成滚动掉帧。
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    this.padding = EdgeInsets.zero,
    this.borderRadius = 22,
    this.blurSigma = 16,
    this.onTap,
    this.tint,
    this.shadow = true,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final double borderRadius;
  final double blurSigma;
  final VoidCallback? onTap;

  /// 可选着色（默认跟随主题 surface，浅色下偏白、深色下偏暗）。
  final Color? tint;
  final bool shadow;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    final radius = BorderRadius.circular(borderRadius);
    final base = tint ?? scheme.surface;
    final top = dark
        ? base.withValues(alpha: 0.62)
        : Color.alphaBlend(Colors.white.withValues(alpha: 0.72), base);
    final bottom = dark
        ? base.withValues(alpha: 0.40)
        : Color.alphaBlend(Colors.white.withValues(alpha: 0.42), base);
    final borderColor = dark
        ? Colors.white.withValues(alpha: 0.12)
        : Colors.white.withValues(alpha: 0.78);
    Widget content = Padding(padding: padding, child: child);
    if (onTap != null) {
      content = InkWell(
        borderRadius: radius,
        onTap: onTap,
        child: content,
      );
    }
    return ClipRRect(
      borderRadius: radius,
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: radius,
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: <Color>[top, bottom],
            ),
            border: Border.all(color: borderColor, width: 0.9),
            boxShadow: shadow
                ? <BoxShadow>[
                    BoxShadow(
                      color: scheme.shadow.withValues(alpha: dark ? 0.30 : 0.08),
                      blurRadius: 18,
                      offset: const Offset(0, 6),
                    ),
                  ]
                : null,
          ),
          child: Material(type: MaterialType.transparency, child: content),
        ),
      ),
    );
  }
}

/// 玻璃卡片背后的柔和渐变底：让半透明卡片有可感知的「折射」层次，
/// 而不是贴在一片死平的纯色上。
class GlassPageBackground extends StatelessWidget {
  const GlassPageBackground({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          stops: const <double>[0, 0.42, 1],
          colors: dark
              ? <Color>[
                  Color.alphaBlend(
                    scheme.primary.withValues(alpha: 0.16),
                    scheme.surface,
                  ),
                  scheme.surface,
                  Color.alphaBlend(
                    scheme.tertiary.withValues(alpha: 0.10),
                    scheme.surface,
                  ),
                ]
              : <Color>[
                  Color.alphaBlend(
                    scheme.primary.withValues(alpha: 0.14),
                    scheme.surface,
                  ),
                  Color.alphaBlend(
                    scheme.surfaceContainerLowest.withValues(alpha: 0.6),
                    scheme.surface,
                  ),
                  Color.alphaBlend(
                    scheme.tertiary.withValues(alpha: 0.10),
                    scheme.surface,
                  ),
                ],
        ),
      ),
      child: child,
    );
  }
}

/// 玻璃胶囊分组：把若干筛选项/统计包进一个横向滚动的玻璃条里。
class GlassPill extends StatelessWidget {
  const GlassPill({
    super.key,
    required this.child,
    this.selected = false,
    this.onTap,
    this.padding = const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
  });

  final Widget child;
  final bool selected;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    final radius = BorderRadius.circular(999);
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: radius,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
          padding: padding,
          decoration: BoxDecoration(
            borderRadius: radius,
            color: selected
                ? scheme.primary
                : (dark
                      ? Colors.white.withValues(alpha: 0.08)
                      : Colors.white.withValues(alpha: 0.62)),
            border: Border.all(
              color: selected
                  ? scheme.primary.withValues(alpha: 0.9)
                  : (dark
                        ? Colors.white.withValues(alpha: 0.12)
                        : Colors.white.withValues(alpha: 0.85)),
              width: 0.9,
            ),
            boxShadow: selected
                ? <BoxShadow>[
                    BoxShadow(
                      color: scheme.primary.withValues(alpha: 0.28),
                      blurRadius: 10,
                      offset: const Offset(0, 3),
                    ),
                  ]
                : null,
          ),
          child: DefaultTextStyle.merge(
            style: TextStyle(
              color: selected ? scheme.onPrimary : scheme.onSurfaceVariant,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}