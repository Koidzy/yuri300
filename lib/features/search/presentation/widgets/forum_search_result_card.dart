import 'package:flutter/material.dart';
import 'package:yuri300/features/forum/presentation/widgets/forum_display_theme.dart';
import 'package:yamibo_forum_client/yamibo_forum_client_contracts.dart';
import 'package:yuri300/shared/widgets/forum_native_surface.dart';

class ForumSearchResultCard extends StatefulWidget {
  const ForumSearchResultCard({
    super.key,
    required this.item,
    required this.onTap,
    this.capabilities,
  });

  final ForumSearchTopicSummary item;
  final VoidCallback onTap;
  final ForumSearchReadCapabilities? capabilities;

  @override
  State<ForumSearchResultCard> createState() => _ForumSearchResultCardState();
}

class _ForumSearchResultCardState extends State<ForumSearchResultCard> {
  static const double _cornerRadius = 12;

  bool _isPressed = false;

  @override
  Widget build(BuildContext context) {
    final palette = ForumDisplayThemePalette.resolve(Theme.of(context));
    final item = widget.item;
    final metadata = _metadataText(item);

    return AnimatedScale(
      duration: const Duration(milliseconds: 110),
      curve: Curves.easeOutCubic,
      scale: _isPressed ? 0.985 : 1,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(_cornerRadius),
          boxShadow: ForumNativeSurfaceShadows.card(palette.stateLayer),
        ),
        child: Material(
          color: palette.surfaceContainerLow,
          borderRadius: BorderRadius.circular(_cornerRadius),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: widget.onTap,
            borderRadius: BorderRadius.circular(_cornerRadius),
            onHighlightChanged: (isHighlighted) {
              if (_isPressed != isHighlighted) {
                setState(() => _isPressed = isHighlighted);
              }
            },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 140),
              curve: Curves.easeOutCubic,
              decoration: BoxDecoration(
                color: _isPressed
                    ? Color.alphaBlend(
                        palette.stateLayer,
                        palette.surfaceContainerLow,
                      )
                    : palette.surfaceContainerLow,
                borderRadius: BorderRadius.circular(_cornerRadius),
              ),
              padding: const EdgeInsets.fromLTRB(12, 11, 12, 11),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.title,
                    key: Key('forum-search-result-title-${item.tid}'),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      color: palette.threadTitle,
                      height: 1.28,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  // TID 是协议内部标识，对读者无意义，不再展示；仅保留作者/时间元信息。
                  if (metadata != null)
                    Text(
                      metadata,
                      key: Key('forum-search-result-metadata-${item.tid}'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                        color: palette.softText,
                        height: 1.2,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  String? _metadataText(ForumSearchTopicSummary item) {
    final values = <String>[
      if (_supports(ForumSearchCapability.topicAuthor) &&
          item.authorName?.trim().isNotEmpty == true)
        item.authorName!.trim(),
      if (_supports(ForumSearchCapability.topicPublishedAt) &&
          item.publishedAtText?.trim().isNotEmpty == true)
        item.publishedAtText!.trim(),
    ];
    return values.isEmpty ? null : values.join(' · ');
  }

  bool _supports(ForumSearchCapability capability) {
    final readCapabilities = widget.capabilities;
    return readCapabilities == null || readCapabilities.supports(capability);
  }
}
