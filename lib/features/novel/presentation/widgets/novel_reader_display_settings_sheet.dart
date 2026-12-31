import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yuri300/features/fonts/fonts.dart';
import 'package:yuri300/features/library_shared/presentation/reader/reader.dart';
import 'package:yuri300/features/novel/data/models/novel_models.dart';
import 'package:yuri300/features/novel/domain/models/novel_reader_spacing.dart';
import 'package:yuri300/features/novel/presentation/controllers/novel_chapter_interactions_dock_controller.dart';
import 'package:yuri300/features/novel/presentation/novel_text_resolver.dart';
import 'package:yuri300/l10n/app_localizations.dart';

class NovelReaderDisplaySettingsSheet extends StatefulWidget {
  const NovelReaderDisplaySettingsSheet({
    super.key,
    required this.initialPreferences,
    required this.onPreferencesChanged,
    this.fontPreviewStyle,
  });

  final NovelReaderPreferences initialPreferences;
  final ValueChanged<NovelReaderPreferences> onPreferencesChanged;
  final TextStyle? fontPreviewStyle;

  @override
  State<NovelReaderDisplaySettingsSheet> createState() =>
      _NovelReaderDisplaySettingsSheetState();
}

class _NovelReaderDisplaySettingsSheetState
    extends State<NovelReaderDisplaySettingsSheet> {
  late NovelReaderPreferences _draft;
  int _fontRequest = 0;
  bool _isChoosingFont = false;

  @override
  void initState() {
    super.initState();
    _draft = widget.initialPreferences;
  }

  @override
  void didUpdateWidget(covariant NovelReaderDisplaySettingsSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialPreferences != widget.initialPreferences ||
        oldWidget.onPreferencesChanged != widget.onPreferencesChanged) {
      // A replacement settings owner must not receive the old picker's result.
      _fontRequest++;
      _isChoosingFont = false;
      if (oldWidget.initialPreferences != widget.initialPreferences) {
        _draft = widget.initialPreferences;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.62,
        ),
        child: SingleChildScrollView(
          key: const Key('novel-reader-display-settings-sheet'),
          padding: const EdgeInsets.only(bottom: 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ReaderSheetTitle(title: l10n.novelDisplaySettings),
              _SettingsSection(
                children: [
                  ListTile(
                    key: const Key('novel-reader-font-selector'),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                    title: Text(l10n.fontSelectorTitle),
                    subtitle: Text(
                      _draft.fontFamily == FontIdentity.system
                          ? l10n.fontSelectorSystemDefault
                          : l10n.novelCustomFont,
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: _isChoosingFont ? null : _chooseFont,
                  ),
                  _SettingsSlider(
                    key: const Key('novel-reader-font-size-slider'),
                    label: l10n.novelFontSize,
                    value: _draft.fontSize,
                    min: 10,
                    max: 50,
                    displayValue: _draft.fontSize.toStringAsFixed(1),
                    onChanged: (value) => _applyPreferences(
                      _draft.copyWith(fontSize: _snap(value, 0.5)),
                    ),
                  ),
                  _SettingsSlider(
                    key: const Key('novel-reader-line-height-slider'),
                    label: l10n.novelLineSpacing,
                    value: _draft.lineHeight,
                    min: 1.2,
                    max: 2.4,
                    displayValue: _draft.lineHeight.toStringAsFixed(1),
                    onChanged: (value) => _applyPreferences(
                      _draft.copyWith(lineHeight: _snap(value, 0.05)),
                    ),
                  ),
                  _SettingsSlider(
                    key: const Key('novel-reader-page-padding-slider'),
                    label: l10n.novelPagePadding,
                    value: _draft.pagePadding,
                    min: NovelReaderSpacing.minimumPagePadding,
                    max: NovelReaderSpacing.maximumPagePadding,
                    displayValue: _draft.pagePadding.toStringAsFixed(0),
                    onChanged: (value) => _applyPreferences(
                      _draft.copyWith(pagePadding: _snap(value, 1)),
                    ),
                  ),
                ],
              ),
              _SettingsSection(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 6, 20, 0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(l10n.novelPageEffect),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          children: [
                            for (final effect in NovelReaderPageEffect.values)
                              ChoiceChip(
                                key: Key(
                                  'novel-reader-page-effect-${effect.name}',
                                ),
                                label: Text(
                                  NovelTextResolver.pageEffect(
                                    l10n,
                                    effect,
                                  ),
                                ),
                                selected: _draft.pageEffect == effect,
                                onSelected: (_) => _applyPreferences(
                                  _draft.copyWith(pageEffect: effect),
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  ],
              ),
              _SettingsSection(
                children: [
                  SwitchListTile.adaptive(
                    key: const Key('novel-reader-safe-area-switch'),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                    title: Text(l10n.novelSafeContent),
                    value: _draft.safeAreaEnabled,
                    onChanged: (value) => _applyPreferences(
                      _draft.copyWith(safeAreaEnabled: value),
                    ),
                  ),
                  Consumer(
                    builder: (context, ref, _) {
                      final dock = ref.watch(
                        novelChapterInteractionsDockControllerProvider,
                      );
                      return SwitchListTile.adaptive(
                        key: const Key(
                          'novel-reader-chapter-interactions-dock-switch',
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 20,
                        ),
                        title: Text(l10n.novelChapterInteractionsDockSetting),
                        value: dock.value?.enabled ?? true,
                        onChanged: dock.value == null
                            ? null
                            : (enabled) {
                                unawaited(() async {
                                  final saved = await ref
                                      .read(
                                        novelChapterInteractionsDockControllerProvider
                                            .notifier,
                                      )
                                      .setEnabled(enabled);
                                  if (!saved && context.mounted) {
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text(
                                          AppLocalizations.of(
                                            context,
                                          ).novelChapterInteractionsSettingSaveFailed,
                                        ),
                                      ),
                                    );
                                  }
                                }());
                              },
                      );
                    },
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _applyPreferences(NovelReaderPreferences next) {
    if (next == _draft) {
      return;
    }
    setState(() {
      _draft = next;
    });
    widget.onPreferencesChanged(next);
  }

  Future<void> _chooseFont() async {
    if (_isChoosingFont) return;
    final request = ++_fontRequest;
    setState(() => _isChoosingFont = true);
    try {
      final selected = await showBodyFontSelector(
        context: context,
        initialFontId: _draft.fontFamily,
        previewStyle: (widget.fontPreviewStyle ?? const TextStyle()).copyWith(
          fontSize: _draft.fontSize,
          height: _draft.lineHeight,
        ),
      );
      if (!mounted || request != _fontRequest || selected == null) return;
      _applyPreferences(_draft.copyWith(fontFamily: selected.id));
    } finally {
      if (mounted && request == _fontRequest) {
        setState(() => _isChoosingFont = false);
      }
    }
  }

  @override
  void dispose() {
    _fontRequest++;
    super.dispose();
  }

  double _snap(double value, double step) {
    return (value / step).roundToDouble() * step;
  }
}

class _SettingsSection extends StatelessWidget {
  const _SettingsSection({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }
}

class _SettingsSlider extends StatelessWidget {
  const _SettingsSlider({
    super.key,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.displayValue,
    required this.onChanged,
  });

  final String label;
  final double value;
  final double min;
  final double max;
  final String displayValue;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
      child: Row(
        children: [
          SizedBox(width: 88, child: Text(label)),
          Expanded(
            child: Slider(
              value: value.clamp(min, max).toDouble(),
              min: min,
              max: max,
              onChanged: onChanged,
            ),
          ),
          SizedBox(
            width: 44,
            child: Text(
              displayValue,
              textAlign: TextAlign.right,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }
}
