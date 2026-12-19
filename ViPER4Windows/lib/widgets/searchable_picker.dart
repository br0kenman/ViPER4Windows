import 'package:fluent_ui/fluent_ui.dart';
import 'package:viper4windows/services/ddc_database_service.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/widgets/locked_text_width.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';

/// Opens the unified virtualized file picker dialog (used by
/// [SearchableFileSelector], `DdcToolboxScreen`, and `ConvolverStudioScreen`)
/// supporting continuous 60 fps scrolling across 5,000+ files with instant
/// cached search, active-item auto-scroll, and optional Built-in Headphone DDC
/// Database tab without pagination.
Future<void> showFilePickerDialog(
  BuildContext context, {
  required String title,
  required String selectedItem,
  required List<String> items,
  String emptyLabel = 'None',
  required ValueChanged<String> onSelected,
  Future<void> Function(BuiltInDdcEntry entry)? onSelectBuiltInDdc,
  VoidCallback? onOpenFolder,
  bool showClearAction = true,
  bool isLoading = false,
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (_) => _SearchablePickerDialog(
      title: title,
      selectedItem: selectedItem,
      items: items,
      emptyLabel: emptyLabel,
      onSelected: onSelected,
      onSelectBuiltInDdc: onSelectBuiltInDdc,
      onOpenFolder: onOpenFolder,
      showClearAction: showClearAction,
      isLoading: isLoading,
    ),
  );
}

/// High-performance virtualized file selector replacing giant 5,000+ item
/// `ComboBox` / `DropDownButton` menus.
///
/// Renders in O(1) inside cards and opens a continuous virtualized
/// `ListView.builder` dialog (zero pagination) with instant cached search,
/// active-item auto-locate, and optional Built-in Headphone DDC Database tab.
class SearchableFileSelector extends StatelessWidget {
  final String title;
  final String selectedItem;
  final List<String> items;
  final String emptyLabel;
  final ValueChanged<String> onSelected;
  final Future<void> Function(BuiltInDdcEntry entry)? onSelectBuiltInDdc;
  final VoidCallback? onOpenFolder;
  final bool showClearAction;
  final bool isLoading;

  const SearchableFileSelector({
    super.key,
    required this.title,
    required this.selectedItem,
    required this.items,
    this.emptyLabel = 'None',
    required this.onSelected,
    this.onSelectBuiltInDdc,
    this.onOpenFolder,
    this.showClearAction = true,
    this.isLoading = false,
  });

  void _step(int delta) {
    if (items.isEmpty) return;
    final idx = items.indexOf(selectedItem);
    final nextIdx = idx < 0
        ? (delta > 0 ? 0 : items.length - 1)
        : (idx + delta) % items.length;
    onSelected(items[nextIdx < 0 ? nextIdx + items.length : nextIdx]);
  }

