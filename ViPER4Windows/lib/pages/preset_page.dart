import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:fluent_ui/fluent_ui.dart';
import 'package:provider/provider.dart';
import 'package:viper4windows/l10n/app_localizations.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/services/profile_file_manager.dart';
import 'package:viper4windows/services/studio_backup_service.dart';
import 'package:viper4windows/services/v4a_preset_converter.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/utils/folder_launcher.dart';
import 'package:viper4windows/widgets/glass_card.dart';
import 'package:viper4windows/widgets/locked_text_width.dart';
import 'package:viper4windows/widgets/rack_grid.dart';
import 'package:viper4windows/widgets/searchable_picker.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';

class PresetPage extends StatefulWidget {
  const PresetPage({super.key});

  @override
  State<PresetPage> createState() => _PresetPageState();
}

class _PresetPageState extends State<PresetPage> {
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _listFilterController = TextEditingController();
  final TextEditingController _appExeController = TextEditingController();
  final ScrollController _libraryScrollController = ScrollController();
  String _selectedRulePreset = '';
  String _listQuery = '';
  String _lastSyncedPresetName = '';
  String _lastPrefetchSignature = '';
  Timer? _scrollPrefetchTimer;
  ViperState? _attachedState;

  // Cached lowercase + filtered global indices (O(1) on unchanged builds)
  List<String>? _cachedPresetsRef;
  List<String> _lowerPresets = const [];
  String? _cachedQuery;
  List<int> _filteredIndices = const [];

  bool _convertingV4a = false;
  bool _deduping = false;
  bool _backupBusy = false;
  bool _copyCompanionAssets = true;
  V4aBatchConversionReport? _lastConversionReport;
  V4aDedupeReport? _lastDedupeReport;

  static const double _presetRowHeight = 40.0;