  @override
  Widget build(BuildContext context) {
    final hasSelection = selectedItem.isNotEmpty;
    final currentIdx = hasSelection ? items.indexOf(selectedItem) : -1;
    final showLoading = isLoading && items.isEmpty && !hasSelection;

    final maxDigits = '8' * items.length.toString().length;

    return Row(
      children: [
        // Previous item (focusEnabled: false prevents Scrollable.ensureVisible jumps!)
        _buildStepButton(
          tooltip: 'Previous',
          icon: FluentIcons.chevron_left,
          onPressed: items.isNotEmpty ? () => _step(-1) : null,
        ),
        const SizedBox(width: 4),
        // Uniform neutral selector button
        Expanded(
          child: HoverButton(
            focusEnabled: false,
            onPressed: () => _openDialog(context),
            builder: (context, states) {
              final hovered = states.isHovered;
              return Container(
                height: 32,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: hovered
                      ? AppColors.buttonActive
                      : AppColors.recessedSurface,
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(
                    color: hovered ? AppColors.hairlineHover : AppColors.hairline,
                  ),
                ),
                child: LayoutBuilder(
                  builder: (ctx, box) {
                    const counterStyle = TextStyle(
                      fontFamily: 'Consolas',
                      fontSize: 10.5,
                      fontFeatures: [FontFeature.tabularFigures()],
                    );
                    final double counterW = items.isNotEmpty
                        ? LockedTextWidth.measureMaxWidth(
                            ctx,
                            ['$maxDigits/$maxDigits'],
                            counterStyle,
                          )
                        : 0.0;
                    // Hide non-essential count badge only when squeezed into an
                    // ultra-narrow container (e.g. 150%+ DPI tight slots) so
                    // this Row can never RenderFlex-overflow.
                    final bool showCounter =
                        items.isNotEmpty && box.maxWidth >= counterW + 64.0;
                    return Row(
                      children: [
                        Icon(
                          FluentIcons.search,
                          size: 12,
                          color: AppColors.subtitleText,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            hasSelection
                                ? selectedItem
                                : (showLoading
                                      ? 'Loading library...'
                                      : emptyLabel),
                            overflow: TextOverflow.ellipsis,
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: hasSelection
                                  ? FontWeight.w500
                                  : FontWeight.w400,
                              color: hasSelection
                                  ? AppColors.enabledText
                                  : AppColors.disabledText,
                            ),
                          ),
                        ),
                        if (showCounter)
                          Padding(
                            padding: const EdgeInsets.only(left: 6),
                            child: LockedTextWidth(
                              sizerSamples: ['$maxDigits/$maxDigits'],
                              alignment: Alignment.centerRight,
                              style: counterStyle,
                              child: Text(
                                currentIdx >= 0
                                    ? '${currentIdx + 1}/${items.length}'
                                    : '${items.length}',
                                maxLines: 1,
                                softWrap: false,
                                style: counterStyle.copyWith(
                                  color: AppColors.disabledText,
                                ),
                              ),
                            ),
                          ),
                        const SizedBox(width: 6),
                        Icon(
                          FluentIcons.chevron_down,
                          size: 10,
                          color: AppColors.subtitleText,
                        ),
                      ],
                    );
                  },
                ),
              );
            },
          ),
        ),
        const SizedBox(width: 4),
        // Next item (focusEnabled: false prevents Scrollable.ensureVisible jumps!)
        _buildStepButton(
          tooltip: 'Next',
          icon: FluentIcons.chevron_right,
          onPressed: items.isNotEmpty ? () => _step(1) : null,
        ),
      ],
    );
  }

  Widget _buildStepButton({
    required String tooltip,
    required IconData icon,
    required VoidCallback? onPressed,
  }) {
    final enabled = onPressed != null;
    return Tooltip(
      message: tooltip,
      child: SizedBox(
        width: 32,
        height: 32,
        child: HoverButton(
          focusEnabled: false,
          onPressed: onPressed,
          builder: (context, states) {
            final pressed = enabled && states.isPressed;
            final hovered = enabled && states.isHovered;
            return Container(
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: pressed
                    ? AppColors.accent.withValues(alpha: 0.18)
                    : (hovered ? AppColors.buttonActive : Colors.transparent),
                borderRadius: BorderRadius.circular(4),
                border: Border.all(
                  color: pressed
                      ? AppColors.accent.withValues(alpha: 0.65)
                      : (hovered ? AppColors.hairlineHover : Colors.transparent),
                ),
              ),
              child: Icon(
                icon,
                size: 12,
                color: enabled ? AppColors.enabledText : AppColors.disabledText,
              ),
            );
          },
        ),
      ),
    );
  }

  Future<void> _openDialog(BuildContext context) {
    return showFilePickerDialog(
      context,
      title: title,
      selectedItem: selectedItem,
      items: items,
      emptyLabel: emptyLabel,
      onSelected: onSelected,
      onSelectBuiltInDdc: onSelectBuiltInDdc,
      onOpenFolder: onOpenFolder,
      showClearAction: showClearAction,
      isLoading: isLoading,
    );
  }
}