  @override
  void initState() {
    super.initState();
    _libraryScrollController.addListener(_onLibraryScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final state = context.read<ViperState>();
      state.refreshLiveAudioSessions();
      final autoCount = await state.autoTranslateDroppedV4aPresets();
      if (autoCount > 0 && mounted) {
        _toast(
          'Auto-translated $autoCount unique ViPER4Android preset(s) from Preset folder',
          InfoBarSeverity.success,
        );
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final state = Provider.of<ViperState>(context, listen: false);
    if (!identical(_attachedState, state)) {
      _attachedState?.removeListener(_onStateChanged);
      _attachedState = state;
      state.addListener(_onStateChanged);
      _syncActivePresetPageIfNeeded(state, animate: false, callSetState: false);
    }
  }

  @override
  void dispose() {
    _scrollPrefetchTimer?.cancel();
    _libraryScrollController.removeListener(_onLibraryScroll);
    _attachedState?.removeListener(_onStateChanged);
    _nameController.dispose();
    _listFilterController.dispose();
    _appExeController.dispose();
    _libraryScrollController.dispose();
    super.dispose();
  }

  void _onLibraryScroll() {
    final state = _attachedState;
    if (!mounted || state == null || state.fileManager.isInMemory) return;
    _scrollPrefetchTimer?.cancel();
    _scrollPrefetchTimer = Timer(const Duration(milliseconds: 80), () {
      if (!mounted) return;
      _prefetchVisibleWindow(state, state.presetFiles);
    });
  }

  void _prefetchVisibleWindow(ViperState state, List<String> presets) {
    if (presets.isEmpty) return;
    _ensureFilterCache(presets, _listQuery.trim().toLowerCase());
    if (_filteredIndices.isEmpty) return;
    final total = _filteredIndices.length;
    final firstVisible = _libraryScrollController.hasClients
        ? (_libraryScrollController.offset / _presetRowHeight)
            .floor()
            .clamp(0, math.max(0, total - 1))
            .toInt()
        : 0;
    final winStart = math.max(0, firstVisible - 10);
    final winEnd = math.min(total, firstVisible + 40);
    if (winStart >= winEnd) return;

    final visibleNames = [
      for (int i = winStart; i < winEnd; i++) presets[_filteredIndices[i]],
    ];
    final sig =
        '${identityHashCode(presets)}|$winStart|$winEnd|${visibleNames.first}|${visibleNames.last}';
    if (sig == _lastPrefetchSignature) return;
    _lastPrefetchSignature = sig;
    unawaited(state.prefetchPresetInfo(visibleNames));
  }

  void _ensureFilterCache(List<String> presets, String normalizedQuery) {
    if (!identical(_cachedPresetsRef, presets)) {
      _cachedPresetsRef = presets;
      _lowerPresets = [for (final p in presets) p.toLowerCase()];
      _cachedQuery = null;
    }
    if (_cachedQuery == normalizedQuery) return;
    _cachedQuery = normalizedQuery;
    if (normalizedQuery.isEmpty) {
      _filteredIndices = List<int>.generate(presets.length, (i) => i);
    } else {
      final hits = <int>[];
      for (int i = 0; i < _lowerPresets.length; i++) {
        if (_lowerPresets[i].contains(normalizedQuery)) {
          hits.add(i);
        }
      }
      _filteredIndices = hits;
    }
  }

  void _onStateChanged() {
    final state = _attachedState;
    if (!mounted || state == null) return;
    _syncActivePresetPageIfNeeded(state, animate: true);
  }

  /// Keeps Preset Library's current page and scroll position strictly synchronized
  /// with `state.activePresetName` (matching ViPER-DDC and Convolver navigation!).
  void _syncActivePresetPageIfNeeded(
    ViperState state, {
    required bool animate,
    bool forceScroll = false,
    bool callSetState = true,
  }) {
    final active = state.activePresetName;
    final presets = state.presetFiles;
    if (active.isEmpty) {
      _lastSyncedPresetName = '';
      return;
    }
    if (presets.isEmpty) return;
    if (!forceScroll && active == _lastSyncedPresetName) return;

    final globalIdx = presets.indexOf(active);
    if (globalIdx < 0) return;

    _lastSyncedPresetName = active;
    final q = _listQuery.trim().toLowerCase();
    int targetPosInView = globalIdx;
    bool clearFilter = false;

    if (q.isNotEmpty) {
      if (active.toLowerCase().contains(q)) {
        _ensureFilterCache(presets, q);
        final filteredPos = _filteredIndices.indexOf(globalIdx);
        if (filteredPos >= 0) {
          targetPosInView = filteredPos;
        } else {
          clearFilter = true;
        }
      } else {
        clearFilter = true;
      }
    }

    final clearChanged = clearFilter;
    if (clearFilter) {
      _listFilterController.clear();
      if (callSetState) {
        setState(() => _listQuery = '');
      } else {
        _listQuery = '';
      }
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollPresetRowIntoView(
        targetPosInView,
        animate: animate,
        forceScroll: forceScroll || clearChanged,
      );
    });
  }

  void _scrollPresetRowIntoView(
    int localIdx, {
    required bool animate,
    required bool forceScroll,
  }) {
    if (!mounted || !_libraryScrollController.hasClients || localIdx < 0) return;
    final pos = _libraryScrollController.position;
    final viewport = pos.viewportDimension > 0 ? pos.viewportDimension : 280.0;
    final rowTop = localIdx * _presetRowHeight;
    final rowBottom = rowTop + _presetRowHeight;

    // Avoid yanking the scroll position when the user clicks a row that is
    // already comfortably visible on screen.
    if (!forceScroll &&
        rowTop >= pos.pixels &&
        rowBottom <= pos.pixels + viewport) {
      return;
    }

    final target = (rowTop - (viewport - _presetRowHeight) * 0.5)
        .clamp(0.0, pos.maxScrollExtent);
    if (animate) {
      _libraryScrollController.animateTo(
        target,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
      );
    } else {
      _libraryScrollController.jumpTo(target);
    }
  }

  void _locateActivePreset(ViperState state) {
    final active = state.activePresetName;
    final presets = state.presetFiles;
    final globalIdx = active.isNotEmpty ? presets.indexOf(active) : -1;
    if (globalIdx < 0) return;

    if (_listQuery.trim().isNotEmpty) {
      _listFilterController.clear();
    }
    setState(() {
      _listQuery = '';
      _lastSyncedPresetName = active;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollPresetRowIntoView(globalIdx, animate: true, forceScroll: true);
    });
  }

  void _toast(String title, InfoBarSeverity severity, {String? content}) {
    if (!mounted) return;
    displayInfoBar(
      context,
      builder: (ctx, close) => InfoBar(
        title: Text(title),
        content: content != null ? Text(content) : null,
        severity: severity,
        action: IconButton(
          icon: const Icon(FluentIcons.clear),
          onPressed: close,
        ),
      ),
    );
  }

  void _loadAndAnnounce(ViperState state, S l, String name, {bool silent = false}) {
    if (name.isEmpty) return;
    final result = state.loadPreset(name);
    if (result >= 0 && !silent) {
      final target = result == 1 ? l.speaker : l.headphone;
      _toast(l.presetLoadedTo(name, target), InfoBarSeverity.success);
    }
  }

  void _confirmDeletePreset(ViperState state, S l, String name) {
    showDialog(
      context: context,
      builder: (ctx) => ContentDialog(
        constraints: const BoxConstraints(maxWidth: 360, maxHeight: 190),
        title: Text(l.delete),
        content: Text('Delete preset "$name"?'),
        actions: [
          Button(child: Text(l.cancel), onPressed: () => Navigator.pop(ctx)),
          FilledButton(
            onPressed: () {
              state.deletePreset(name);
              Navigator.pop(ctx);
            },
            child: Text(l.delete),
          ),
        ],
      ),
    );
  }

  void _showRenameDialog(ViperState state, S l, String oldName) {
    final controller = TextEditingController(text: oldName);
    void submitRename(BuildContext ctx) {
      final newName = controller.text.trim();
      if (newName.isNotEmpty && newName != oldName) {
        state.renamePreset(oldName, newName);
      }
      Navigator.pop(ctx);
    }

    showDialog(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => ContentDialog(
        constraints: const BoxConstraints(maxWidth: 380, maxHeight: 190),
        title: Text(l.presetRenameTitle),
        content: TextBox(
          controller: controller,
          placeholder: l.presetName,
          autofocus: true,
          onSubmitted: (_) => submitRename(ctx),
        ),
        actions: [
          Button(child: Text(l.cancel), onPressed: () => Navigator.pop(ctx)),
          FilledButton(
            onPressed: () => submitRename(ctx),
            child: Text(l.save),
          ),
        ],
      ),
    ).whenComplete(controller.dispose);
  }

  Future<void> _exportStudioBackup(ViperState state) async {
    if (_backupBusy) return;
    setState(() => _backupBusy = true);
    try {
      final now = DateTime.now();
      final stamp =
          '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}';
      final outPath = await FilePicker.saveFile(
        dialogTitle: 'Export Full Studio Backup (.zip)',
        fileName: 'ViPER4Windows_Backup_$stamp.zip',
        allowedExtensions: ['zip'],
        type: FileType.custom,
      );
      if (!mounted || outPath == null || outPath.trim().isEmpty) return;

      await state.saveSettings();
      final res = await StudioBackupService.exportBackup(outPath);
      if (!mounted) return;
      final kb = (res.archiveBytes / 1024.0).toStringAsFixed(1);
      final skippedNote = res.skippedCount > 0
          ? ' (${res.skippedCount} oversized/skipped)'
          : '';
      _toast(
        'Studio Backup exported ($kb KB)',
        InfoBarSeverity.success,
        content:
            'Saved ${res.presetCount} preset(s), ${res.deviceCount} endpoint profile(s)'
            '${res.includedSettings ? ", settings.json" : ""}'
            '${res.includedAutoEqProfiles ? ", AutoEq profiles" : ""}$skippedNote.',
      );
    } catch (e) {
      if (!mounted) return;
      final detail = e is FormatException
          ? e.message
          : 'Could not write backup archive. Verify destination permissions.';
      _toast('Backup export failed', InfoBarSeverity.error, content: detail);
    } finally {
      if (mounted) setState(() => _backupBusy = false);
    }
  }

  Future<void> _restoreStudioBackup(ViperState state) async {
    if (_backupBusy) return;
    setState(() => _backupBusy = true);
    try {
      final picked = await FilePicker.pickFiles(
        dialogTitle: 'Restore Full Studio Backup (.zip)',
        type: FileType.custom,
        allowedExtensions: ['zip'],
        allowMultiple: false,
      );
      final zipPath = picked?.files.firstOrNull?.path;
      if (!mounted || zipPath == null || zipPath.isEmpty) return;

      final confirmed = await showDialog<bool>(
        context: context,
        barrierDismissible: true,
        builder: (ctx) => ContentDialog(
          constraints: const BoxConstraints(maxWidth: 420, maxHeight: 230),
          title: const Text('Restore Studio Backup?'),
          content: const Text(
            'This will restore settings.json, custom Presets, per-endpoint profiles, and AutoEq Sound Profiles from the selected .zip archive and reload the DSP engine.',
          ),
          actions: [
            Button(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Restore Backup'),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;

      state.cancelPendingTimersForRestore();
      final res = await StudioBackupService.restoreBackup(zipPath);
      await state.reloadAfterBackupRestore();
      if (!mounted) return;
      _toast(
        'Studio Backup restored',
        InfoBarSeverity.success,
        content:
            'Restored ${res.presetCount} preset(s), ${res.deviceCount} endpoint profile(s)'
            '${res.restoredSettings ? ", settings.json" : ""}'
            '${res.restoredAutoEqProfiles ? ", AutoEq profiles" : ""}.',
      );
    } catch (e) {
      if (!mounted) return;
      final detail = e is FormatException
          ? e.message
          : 'Could not restore backup archive. Verify file integrity and permissions.';
      _toast('Backup restore failed', InfoBarSeverity.error, content: detail);
    } finally {
      if (mounted) setState(() => _backupBusy = false);
    }
  }

  Future<void> _importAndConvertFiles(ViperState state) async {
    final result = await FilePicker.pickFiles(
      dialogTitle: 'Import / Auto-Convert Preset (ViPER4Android 2.5 / 2.7 / JSON)',
      type: FileType.custom,
      allowedExtensions: ['json', 'xml', 'txt'],
      allowMultiple: true,
    );
    if (!mounted || result == null || result.files.isEmpty) return;

    setState(() => _convertingV4a = true);
    int convertedCount = 0;
    int duplicateCount = 0;
    int failedCount = 0;
    final formatCounts = <V4aPresetFormat, int>{};
    final recent = <V4aConvertedPreset>[];
    final errors = <String>[];

    try {
      // Index existing preset DSP fingerprints ONCE off the UI isolate instead
      // of re-scanning 3,600+ JSON files once per imported file!
      final existingFps =
          await V4aPresetConverter.loadExistingFingerprints(state.fileManager);
      for (final f in result.files) {
        final path = f.path;
        if (path == null) continue;
        final res = await V4aPresetConverter.convertAndSaveFile(
          path,
          state.fileManager,
          skipDuplicateContent: true,
          preloadedFingerprints: existingFps,
        ).catchError((Object e) {
          failedCount++;
          errors.add('${f.name}: $e');
          return V4aConvertedPreset(
            presetName: '',
            sourceFormat: V4aPresetFormat.unknown,
            state: ModeState(),
            masterEnabled: false,
          );
        });
        if (res.sourceFormat == V4aPresetFormat.unknown) continue;
        if (res.savedPath == null) {
          duplicateCount++;
        } else {
          convertedCount++;
          formatCounts[res.sourceFormat] =
              (formatCounts[res.sourceFormat] ?? 0) + 1;
          if (recent.length < 10) recent.add(res);
        }
      }
      await state.refreshFileListsAsync(onlyType: ProfileFileType.preset);
    } finally {
      if (mounted) {
        final destDir = state.fileManager.directoryPath(ProfileFileType.preset);
        setState(() {
          _convertingV4a = false;
          _lastConversionReport = V4aBatchConversionReport(
            convertedCount: convertedCount,
            skippedCount: duplicateCount,
            duplicateContentCount: duplicateCount,
            skippedEmptyCount: 0,
            failedCount: failedCount,
            copiedDdcCount: 0,
            copiedKernelCount: 0,
            destinationDir: destDir,
            formatCounts: formatCounts,
            recentConverted: recent,
            errors: errors,
          );
        });
        _toast(
          convertedCount > 0
              ? 'Converted $convertedCount unique preset(s) to AppData\\Preset'
              : (duplicateCount > 0
                  ? 'Skipped $duplicateCount duplicate preset(s) (identical DSP content already saved)'
                  : 'No valid presets converted'),
          convertedCount > 0 ? InfoBarSeverity.success : InfoBarSeverity.info,
          content: duplicateCount > 0 && convertedCount > 0
              ? '$duplicateCount content duplicate(s) skipped automatically'
              : (errors.isNotEmpty ? errors.first : null),
        );
      }
    }
  }

  Future<void> _batchConvertV4aFolder(ViperState state) async {
    final dirPath = await FilePicker.getDirectoryPath(
      dialogTitle: 'Select ViPER4Android Preset / Profile Folder to Auto-Convert',
    );
    if (!mounted || dirPath == null || dirPath.isEmpty) return;

    setState(() => _convertingV4a = true);
    try {
      final report = await state.batchConvertV4aFolder(
        dirPath,
        importCompanionAssets: _copyCompanionAssets,
      );
      if (!mounted) return;
      setState(() => _lastConversionReport = report);
      _toast(
        'Batch Converted ${report.convertedCount} unique preset(s)',
        report.convertedCount > 0 ? InfoBarSeverity.success : InfoBarSeverity.info,
        content:
            'Content Duplicates Skipped: ${report.duplicateContentCount}  •  Empty Stubs Skipped: ${report.skippedEmptyCount}  •  +DDC: ${report.copiedDdcCount}  •  +IR: ${report.copiedKernelCount}',
      );
    } catch (e) {
      _toast('Batch conversion failed', InfoBarSeverity.error, content: '$e');
    } finally {
      if (mounted) setState(() => _convertingV4a = false);
    }
  }

  Future<void> _deduplicatePresets(ViperState state) async {
    setState(() => _deduping = true);
    try {
      final report = await state.deduplicatePresets();
      if (!mounted) return;
      setState(() => _lastDedupeReport = report);
      final removedTotal = report.removedDuplicateCount + report.removedEmptyCount;
      _toast(
        removedTotal > 0
            ? 'Cleaned $removedTotal redundant preset(s); ${report.keptCount} unique presets remaining'
            : 'Library clean: all ${report.keptCount} presets have unique DSP content',
        InfoBarSeverity.success,
        content:
            'Duplicates removed: ${report.removedDuplicateCount}  •  Empty/All-OFF removed: ${report.removedEmptyCount}${report.repairedLegacyPanCount > 0 ? "  •  Legacy Pan fixed: ${report.repairedLegacyPanCount}" : ""}',
      );
    } catch (e) {
      _toast('Deduplication failed', InfoBarSeverity.error, content: '$e');
    } finally {
      if (mounted) setState(() => _deduping = false);
    }
  }

  Widget _badge(
    String label, {
    Color? color,
    List<String>? sizerSamples,
  }) {
    final c = color ?? AppColors.subtitleText;
    final textStyle = TextStyle(
      fontFamily: 'Consolas',
      fontSize: 10,
      fontWeight: FontWeight.w600,
      color: c,
    );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(2.5),
        border: Border.all(color: c.withValues(alpha: 0.35)),
      ),
      child: sizerSamples == null
          ? Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: textStyle,
            )
          : LockedTextWidth(
              sizerSamples: sizerSamples,
              style: textStyle,
              child: Text(
                label,
                maxLines: 1,
                softWrap: false,
                style: textStyle,
              ),
            ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ViperThemeScope.of(context);
    final state = context.watch<ViperState>();
    final l = S.of(context)!;
    final modeLabel = state.fxType == 0 ? l.headphone : l.speaker;
    final presets = state.presetFiles;
    final q = _listQuery.trim().toLowerCase();
    _ensureFilterCache(presets, q);

    final totalFiltered = _filteredIndices.length;
    final activeGlobalIdx = state.activePresetName.isNotEmpty
        ? presets.indexOf(state.activePresetName)
        : -1;

    // Prefetch disk metadata (Headphone/Speaker icon + timestamp) for ONLY
    // the visible viewport window in a background isolate (zero UI I/O!).
    if (totalFiltered > 0 && !state.fileManager.isInMemory) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _prefetchVisibleWindow(state, presets);
        }
      });
    }

    return ScaffoldPage.scrollable(
      padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
      children: [
        StudioPageHeader(
          title: l.pagePresets,
          subtitle:
              'Instant Prev/Next preset audition, snapshot library & ViPER4Android auto-converter',
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _badge('${presets.length} PRESETS', color: AppColors.accentText),
              const SizedBox(width: 6),
              _badge(
                modeLabel.toUpperCase(),
                sizerSamples: [l.headphone.toUpperCase(), l.speaker.toUpperCase()],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),

        // CARD 1: Active Preset Navigator (Prev / Search / Next) + Quick Save
        GlassCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    'Active Preset',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AppColors.enabledText,
                    ),
                  ),
                  const Spacer(),
                  Tooltip(
                    message:
                        'ON: apply any loaded preset directly to the currently active output ($modeLabel).\nOFF: route preset strictly to its saved Headphone/Speaker slot.',
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        LockedTextWidth(
                          sizerSamples: [
                            'Apply to ${l.headphone}',
                            'Apply to ${l.speaker}',
                          ],
                          alignment: Alignment.centerLeft,
                          style: const TextStyle(fontSize: 11),
                          child: Text(
                            'Apply to $modeLabel',
                            maxLines: 1,
                            softWrap: false,
                            style: TextStyle(
                              fontSize: 11,
                              color: AppColors.subtitleText,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        ToggleSwitch(
                          checked: state.applyPresetToCurrentMode,
                          onChanged: state.setApplyPresetToCurrentMode,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              // Shared Prev / Virtualized Picker / Next selector
              SearchableFileSelector(
                title: 'Select Preset (${presets.length})',
                selectedItem: state.activePresetName,
                items: presets,
                showClearAction: false,
                isLoading: state.isLoadingFileLists,
                emptyLabel: presets.isEmpty
                    ? 'No presets saved yet'
                    : 'Select or step with < Prev / Next >...',
                onSelected: (name) => _loadAndAnnounce(state, l, name, silent: true),
                onOpenFolder: state.fileManager.isInMemory
                    ? null
                    : () => FolderLauncher.openDirectory(
                          state.fileManager.directoryPath(
                            ProfileFileType.preset,
                          ),
                        ),
              ),
              const SizedBox(height: 10),
              Container(height: 1, color: AppColors.hairline.withValues(alpha: 0.6)),
              const SizedBox(height: 10),
              // Compact Save Snapshot + Import row
              Row(
                children: [
                  Expanded(
                    child: TextBox(
                      controller: _nameController,
                      placeholder: 'Save current $modeLabel DSP snapshot as...',
                      style: TextStyle(fontSize: 12.5, color: AppColors.enabledText),
                      onSubmitted: (_) {
                        final name = _nameController.text.trim();
                        if (name.isEmpty) return;
                        state.savePreset(name);
                        _nameController.clear();
                        _toast('Saved preset "$name"', InfoBarSeverity.success);
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () {
                      final name = _nameController.text.trim();
                      if (name.isEmpty) return;
                      state.savePreset(name);
                      _nameController.clear();
                      _toast('Saved preset "$name"', InfoBarSeverity.success);
                    },
                    child: Text(l.save),
                  ),
                  const SizedBox(width: 8),
                  Button(
                    onPressed: _convertingV4a ? null : () => _importAndConvertFiles(state),
                    child: Text(l.importBtn),
                  ),
                  const SizedBox(width: 8),
                  Tooltip(
                    message: 'Open Preset folder in Explorer',
                    child: Button(
                      key: const ValueKey('preset_open_folder_btn'),
                      onPressed: state.fileManager.isInMemory
                          ? null
                          : () => FolderLauncher.openDirectory(
                                state.fileManager.directoryPath(
                                  ProfileFileType.preset,
                                ),
                              ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(FluentIcons.folder_open, size: 12),
                          SizedBox(width: 5),
                          Text('Folder'),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),

        // CARD 1B: 1-Click Full Studio Backup & Restore (.zip)
        GlassCard(
          key: const ValueKey('studio_backup_card'),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Wrap(
            spacing: 10,
            runSpacing: 8,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Full Studio Backup & Restore (.zip)',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: AppColors.enabledText,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Packages settings.json, custom Presets, per-endpoint profiles, and AutoEq Sound Profiles into one portable archive.',
                    style: TextStyle(
                      fontSize: 10.5,
                      color: AppColors.subtitleText,
                    ),
                  ),
                ],
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Tooltip(
                    message:
                        'Export settings.json, Presets, Endpoint Profiles, and AutoEq Sound Profiles to a single .zip file',
                    child: Button(
                      key: const ValueKey('backup_export_btn'),
                      onPressed: (_backupBusy || state.fileManager.isInMemory)
                          ? null
                          : () => _exportStudioBackup(state),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(FluentIcons.archive, size: 12),
                          const SizedBox(width: 6),
                          LockedTextWidth(
                            sizerSamples: const [
                              'Export Backup (.zip)',
                              'Working...',
                            ],
                            style: const TextStyle(fontSize: 12),
                            alignment: Alignment.center,
                            child: Text(
                              _backupBusy ? 'Working...' : 'Export Backup (.zip)',
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Tooltip(
                    message:
                        'Restore a validated ViPER4Windows Studio Backup (.zip) archive',
                    child: Button(
                      key: const ValueKey('backup_restore_btn'),
                      onPressed: (_backupBusy || state.fileManager.isInMemory)
                          ? null
                          : () => _restoreStudioBackup(state),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(FluentIcons.history, size: 12),
                          SizedBox(width: 6),
                          Text('Restore Backup (.zip)'),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),

        // CARD 2: Continuous Virtualized Preset Library Browser (60 fps with 3,600+ presets, zero pages!)
        GlassCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 6,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Preset Library',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: AppColors.enabledText,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        q.isEmpty
                            ? '${presets.length} unique'
                            : '$totalFiltered / ${presets.length}',
                        style: TextStyle(
                          fontFamily: 'Consolas',
                          fontSize: 10.5,
                          color: AppColors.subtitleText,
                        ),
                      ),
                      if (activeGlobalIdx >= 0) ...[
                        const SizedBox(width: 8),
                        Tooltip(
                          message:
                              'Scroll to active preset (#${activeGlobalIdx + 1})',
                          child: StudioPressable(
                            key: const ValueKey('preset_lib_locate'),
                            semanticLabel: 'Locate active preset #${activeGlobalIdx + 1}',
                            borderRadius: const BorderRadius.all(Radius.circular(2.5)),
                            onPressed: () => _locateActivePreset(state),
                            builder: (context, hovered, pressed, focused) {
                              return Container(
                                height: 24,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                ),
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
                                  'Locate #${activeGlobalIdx + 1}',
                                  style: TextStyle(
                                    fontFamily: 'Consolas',
                                    fontSize: 10.0,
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
                  SizedBox(
                    width: 240,
                    height: 28,
                    child: TextBox(
                      key: const ValueKey('preset_lib_filter_box'),
                      controller: _listFilterController,
                      placeholder: 'Filter presets...',
                      style: TextStyle(fontSize: 11.5, color: AppColors.enabledText),
                      onChanged: (v) {
                        setState(() => _listQuery = v);
                        if (_libraryScrollController.hasClients) {
                          _libraryScrollController.jumpTo(0.0);
                        }
                      },
                      suffix: _listQuery.isNotEmpty
                          ? IconButton(
                              icon: const Icon(FluentIcons.clear, size: 10),
                              onPressed: () {
                                _listFilterController.clear();
                                setState(() => _listQuery = '');
                                if (activeGlobalIdx >= 0) {
                                  WidgetsBinding.instance.addPostFrameCallback((_) {
                                    _scrollPresetRowIntoView(
                                      activeGlobalIdx,
                                      animate: false,
                                      forceScroll: true,
                                    );
                                  });
                                }
                              },
                            )
                          : null,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (state.isLoadingFileLists && presets.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 22),
                  child: Center(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 16,
                          height: 16,
                          child: ProgressRing(strokeWidth: 2),
                        ),
                        SizedBox(width: 10),
                        Text('Loading preset library...', style: TextStyle(fontSize: 12)),
                      ],
                    ),
                  ),
                )
              else if (_filteredIndices.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 18),
                  child: Center(
                    child: Text(
                      presets.isEmpty ? l.selectPreset : 'No presets match "$_listQuery"',
                      style: TextStyle(fontSize: 12, color: AppColors.disabledText),
                    ),
                  ),
                )
              else
                Container(
                  height: (_filteredIndices.length * _presetRowHeight).clamp(80.0, 320.0),
                  decoration: BoxDecoration(
                    color: AppColors.recessedSurface,
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(color: AppColors.hairline),
                  ),
                  child: ListView.builder(
                    controller: _libraryScrollController,
                    itemCount: _filteredIndices.length,
                    itemExtent: _presetRowHeight,
                    itemBuilder: (ctx, i) {
                      final globalIdx = _filteredIndices[i];
                      return _buildPresetRow(state, l, presets[globalIdx], globalIdx);
                    },
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 10),

        // CARD 3: ViPER4Android Preset Auto-Translator & Deep Deduplicator
        _buildV4aConverterCard(state, l),
        const SizedBox(height: 10),

        // CARD 4: Per-App Auto-Profile Switching (collapsible to keep workspace clean)
        _buildAutoAppProfilesCard(state),
      ],
    );
  }

  Widget _buildPresetRow(ViperState state, S l, String name, int globalIdx) {
    final isActive = state.activePresetName == name;
    // Cache-only lookup; avoids synchronous disk reads during paint.
    final info = state.presetInfoCached(name);
    final isHeadphone = info?.isHeadphone ?? true;
    final stamp = info?.formattedUpdated ?? '';
    final tooltipText = info?.tooltipText ?? name;
    return Container(
      padding: const EdgeInsets.only(right: 10),
      decoration: BoxDecoration(
        color: isActive ? AppColors.accent.withValues(alpha: 0.14) : Colors.transparent,
        border: Border(
          left: BorderSide(
            color: isActive ? AppColors.accent : Colors.transparent,
            width: 3.0,
          ),
          bottom: BorderSide(color: AppColors.hairline.withValues(alpha: 0.45)),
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
                fontWeight: isActive ? FontWeight.w700 : FontWeight.w400,
                color: isActive ? AppColors.accentText : AppColors.disabledText,
              ),
            ),
          ),
          Icon(
            isHeadphone ? FluentIcons.headset : FluentIcons.volume2,
            size: 13,
            color: isActive ? AppColors.accentText : AppColors.subtitleText,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Tooltip(
              message: tooltipText,
              child: StudioPressable(
                semanticLabel: 'Load preset $name',
                onPressed: () => _loadAndAnnounce(state, l, name),
                builder: (context, hovered, pressed, focused) {
                  return Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      name,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: isActive ? FontWeight.w700 : FontWeight.w500,
                        decoration: focused ? TextDecoration.underline : null,
                        color: isActive || hovered
                            ? AppColors.accentText
                            : AppColors.enabledText,
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
          if (stamp.isNotEmpty) ...[
            const SizedBox(width: 8),
            Tooltip(
              message: tooltipText,
              child: Text(
                stamp,
                style: TextStyle(
                  fontFamily: 'Consolas',
                  fontSize: 10,
                  color: AppColors.disabledText,
                ),
              ),
            ),
            const SizedBox(width: 6),
          ],
          Tooltip(
            message: 'Load preset',
            child: IconButton(
              icon: Icon(FluentIcons.play, size: 12, color: AppColors.accent),
              onPressed: () => _loadAndAnnounce(state, l, name),
            ),
          ),
          Tooltip(
            message: 'Export preset (.json)',
            child: IconButton(
              icon: Icon(FluentIcons.save_as, size: 12, color: AppColors.subtitleText),
              onPressed: () async {
                try {
                  final fileName = name.endsWith('.json') ? name : '$name.json';
                  final srcPath = state.fileManager.filePath(fileName, ProfileFileType.preset);
                  final srcFile = File(srcPath);
                  if (!await srcFile.exists()) return;
                  final outPath = await FilePicker.saveFile(
                    dialogTitle: 'Export Preset',
                    fileName: fileName,
                    allowedExtensions: ['json'],
                    type: FileType.custom,
                  );
                  if (outPath != null) {
                    await srcFile.copy(outPath);
                  }
                } catch (e) {
                  if (!mounted) return;
                  displayInfoBar(
                    context,
                    builder: (_, close) => InfoBar(
                      title: const Text('Export failed'),
                      content: Text('$e'),
                      severity: InfoBarSeverity.error,
                      action: IconButton(
                        icon: const Icon(FluentIcons.clear),
                        onPressed: close,
                      ),
                    ),
                  );
                }
              },
            ),
          ),
          Tooltip(
            message: 'Rename',
            child: IconButton(
              icon: Icon(FluentIcons.edit, size: 12, color: AppColors.subtitleText),
              onPressed: () => _showRenameDialog(state, l, name),
            ),
          ),
          Tooltip(
            message: 'Delete',
            child: IconButton(
              icon: Icon(FluentIcons.delete, size: 12, color: AppColors.danger),
              onPressed: () => _confirmDeletePreset(state, l, name),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildV4aConverterCard(ViperState state, S l) {
    final destDir = state.fileManager.directoryPath(ProfileFileType.preset);
    final report = _lastConversionReport;
    final dedupe = _lastDedupeReport;

    return Expander(
          initiallyExpanded: true,
          headerShape: (open) => RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(
              top: const Radius.circular(3),
              bottom: open ? Radius.zero : const Radius.circular(3),
            ),
            side: BorderSide(color: AppColors.hairline),
          ),
          contentShape: (open) => RoundedRectangleBorder(
            borderRadius: const BorderRadius.vertical(bottom: Radius.circular(3)),
            side: BorderSide(color: AppColors.hairline),
          ),
          headerBackgroundColor: WidgetStateColor.resolveWith(
            (_) => AppColors.panelBackground,
          ),
          contentBackgroundColor: AppColors.panelBackground,
          header: Row(
            children: [
              Icon(FluentIcons.sync_occurence, size: 13, color: AppColors.accentText),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'ViPER4Android Preset Auto-Converter & Deep Deduplicator',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.enabledText,
                  ),
                ),
              ),
              _badge('2.5.0.5 / 2.7.x / JSON'),
            ],
          ),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Translates V4A 2.5.0.5 XML/TXT, 2.7.0.1 Legacy XML, 2.7.2+ XML & JSON v1/v2 into native presets with deep active-DSP content deduplication (skips identical presets even under different names and removes empty stubs).',
                style: TextStyle(fontSize: 11, color: AppColors.subtitleText),
              ),
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: AppColors.recessedSurface,
                  borderRadius: BorderRadius.circular(5),
                  border: Border.all(color: AppColors.hairline),
                ),
                child: Row(
                  children: [
                    Text(
                      'TARGET:',
                      style: TextStyle(
                        fontFamily: 'Consolas',
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: AppColors.subtitleText,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        destDir,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: 'Consolas',
                          fontSize: 10.5,
                          color: AppColors.accentText,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Button(
                      onPressed: destDir.isEmpty
                          ? null
                          : () => FolderLauncher.openDirectory(destDir),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(FluentIcons.folder_open, size: 11),
                          SizedBox(width: 5),
                          Text('Open Folder', style: TextStyle(fontSize: 11)),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FilledButton(
                    onPressed: (_convertingV4a || _deduping)
                        ? null
                        : () => _importAndConvertFiles(state),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(FluentIcons.page_add, size: 12),
                        SizedBox(width: 6),
                        Text('Convert Files'),
                      ],
                    ),
                  ),
                  Button(
                    onPressed: (_convertingV4a || _deduping)
                        ? null
                        : () => _batchConvertV4aFolder(state),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(FluentIcons.folder_horizontal, size: 12),
                        SizedBox(width: 6),
                        Text('Batch Convert V4A Folder'),
                      ],
                    ),
                  ),
                  Button(
                    onPressed: (_convertingV4a || _deduping)
                        ? null
                        : () => _deduplicatePresets(state),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(FluentIcons.broom, size: 12),
                        SizedBox(width: 6),
                        Text('Deep Deduplicate Library'),
                      ],
                    ),
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ToggleSwitch(
                        checked: _copyCompanionAssets,
                        onChanged: (_convertingV4a || _deduping)
                            ? null
                            : (v) => setState(() => _copyCompanionAssets = v),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        'Copy .vdc & .irs/.wav',
                        style: TextStyle(fontSize: 11, color: AppColors.subtitleText),
                      ),
                    ],
                  ),
                  if (_convertingV4a || _deduping)
                    const SizedBox(
                      width: 15,
                      height: 15,
                      child: ProgressRing(strokeWidth: 2),
                    ),
                ],
              ),
              if (report != null) ...[
                const SizedBox(height: 10),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppColors.recessedSurface,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: AppColors.accent.withValues(alpha: 0.4),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 10,
                        runSpacing: 4,
                        children: [
                          Text(
                            'Unique Converted: ${report.convertedCount}',
                            style: TextStyle(
                              fontFamily: 'Consolas',
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: AppColors.success,
                            ),
                          ),
                          Text(
                            'Content Dupes Skipped: ${report.duplicateContentCount}',
                            style: TextStyle(
                              fontFamily: 'Consolas',
                              fontSize: 11,
                              color: AppColors.subtitleText,
                            ),
                          ),
                          if (report.skippedEmptyCount > 0)
                            Text(
                              'Empty Skipped: ${report.skippedEmptyCount}',
                              style: TextStyle(
                                fontFamily: 'Consolas',
                                fontSize: 11,
                                color: AppColors.subtitleText,
                              ),
                            ),
                          if (report.copiedDdcCount > 0)
                            Text(
                              '+${report.copiedDdcCount} DDC',
                              style: TextStyle(
                                fontFamily: 'Consolas',
                                fontSize: 11,
                                color: AppColors.accentText,
                              ),
                            ),
                          if (report.copiedKernelCount > 0)
                            Text(
                              '+${report.copiedKernelCount} IR',
                              style: TextStyle(
                                fontFamily: 'Consolas',
                                fontSize: 11,
                                color: AppColors.accentText,
                              ),
                            ),
                        ],
                      ),
                      if (report.formatCounts.isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            for (final entry in report.formatCounts.entries)
                              _badge('${entry.key.label} ×${entry.value}'),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ],
              if (dedupe != null) ...[
                const SizedBox(height: 8),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                  decoration: BoxDecoration(
                    color: AppColors.recessedSurface,
                    borderRadius: BorderRadius.circular(2.5),
                    border: Border.all(color: AppColors.success.withValues(alpha: 0.45)),
                  ),
                  child: Text(
                    'Dedupe Result: Scanned ${dedupe.scannedCount}  •  Kept ${dedupe.keptCount} unique  •  Removed ${dedupe.removedDuplicateCount} duplicates & ${dedupe.removedEmptyCount} empty stubs'
                    '${dedupe.repairedLegacyPanCount > 0 ? "  •  Repaired ${dedupe.repairedLegacyPanCount} legacy pan" : ""}',
                    style: TextStyle(
                      fontFamily: 'Consolas',
                      fontSize: 10.5,
                      color: AppColors.success,
                    ),
                  ),
                ),
              ],
            ],
          ),
        );
  }

  Widget _buildAutoAppProfilesCard(ViperState state) {
    final presets = state.presetFiles;
    if (_selectedRulePreset.isNotEmpty && !presets.contains(_selectedRulePreset)) {
      _selectedRulePreset = '';
    }
    if (_selectedRulePreset.isEmpty && presets.isNotEmpty) {
      _selectedRulePreset = presets.first;
    }

    return Expander(
          initiallyExpanded: false,
          headerShape: (open) => RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(
              top: const Radius.circular(3),
              bottom: open ? Radius.zero : const Radius.circular(3),
            ),
            side: BorderSide(color: AppColors.hairline),
          ),
          contentShape: (open) => RoundedRectangleBorder(
            borderRadius: const BorderRadius.vertical(bottom: Radius.circular(3)),
            side: BorderSide(color: AppColors.hairline),
          ),
          headerBackgroundColor: WidgetStateColor.resolveWith(
            (_) => AppColors.panelBackground,
          ),
          contentBackgroundColor: AppColors.panelBackground,
          header: Row(
            children: [
              Icon(
                FluentIcons.app_icon_default,
                size: 13,
                color: state.autoAppProfilesEnabled
                    ? AppColors.accentText
                    : AppColors.subtitleText,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Per-App Auto-Profile Switching (WASAPI)',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.enabledText,
                  ),
                ),
              ),
              if (state.activeAutoAppExe != null && state.activeAutoAppPreset != null) ...[
                Flexible(
                  child: _badge(
                    'AUTO: ${state.activeAutoAppExe} : ${state.activeAutoAppPreset}',
                    color: AppColors.success,
                  ),
                ),
                const SizedBox(width: 8),
              ],
              ToggleSwitch(
                checked: state.autoAppProfilesEnabled,
                onChanged: state.setAutoAppProfilesEnabled,
              ),
            ],
          ),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Watches Windows IAudioSessionManager2 every 2s & auto-switches presets when matched apps play audio.',
                      style: TextStyle(fontSize: 11, color: AppColors.subtitleText),
                    ),
                  ),
                  Button(
                    onPressed: () => state.refreshLiveAudioSessions(),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(FluentIcons.refresh, size: 11),
                        SizedBox(width: 5),
                        Text('Scan Apps', style: TextStyle(fontSize: 11)),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    flex: 4,
                    child: TextBox(
                      controller: _appExeController,
                      placeholder: 'Executable (music_player.exe, game.exe, browser.exe)',
                      style: TextStyle(fontSize: 11.5, color: AppColors.enabledText),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 3,
                    child: SearchableFileSelector(
                      title: 'Select Rule Preset',
                      selectedItem: _selectedRulePreset,
                      items: presets,
                      emptyLabel: 'Select preset...',
                      onSelected: (v) => setState(() => _selectedRulePreset = v),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: presets.isEmpty
                        ? null
                        : () {
                            final exe = _appExeController.text.trim();
                            if (exe.isEmpty || _selectedRulePreset.isEmpty) return;
                            state.setAppProfileRule(exe, _selectedRulePreset);
                            _appExeController.clear();
                          },
                    child: const Text('Add Rule'),
                  ),
                ],
              ),
              if (state.appProfileRules.isNotEmpty) ...[
                const SizedBox(height: 10),
                for (final entry in state.appProfileRules.entries)
                  Container(
                    margin: const EdgeInsets.only(bottom: 5),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: AppColors.recessedSurface,
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(
                        color: state.activeAutoAppExe == entry.key
                            ? AppColors.success
                            : AppColors.hairline,
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          FluentIcons.plug_connected,
                          size: 12,
                          color: state.activeAutoAppExe == entry.key
                              ? AppColors.success
                              : AppColors.accentText,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            entry.key,
                            style: TextStyle(
                              fontFamily: 'Consolas',
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              color: AppColors.enabledText,
                            ),
                          ),
                        ),
                        Text(
                          entry.value,
                          style: TextStyle(
                            fontSize: 11,
                            color: AppColors.accentText,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(width: 6),
                        IconButton(
                          icon: Icon(FluentIcons.delete, size: 11, color: AppColors.danger),
                          onPressed: () => state.removeAppProfileRule(entry.key),
                        ),
                      ],
                    ),
                  ),
              ],
              const SizedBox(height: 10),
              Text(
                'Live WASAPI Audio Sessions (${state.liveAudioSessions.length})',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: AppColors.subtitleText,
                ),
              ),
              const SizedBox(height: 6),
              if (state.liveAudioSessions.isEmpty)
                Text(
                  'No active audio sessions detected yet. Start music or a game and click Scan Apps.',
                  style: TextStyle(fontSize: 11, color: AppColors.subtitleText),
                )
              else
                for (final s in state.liveAudioSessions)
                  Container(
                    margin: const EdgeInsets.only(bottom: 4),
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                    decoration: BoxDecoration(
                      color: AppColors.recessedSurface,
                      borderRadius: BorderRadius.circular(2.5),
                      border: Border.all(color: AppColors.hairline),
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: s.active ? AppColors.success : AppColors.disabledText,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '${s.exe}  (PID ${s.pid})',
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontFamily: 'Consolas',
                              fontSize: 11,
                              color: s.active ? AppColors.enabledText : AppColors.subtitleText,
                            ),
                          ),
                        ),
                        SizedBox(
                          width: 210,
                          child: SearchableFileSelector(
                            title: 'Preset for ${s.exe}',
                            selectedItem: state.appProfileRules[s.exe.toLowerCase()] ?? '',
                            items: presets,
                            emptyLabel: '(No Rule)',
                            onSelected: (val) => state.setAppProfileRule(s.exe, val),
                          ),
                        ),
                      ],
                    ),
                  ),
            ],
          ),
        );
  }
}