class _SearchablePickerDialog extends StatefulWidget {
  final String title;
  final String selectedItem;
  final List<String> items;
  final String emptyLabel;
  final ValueChanged<String> onSelected;
  final Future<void> Function(BuiltInDdcEntry entry)? onSelectBuiltInDdc;
  final VoidCallback? onOpenFolder;
  final bool showClearAction;
  final bool isLoading;

  const _SearchablePickerDialog({
    required this.title,
    required this.selectedItem,
    required this.items,
    required this.emptyLabel,
    required this.onSelected,
    this.onSelectBuiltInDdc,
    this.onOpenFolder,
    this.showClearAction = true,
    this.isLoading = false,
  });

  @override
  State<_SearchablePickerDialog> createState() =>
      _SearchablePickerDialogState();
}

class _SearchablePickerDialogState extends State<_SearchablePickerDialog> {
  static const double _localRowHeight = 34.0;
  final TextEditingController _searchController = TextEditingController();
  late final ScrollController _localScrollController;
  final ScrollController _builtInScrollController = ScrollController();

  String _query = '';
  int _tab = 0; // 0 = Local files, 1 = Built-in JDSP DDC DB

  List<BuiltInDdcEntry>? _builtInEntries;
  List<String> _lowerBuiltIn = const [];
  bool _loadingBuiltIn = false;
  bool _applyingBuiltIn = false;

  // Cached lowercase & filtered results (instant <0.4 ms search across 5,500+ items)
  List<String>? _cachedSourceItems;
  List<String> _lowerItems = const [];
  String? _cachedLocalQuery;
  List<int> _filteredLocalIndices = const [];
  String? _cachedBuiltInQuery;
  List<BuiltInDdcEntry> _filteredBuiltIn = const [];

  @override
  void initState() {
    super.initState();
    _ensureLocalCache('');
    final idx = widget.selectedItem.isNotEmpty
        ? widget.items.indexOf(widget.selectedItem)
        : -1;
    if (idx >= 0) {
      final initialOffset = (idx * _localRowHeight - 140.0).clamp(
        0.0,
        double.infinity,
      );
      _localScrollController = ScrollController(
        initialScrollOffset: initialOffset,
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _jumpToSelected(animate: false);
      });
    } else {
      _localScrollController = ScrollController();
    }
  }

  void _ensureLocalCache(String normalizedQuery) {
    if (!identical(_cachedSourceItems, widget.items)) {
      _cachedSourceItems = widget.items;
      _lowerItems = [for (final s in widget.items) s.toLowerCase()];
      _cachedLocalQuery = null;
    }
    if (_cachedLocalQuery == normalizedQuery) return;
    _cachedLocalQuery = normalizedQuery;
    if (normalizedQuery.isEmpty) {
      _filteredLocalIndices = List<int>.generate(widget.items.length, (i) => i);
    } else {
      final hits = <int>[];
      for (int i = 0; i < _lowerItems.length; i++) {
        if (_lowerItems[i].contains(normalizedQuery)) {
          hits.add(i);
        }
      }
      _filteredLocalIndices = hits;
    }
  }

  void _ensureBuiltInCache(String normalizedQuery) {
    final entries = _builtInEntries ?? const <BuiltInDdcEntry>[];
    if (_cachedBuiltInQuery == normalizedQuery &&
        _lowerBuiltIn.length == entries.length) {
      return;
    }
    _cachedBuiltInQuery = normalizedQuery;
    if (normalizedQuery.isEmpty) {
      _filteredBuiltIn = entries;
    } else {
      final hits = <BuiltInDdcEntry>[];
      for (int i = 0; i < entries.length; i++) {
        if (_lowerBuiltIn[i].contains(normalizedQuery)) {
          hits.add(entries[i]);
        }
      }
      _filteredBuiltIn = hits;
    }
  }

  void _jumpToSelected({bool animate = true}) {
    if (!mounted) return;
    final idx = widget.selectedItem.isNotEmpty
        ? widget.items.indexOf(widget.selectedItem)
        : -1;
    if (idx < 0) return;

    final needsReset = _query.trim().isNotEmpty || _tab != 0;
    if (needsReset) {
      if (_query.trim().isNotEmpty) {
        _searchController.clear();
      }
      setState(() {
        _query = '';
        _tab = 0;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _scrollLocalRowIntoView(idx, animate: animate);
      });
      return;
    }
    _scrollLocalRowIntoView(idx, animate: animate);
  }

  void _scrollLocalRowIntoView(int rowIdx, {bool animate = true}) {
    if (!mounted || !_localScrollController.hasClients || rowIdx < 0) return;
    final pos = _localScrollController.position;
    final viewport = pos.viewportDimension > 0 ? pos.viewportDimension : 360.0;
    final target =
        (rowIdx * _localRowHeight - (viewport - _localRowHeight) * 0.5).clamp(
          0.0,
          pos.maxScrollExtent,
        );
    if (animate) {
      _localScrollController.animateTo(
        target,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
      );
    } else {
      _localScrollController.jumpTo(target);
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    _localScrollController.dispose();
    _builtInScrollController.dispose();
    super.dispose();
  }

  Future<void> _loadBuiltInDb() async {
    if (_builtInEntries != null || _loadingBuiltIn) return;
    setState(() => _loadingBuiltIn = true);
    final entries = await DdcDatabaseService.instance.loadEntries();
    if (mounted) {
      setState(() {
        _builtInEntries = entries;
        _lowerBuiltIn = [for (final e in entries) e.displayName.toLowerCase()];
        _cachedBuiltInQuery = null;
        _loadingBuiltIn = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final q = _query.trim().toLowerCase();
    _ensureLocalCache(q);
    _ensureBuiltInCache(q);

    final hasBuiltInTab = widget.onSelectBuiltInDdc != null;
    final selectedIdx = widget.selectedItem.isNotEmpty
        ? widget.items.indexOf(widget.selectedItem)
        : -1;
    final totalLocal = _filteredLocalIndices.length;
    final totalBuiltIn = _filteredBuiltIn.length;

    return ContentDialog(
      constraints: const BoxConstraints(maxWidth: 620, maxHeight: 580),
      title: Row(
        children: [
          Expanded(
            child: Text(
              widget.title,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: AppColors.enabledText,
              ),
            ),
          ),
          if (hasBuiltInTab) ...[
            _tabChip('My Files (${widget.items.length})', 0),
            const SizedBox(width: 6),
            _tabChip('Headphone DB', 1),
          ],
          if (widget.onOpenFolder != null) ...[
            const SizedBox(width: 6),
            Tooltip(
              message: 'Open folder in Explorer',
              child: IconButton(
                key: const ValueKey('picker_open_folder_btn'),
                icon: const Icon(FluentIcons.folder_open, size: 13),
                onPressed: widget.onOpenFolder,
              ),
            ),
          ],
        ],
      ),
      content: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: TextBox(
                  key: const ValueKey('picker_search_box'),
                  controller: _searchController,
                  autofocus: true,
                  placeholder: _tab == 0
                      ? 'Search ${widget.items.length} files...'
                      : 'Search built-in JDSP headphone database (Sony, Sennheiser, Moondrop...)...',
                  prefix: const Padding(
                    padding: EdgeInsets.only(left: 10),
                    child: Icon(FluentIcons.search, size: 13),
                  ),
                  suffix: _query.isNotEmpty
                      ? IconButton(
                          key: const ValueKey('picker_search_clear'),
                          icon: const Icon(FluentIcons.clear, size: 11),
                          onPressed: () {
                            _searchController.clear();
                            setState(() => _query = '');
                            if (_tab == 0 && selectedIdx >= 0) {
                              WidgetsBinding.instance.addPostFrameCallback((_) {
                                _jumpToSelected(animate: false);
                              });
                            }
                          },
                        )
                      : null,
                  onChanged: (v) {
                    final trimmed = v.trim();
                    setState(() => _query = v);
                    if (trimmed.isNotEmpty) {
                      if (_localScrollController.hasClients) {
                        _localScrollController.jumpTo(0.0);
                      }
                      if (_builtInScrollController.hasClients) {
                        _builtInScrollController.jumpTo(0.0);
                      }
                    } else if (_tab == 0 && selectedIdx >= 0) {
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        _jumpToSelected(animate: false);
                      });
                    }
                  },
                ),
              ),
              if (_tab == 0 && selectedIdx >= 0) ...[
                const SizedBox(width: 6),
                Tooltip(
                  message: 'Scroll to active item (#${selectedIdx + 1})',
                  child: StudioPressable(
                    key: const ValueKey('picker_local_locate'),
                    semanticLabel: 'Locate active item #${selectedIdx + 1}',
                    borderRadius: const BorderRadius.all(Radius.circular(2.5)),
                    onPressed: () => _jumpToSelected(animate: true),
                    builder: (context, hovered, pressed, focused) {
                      return Container(
                        height: 30,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: AppColors.accent.withValues(
                            alpha: hovered ? 0.22 : 0.14,
                          ),
                          borderRadius: BorderRadius.circular(2.5),
                          border: Border.all(
                            color: focused
                                ? AppColors.accent
                                : AppColors.accent.withValues(alpha: 0.45),
                          ),
                        ),
                        child: Text(
                          'Locate #${selectedIdx + 1}',
                          style: TextStyle(
                            fontFamily: 'Consolas',
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            color: AppColors.accentText,
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 8),
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                color: AppColors.recessedSurface,
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: AppColors.hairline),
              ),
              child: _tab == 0
                  ? _buildLocalList(_filteredLocalIndices)
                  : _buildBuiltInList(_filteredBuiltIn),
            ),
          ),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerRight,
            child: Text(
              _tab == 0
                  ? (q.isEmpty
                        ? '$totalLocal items'
                        : '$totalLocal / ${widget.items.length} matches')
                  : '$totalBuiltIn headphone profiles',
              key: const ValueKey('picker_item_count'),
              style: TextStyle(
                fontFamily: 'Consolas',
                fontSize: 10.5,
                color: AppColors.subtitleText,
              ),
            ),
          ),
        ],
      ),
      actions: [
        if (widget.showClearAction)
          Button(
            onPressed: () {
              widget.onSelected('');
              Navigator.of(context).pop();
            },
            child: Text('Clear (${widget.emptyLabel})'),
          ),
        Button(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Close'),
        ),
      ],
    );
  }

  Widget _tabChip(String label, int idx) {
    final active = _tab == idx;
    return StudioPressable(
      semanticLabel: label,
      selected: active,
      borderRadius: const BorderRadius.all(Radius.circular(2.5)),
      onPressed: () {
        setState(() => _tab = idx);
        if (idx == 1) _loadBuiltInDb();
      },
      builder: (context, hovered, pressed, focused) {
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: active
                ? AppColors.accent.withValues(alpha: 0.18)
                : (hovered ? AppColors.surfaceHover : AppColors.buttonNormal),
            borderRadius: BorderRadius.circular(2.5),
            border: Border.all(
              color: focused
                  ? AppColors.accent
                  : (active
                        ? AppColors.accent.withValues(alpha: 0.5)
                        : (hovered ? AppColors.hairlineHover : AppColors.hairline)),
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: active ? AppColors.enabledText : AppColors.subtitleText,
            ),
          ),
        );
      },
    );
  }

  Widget _buildLocalList(List<int> indices) {
    if (widget.isLoading && widget.items.isEmpty) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ProgressRing(),
            SizedBox(height: 10),
            Text('Loading files...', style: TextStyle(fontSize: 12)),
          ],
        ),
      );
    }
    if (indices.isEmpty) {
      return Center(
        child: Text(
          widget.items.isEmpty
              ? 'No files imported yet. Click Import to add files.'
              : 'No matches for "$_query"',
          style: TextStyle(fontSize: 12, color: AppColors.disabledText),
        ),
      );
    }

    return ListView.builder(
      controller: _localScrollController,
      itemCount: indices.length,
      itemExtent: _localRowHeight,
      itemBuilder: (context, index) {
        final globalIdx = indices[index];
        final item = widget.items[globalIdx];
        final isSelected = item == widget.selectedItem;
        return HoverButton(
          onPressed: () {
            widget.onSelected(item);
            Navigator.of(context).pop();
          },
          builder: (context, states) {
            return Container(
              padding: const EdgeInsets.only(right: 12),
              decoration: BoxDecoration(
                color: isSelected
                    ? AppColors.accent.withValues(alpha: 0.16)
                    : states.isHovered
                        ? Colors.white.withValues(alpha: 0.04)
                        : Colors.transparent,
                border: Border(
                  left: BorderSide(
                    color: isSelected ? AppColors.accent : Colors.transparent,
                    width: 3.0,
                  ),
                ),
              ),
              child: Row(
                children: [
                  const SizedBox(width: 7),
                  SizedBox(
                    width: 44,
                    child: Text(
                      '#${globalIdx + 1}',
                      style: TextStyle(
                        fontFamily: 'Consolas',
                        fontSize: 10.0,
                        color: isSelected
                            ? AppColors.accentText
                            : AppColors.disabledText,
                      ),
                    ),
                  ),
                  if (isSelected)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Icon(
                        FluentIcons.check_mark,
                        size: 11,
                        color: AppColors.accent,
                      ),
                    ),
                  Expanded(
                    child: Text(
                      item,
                      overflow: TextOverflow.ellipsis,
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight:
                            isSelected ? FontWeight.w600 : FontWeight.w400,
                        color: isSelected
                            ? AppColors.enabledText
                            : AppColors.subtitleText,
                      ),
                    ),
                  ),
                  if (isSelected)
                    Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: Text(
                        'ACTIVE',
                        style: TextStyle(
                          fontFamily: 'Consolas',
                          fontSize: 9.0,
                          fontWeight: FontWeight.w700,
                          color: AppColors.accentText,
                        ),
                      ),
                    ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildBuiltInList(List<BuiltInDdcEntry> entries) {
    if (_loadingBuiltIn) {
      return const Center(child: ProgressRing());
    }
    if (entries.isEmpty) {
      return Center(
        child: Text(
          'No headphone profiles matched "$_query"',
          style: TextStyle(fontSize: 12, color: AppColors.disabledText),
        ),
      );
    }

    return ListView.builder(
      controller: _builtInScrollController,
      itemCount: entries.length,
      itemExtent: 36,
      itemBuilder: (context, index) {
        final entry = entries[index];
        return HoverButton(
          onPressed: _applyingBuiltIn
              ? null
              : () async {
                  _applyingBuiltIn = true;
                  final nav = Navigator.of(context);
                  try {
                    await widget.onSelectBuiltInDdc?.call(entry);
                  } finally {
                    _applyingBuiltIn = false;
                  }
                  if (mounted && nav.canPop()) {
                    nav.pop();
                  }
                },
          builder: (context, states) {
            return Container(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              color: states.isHovered
                  ? Colors.white.withValues(alpha: 0.05)
                  : Colors.transparent,
              child: Row(
                children: [
                  SizedBox(
                    width: 44,
                    child: Text(
                      '#${index + 1}',
                      style: TextStyle(
                        fontFamily: 'Consolas',
                        fontSize: 10.0,
                        color: AppColors.disabledText,
                      ),
                    ),
                  ),
                  Icon(
                    FluentIcons.headset,
                    size: 12,
                    color: AppColors.accentSoft,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      entry.displayName,
                      overflow: TextOverflow.ellipsis,
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.enabledText,
                      ),
                    ),
                  ),
                  Text(
                    'Apply',
                    style: TextStyle(
                      fontSize: 10.5,
                      color: AppColors.accentSoft,
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }
}
