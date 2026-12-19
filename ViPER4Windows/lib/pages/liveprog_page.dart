import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:fluent_ui/fluent_ui.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/pages/liveprog_ide.dart';
import 'package:viper4windows/services/liveprog_console_service.dart';
import 'package:viper4windows/services/profile_file_manager.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/utils/eel_parser.dart';
import 'package:viper4windows/utils/folder_launcher.dart';
import 'package:viper4windows/widgets/glass_card.dart';
import 'package:viper4windows/widgets/labeled_slider.dart';
import 'package:viper4windows/widgets/locked_text_width.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';

class LiveprogPage extends StatefulWidget {
  const LiveprogPage({super.key});

  @override
  State<LiveprogPage> createState() => _LiveprogPageState();
}

class _LiveprogPageState extends State<LiveprogPage> {
  static const double _scriptRowHeight = 34.0;
  static const int _maxConsoleBurstTicks = 15;

  String _selectedScriptPath = '';
  String _scriptContent = '';
  EelScriptMetadata? _parsedInfo;
  Map<String, double> _paramValues = {};
  String? _scriptError;
  LiveprogConsoleSnapshot? _consoleSnapshot;

  List<String>? _cachedSourceScripts;
  List<String> _lowerNames = const [];
  String _searchQuery = '';
  bool _reloading = false;
  int _scriptSelectGen = 0;
  String _lastSyncedExternalPath = '';
  bool _syncedStartupSelection = false;

  ViperState? _attachedState;
  bool _tickerVisible = true;
  Timer? _consoleBurstTimer;
  int _consoleBurstTicksRemaining = 0;
  int _consoleBurstBaselineSeq = 0;

  final TextEditingController _searchController = TextEditingController();
  final ScrollController _listScrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    final state = context.read<ViperState>();
    _consoleSnapshot = state.readLiveprogConsole();
    if (!state.fileManager.isInMemory) {
      if (state.liveprogFiles.isEmpty && !state.isLoadingFileLists) {
        unawaited(_reloadScriptList());
      }
      final savedPath = state.active.liveprog.selectedScriptPath;
      if (savedPath.isNotEmpty) {
        _lastSyncedExternalPath = savedPath;
        unawaited(_reloadActiveFileFromDisk(savedPath, state, syncPage: true));
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final tickerEnabled = TickerMode.valuesOf(context).enabled;
    if (_tickerVisible != tickerEnabled) {
      _tickerVisible = tickerEnabled;
      if (!tickerEnabled) {
        _stopConsoleBurstPoll();
      }
    }
    final state = Provider.of<ViperState>(context, listen: false);
    if (!identical(_attachedState, state)) {
      _attachedState?.removeListener(_onStateChanged);
      _attachedState = state;
      state.addListener(_onStateChanged);
    }
  }

  @override
  void dispose() {
    _stopConsoleBurstPoll();
    _attachedState?.removeListener(_onStateChanged);
    _searchController.dispose();
    _listScrollController.dispose();
    super.dispose();
  }

  void _ensureLowerCache(List<String> scripts) {
    if (!identical(_cachedSourceScripts, scripts)) {
      _cachedSourceScripts = scripts;
      _lowerNames = [for (final name in scripts) name.toLowerCase()];
    }
  }

  void _stopConsoleBurstPoll() {
    _consoleBurstTimer?.cancel();
    _consoleBurstTimer = null;
    _consoleBurstTicksRemaining = 0;
  }

  void _startConsoleBurstPoll(ViperState state) {
    final snap = state.readLiveprogConsole();
    if (snap != null && mounted) {
      setState(() => _consoleSnapshot = snap);
    }
    if (state.isHeadlessTestMode || !_tickerVisible || !state.uiVisible) {
      return;
    }
    _consoleBurstBaselineSeq = snap?.compileSeq ?? _consoleSnapshot?.compileSeq ?? 0;
    _consoleBurstTicksRemaining = _maxConsoleBurstTicks;
    _consoleBurstTimer?.cancel();
    _consoleBurstTimer = Timer.periodic(
      const Duration(milliseconds: 150),
      (_) {
        if (!mounted || !_tickerVisible || !state.uiVisible) {
          _stopConsoleBurstPoll();
          return;
        }
        final next = state.readLiveprogConsole();
        if (next != null && next.compileSeq != _consoleBurstBaselineSeq) {
          setState(() => _consoleSnapshot = next);
          _stopConsoleBurstPoll();
          return;
        }
        _consoleBurstTicksRemaining--;
        if (_consoleBurstTicksRemaining <= 0) {
          if (next != null && mounted) {
            setState(() => _consoleSnapshot = next);
          }
          _stopConsoleBurstPoll();
        }
      },
    );
  }

  void _onStateChanged() {
    final state = _attachedState;
    if (!mounted || state == null) return;
    if (!state.uiVisible) {
      _stopConsoleBurstPoll();
    }

    final externalPath = state.active.liveprog.selectedScriptPath;
    if (externalPath.isEmpty) {
      if (_selectedScriptPath.isNotEmpty ||
          _lastSyncedExternalPath.isNotEmpty ||
          _scriptError != null) {
        ++_scriptSelectGen;
        _lastSyncedExternalPath = '';
        _syncedStartupSelection = false;
        setState(() {
          _selectedScriptPath = '';
          _scriptContent = '';
          _parsedInfo = null;
          _paramValues = {};
          _scriptError = null;
        });
      }
      return;
    }

    if (state.fileManager.isInMemory) return;

    final resolvedExternal =
        state.fileManager.resolveLiveprogPath(externalPath) ?? externalPath;
    if (_selectedScriptPath.isNotEmpty &&
        p.equals(resolvedExternal, _selectedScriptPath)) {
      // If startup list arrived asynchronously after active script loaded,
      // sync pagination to its row once.
      if (!_syncedStartupSelection && state.liveprogFiles.isNotEmpty) {
        _syncedStartupSelection = true;
        _syncPageToPath(_selectedScriptPath, state.liveprogFiles, animate: false);
      }
      // Same script path after preset/A-B switch: merge defaults BEFORE diffing
      // so partial preset paramValues do not trigger redundant setState rebuilds.
      final merged = Map<String, double>.from(state.active.liveprog.paramValues);
      for (final param in _parsedInfo?.parameters ?? const <EelParameter>[]) {
        merged.putIfAbsent(param.key, () => param.defaultValue);
      }
      bool differs = merged.length != _paramValues.length;
      if (!differs) {
        for (final entry in merged.entries) {
          if (_paramValues[entry.key] != entry.value) {
            differs = true;
            break;
          }
        }
      }
      if (differs) {
        setState(() => _paramValues = merged);
      }
      return;
    }

    if (externalPath == _lastSyncedExternalPath) return;
    _lastSyncedExternalPath = externalPath;
    unawaited(_reloadActiveFileFromDisk(externalPath, state, syncPage: true));
  }

  int _findScriptIndex(String targetPath, List<String> scripts) {
    if (targetPath.isEmpty || scripts.isEmpty) return -1;
    final targetBase = p.basename(targetPath).toLowerCase();
    for (int i = 0; i < scripts.length; i++) {
      if (scripts[i].toLowerCase() == targetBase) return i;
    }
    return -1;
  }

  void _syncPageToPath(
    String targetPath,
    List<String> scripts, {
    bool animate = false,
  }) {
    final idx = _findScriptIndex(targetPath, scripts);
    if (idx < 0 || !mounted) return;
    _syncedStartupSelection = true;
    if (_searchQuery.trim().isNotEmpty) {
      _searchController.clear();
      setState(() => _searchQuery = '');
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_listScrollController.hasClients) return;
      final pos = _listScrollController.position;
      final viewport = pos.viewportDimension > 0 ? pos.viewportDimension : 240.0;
      final target =
          (idx * _scriptRowHeight - (viewport - _scriptRowHeight) * 0.5).clamp(
            0.0,
            pos.maxScrollExtent,
          );
      if (animate) {
        _listScrollController.animateTo(
          target,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
        );
      } else {
        _listScrollController.jumpTo(target);
      }
    });
  }

  Future<void> _reloadScriptList() async {
    if (!mounted) return;
    final state = context.read<ViperState>();
    if (state.fileManager.isInMemory) return;
    if (mounted) {
      setState(() => _reloading = true);
    }
    try {
      await state.refreshFileListsAsync(onlyType: ProfileFileType.liveprog);
    } finally {
      if (mounted) {
        setState(() => _reloading = false);
      }
    }
    if (!mounted) return;
    final savedPath = state.active.liveprog.selectedScriptPath;
    if (savedPath.isNotEmpty) {
      await _reloadActiveFileFromDisk(savedPath, state, syncPage: true);
    }
  }

  Future<void> _importScripts() async {
    final state = context.read<ViperState>();
    if (state.fileManager.isInMemory) return;
    try {
      final result = await FilePicker.pickFiles(
        dialogTitle: 'Import EEL2 Liveprog Scripts',
        allowMultiple: true,
        type: FileType.custom,
        allowedExtensions: ['eel', 'eel2', 'txt'],
      );
      if (!mounted || result == null) return;
      final paths = result.files.map((f) => f.path).whereType<String>().toList();
      if (paths.isEmpty) return;
      state.importLiveprogFiles(paths);
    } catch (_) {}
  }

  Future<void> _reloadActiveFileFromDisk(
    String savedPath,
    ViperState state, {
    bool syncPage = false,
  }) async {
    final gen = ++_scriptSelectGen;
    final resolved = state.fileManager.resolveLiveprogPath(savedPath);
    if (resolved == null) {
      if (!mounted || gen != _scriptSelectGen) return;
      setState(() {
        _selectedScriptPath = '';
        _scriptContent = '';
        _parsedInfo = null;
        _paramValues = {};
        _scriptError = 'Script file not found: ${p.basename(savedPath)}';
      });
      return;
    }

    try {
      final content = await EelFileCodec.readFile(resolved);
      if (!mounted || gen != _scriptSelectGen) return;
      final parsed = EelParser.parse(content);
      final params = Map<String, double>.from(state.active.liveprog.paramValues);
      for (final param in parsed.parameters) {
        params.putIfAbsent(param.key, () => param.defaultValue);
      }
      setState(() {
        _selectedScriptPath = resolved;
        _scriptContent = content;
        _parsedInfo = parsed;
        _paramValues = params;
        _scriptError = null;
      });
      if (syncPage && state.liveprogFiles.isNotEmpty) {
        _syncPageToPath(resolved, state.liveprogFiles, animate: false);
      }
    } catch (e) {
      if (!mounted || gen != _scriptSelectGen) return;
      setState(() {
        _selectedScriptPath = '';
        _scriptContent = '';
        _parsedInfo = null;
        _paramValues = {};
        _scriptError = 'Could not read "${p.basename(resolved)}": $e';
      });
    }
  }

  Future<void> _selectScript(String fileName, ViperState state) async {
    final gen = ++_scriptSelectGen;
    if (state.fileManager.isInMemory) return;
    final path = state.fileManager.filePath(fileName, ProfileFileType.liveprog);
    final String content;
    try {
      content = await EelFileCodec.readFile(path);
    } catch (e) {
      if (!mounted || gen != _scriptSelectGen) return;
      setState(() {
        _scriptError = 'Could not read "$fileName": $e';
      });
      return;
    }
    if (!mounted || gen != _scriptSelectGen) return;

    final parsed = EelParser.parse(content);
    final params = {
      for (final param in parsed.parameters) param.key: param.defaultValue,
    };

    _lastSyncedExternalPath = path;
    state.update((s) {
      s.liveprog.selectedScriptPath = path;
      s.liveprog.paramValues = params;
    });

    setState(() {
      _selectedScriptPath = path;
      _scriptContent = content;
      _parsedInfo = parsed;
      _paramValues = params;
      _scriptError = null;
    });

    final finalScript = EelParser.injectParameters(content, params);
    state.loadLiveprogScript(finalScript);
    _startConsoleBurstPoll(state);
  }

  void _applyScript(ViperState state, {bool forceEnable = false}) {
    if (_scriptContent.isEmpty) return;
    final paramsCopy = Map<String, double>.from(_paramValues);
    state.update((s) {
      if (forceEnable) s.liveprog.enabled = true;
      s.liveprog.paramValues = paramsCopy;
    });
    final finalScript = EelParser.injectParameters(_scriptContent, paramsCopy);
    state.loadLiveprogScript(finalScript);
    _startConsoleBurstPoll(state);
  }

  void _clearScript(ViperState state) {
    ++_scriptSelectGen;
    _lastSyncedExternalPath = '';
    _syncedStartupSelection = false;
    state.update((s) {
      s.liveprog.selectedScriptPath = '';
      s.liveprog.paramValues = {};
    });
    state.loadLiveprogScript('', force: true);
    setState(() {
      _selectedScriptPath = '';
      _scriptContent = '';
      _parsedInfo = null;
      _paramValues = {};
      _scriptError = null;
    });
  }

  void _openLiveprogFolder(ViperState state) {
    final dir = state.fileManager.directoryPath(ProfileFileType.liveprog);
    if (dir.isEmpty) return;
    FolderLauncher.openDirectory(dir);
  }

  Widget _buildConsoleStatusBadge() {
    final snap = _consoleSnapshot;
    if (snap == null) return const SizedBox.shrink();
    final ok = snap.isOk;
    final color = ok ? AppColors.success : AppColors.danger;
    final initMs = (snap.initTimeUs / 1000.0).toStringAsFixed(2);
    final label = ok
        ? 'VM READY ${initMs}ms'
        : 'VM ERR (${snap.statusCode})';
    final tip = ok
        ? 'EEL2 VM compiled OK (compile ${(snap.compileTimeUs / 1000.0).toStringAsFixed(2)} ms, @init $initMs ms)'
        : 'EEL2 VM Error (${snap.statusCode}): ${snap.errorMsg}';

    return Tooltip(
      message: tip,
      child: Container(
        key: const ValueKey('liveprog_console_badge'),
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(3),
          border: Border.all(color: color.withValues(alpha: 0.5)),
        ),
        child: LockedTextWidth(
          sizerSamples: const ['VM READY 999.99ms', 'VM ERR (-999)'],
          style: const TextStyle(
            fontFamily: 'Consolas',
            fontSize: 9.5,
            fontWeight: FontWeight.w700,
            fontFeatures: [FontFeature.tabularFigures()],
          ),
          child: Text(
            label,
            maxLines: 1,
            softWrap: false,
            style: TextStyle(
              fontFamily: 'Consolas',
              fontSize: 9.5,
              fontWeight: FontWeight.w700,
              fontFeatures: const [FontFeature.tabularFigures()],
              color: color,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildErrorBanner() {
    final err = _scriptError;
    if (err == null || err.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Container(
        key: const ValueKey('liveprog_script_error'),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: AppColors.danger.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: AppColors.danger.withValues(alpha: 0.55)),
        ),
        child: Row(
          children: [
            Icon(FluentIcons.error_badge, size: 13, color: AppColors.danger),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                err,
                style: TextStyle(fontSize: 11.5, color: AppColors.enabledText),
              ),
            ),
            IconButton(
              icon: const Icon(FluentIcons.clear, size: 10),
              onPressed: () => setState(() => _scriptError = null),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sidebarHeaderIcon({
    required Key key,
    required String tooltip,
    required IconData icon,
    required VoidCallback? onPressed,
  }) {
    return Tooltip(
      message: tooltip,
      child: SizedBox(
        width: 26,
        height: 26,
        child: IconButton(
          key: key,
          iconButtonMode: IconButtonMode.small,
          style: ButtonStyle(
            padding: WidgetStateProperty.all(const EdgeInsets.all(5)),
          ),
          icon: Icon(icon, size: 12.5),
          onPressed: onPressed,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ViperThemeScope.of(context);
    final state = context.watch<ViperState>();
    final scripts = state.liveprogFiles;
    _ensureLowerCache(scripts);

    final q = _searchQuery.trim().toLowerCase();
    final filteredIndices = <int>[];
    if (q.isEmpty) {
      for (int i = 0; i < scripts.length; i++) {
        filteredIndices.add(i);
      }
    } else {
      for (int i = 0; i < scripts.length; i++) {
        final lower = i < _lowerNames.length
            ? _lowerNames[i]
            : scripts[i].toLowerCase();
        if (lower.contains(q)) {
          filteredIndices.add(i);
        }
      }
    }

    final activeGlobalIdx = _findScriptIndex(_selectedScriptPath, scripts);
    final showLoadingSpinner =
        (_reloading || state.isLoadingFileLists) && scripts.isEmpty;

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 820;
        final sidebarW = compact ? 204.0 : 256.0;
        final paramLabelW = compact ? 132.0 : 186.0;

        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Left Sidebar: Virtualized EEL2 Script Browser
            Container(
              width: sidebarW,
              decoration: BoxDecoration(
                color: AppColors.panelBackground,
                border: Border(right: BorderSide(color: AppColors.hairline)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.all(10),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                compact
                                    ? 'EEL2 (${scripts.length})'
                                    : 'EEL2 Scripts (${scripts.length})',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.enabledText,
                                ),
                              ),
                            ),
                            _sidebarHeaderIcon(
                              key: const ValueKey('liveprog_import_btn'),
                              tooltip: 'Import .eel / .eel2 / .txt scripts',
                              icon: FluentIcons.add,
                              onPressed: _importScripts,
                            ),
                            _sidebarHeaderIcon(
                              key: const ValueKey('liveprog_open_folder_btn'),
                              tooltip: 'Open Liveprog folder in Explorer',
                              icon: FluentIcons.folder_open,
                              onPressed: () => _openLiveprogFolder(state),
                            ),
                            _sidebarHeaderIcon(
                              key: const ValueKey('liveprog_reload_btn'),
                              tooltip: 'Reload Liveprog folder',
                              icon: FluentIcons.refresh,
                              onPressed: _reloading ? null : _reloadScriptList,
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        TextBox(
                          controller: _searchController,
                          placeholder: 'Filter scripts...',
                          prefix: const Padding(
                            padding: EdgeInsets.only(left: 8),
                            child: Icon(FluentIcons.search, size: 12),
                          ),
                          onChanged: (v) {
                            setState(() => _searchQuery = v);
                            if (_listScrollController.hasClients) {
                              _listScrollController.jumpTo(0.0);
                            }
                          },
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: showLoadingSpinner
                        ? const Center(
                            child: SizedBox(
                              width: 18,
                              height: 18,
                              child: ProgressRing(strokeWidth: 2),
                            ),
                          )
                        : filteredIndices.isEmpty
                            ? Center(
                                child: Padding(
                                  padding: const EdgeInsets.all(14),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        scripts.isEmpty
                                            ? 'No .eel scripts found'
                                            : 'No scripts match "$_searchQuery"',
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: AppColors.disabledText,
                                        ),
                                      ),
                                      if (scripts.isEmpty &&
                                          !state.fileManager.isInMemory) ...[
                                        const SizedBox(height: 8),
                                        Button(
                                          onPressed: () =>
                                              _openLiveprogFolder(state),
                                          child: const Text(
                                            'Open Folder',
                                            style: TextStyle(fontSize: 11),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              )
                            : ListView.builder(
                                controller: _listScrollController,
                                itemCount: filteredIndices.length,
                                itemExtent: _scriptRowHeight,
                                itemBuilder: (context, index) {
                                  final globalIdx = filteredIndices[index];
                                  final fileName = scripts[globalIdx];
                                  final isSelected =
                                      _selectedScriptPath.isNotEmpty &&
                                          p.basename(_selectedScriptPath)
                                                  .toLowerCase() ==
                                              fileName.toLowerCase();
                                  return HoverButton(
                                    focusEnabled: false,
                                    onPressed: () => unawaited(
                                      _selectScript(fileName, state),
                                    ),
                                    builder: (ctx, states) => Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                      ),
                                      decoration: BoxDecoration(
                                        color: isSelected
                                            ? AppColors.accent.withValues(
                                                alpha: 0.16,
                                              )
                                            : states.isHovered
                                                ? Colors.white.withValues(
                                                    alpha: 0.04,
                                                  )
                                                : Colors.transparent,
                                        border: Border(
                                          left: BorderSide(
                                            color: isSelected
                                                ? AppColors.accent
                                                : Colors.transparent,
                                            width: 2.5,
                                          ),
                                        ),
                                      ),
                                      child: Row(
                                        children: [
                                          SizedBox(
                                            width: 32,
                                            child: Text(
                                              '#${globalIdx + 1}',
                                              style: TextStyle(
                                                fontFamily: 'Consolas',
                                                fontSize: 9.5,
                                                color: isSelected
                                                    ? AppColors.accentText
                                                    : AppColors.disabledText,
                                              ),
                                            ),
                                          ),
                                          Icon(
                                            FluentIcons.code,
                                            size: 11.5,
                                            color: isSelected
                                                ? AppColors.accentSoft
                                                : AppColors.disabledText,
                                          ),
                                          const SizedBox(width: 6),
                                          Expanded(
                                            child: Text(
                                              fileName,
                                              overflow: TextOverflow.ellipsis,
                                              maxLines: 1,
                                              style: TextStyle(
                                                fontSize: 12,
                                                fontWeight: isSelected
                                                    ? FontWeight.w600
                                                    : FontWeight.w400,
                                                color: isSelected
                                                    ? AppColors.enabledText
                                                    : AppColors.subtitleText,
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  );
                                },
                              ),
                  ),
                  if (activeGlobalIdx >= 0)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: AppColors.recessedSurface,
                        border: Border(
                          top: BorderSide(color: AppColors.hairline),
                        ),
                      ),
                      child: Tooltip(
                        message:
                            'Scroll to active script (#${activeGlobalIdx + 1})',
                        child: StudioPressable(
                          key: const ValueKey('liveprog_lib_locate'),
                          semanticLabel:
                              'Locate active script #${activeGlobalIdx + 1}',
                          borderRadius: const BorderRadius.all(
                            Radius.circular(2.5),
                          ),
                          onPressed: () => _syncPageToPath(
                            _selectedScriptPath,
                            scripts,
                            animate: true,
                          ),
                          builder: (context, hovered, pressed, focused) {
                            return Container(
                              height: 24,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: AppColors.accent.withValues(
                                  alpha: hovered ? 0.22 : 0.14,
                                ),
                                borderRadius: BorderRadius.circular(2.5),
                                border: Border.all(
                                  color: focused
                                      ? AppColors.accent
                                      : AppColors.accent.withValues(
                                          alpha: 0.45,
                                        ),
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
                    ),
                ],
              ),
            ),

            // Main Liveprog Inspector & Parameter Controls
            Expanded(
              child: _selectedScriptPath.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _buildErrorBanner(),
                          GlassCard(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                            child: Wrap(
                              spacing: 10,
                              runSpacing: 8,
                              alignment: WrapAlignment.spaceBetween,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  'Liveprog (EEL2 DSP Engine)',
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w700,
                                    color: AppColors.enabledText,
                                  ),
                                ),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 6,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    _buildConsoleStatusBadge(),
                                    ToggleSwitch(
                                      key: const ValueKey(
                                        'liveprog_enable_switch',
                                      ),
                                      checked: state.active.liveprog.enabled,
                                      leadingContent: true,
                                      content: LockedTextWidth(
                                        sizerSamples: const ['ON', 'OFF'],
                                        alignment: Alignment.centerRight,
                                        style: const TextStyle(
                                          fontFamily: 'Consolas',
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w700,
                                        ),
                                        child: Text(
                                          state.active.liveprog.enabled
                                              ? 'ON'
                                              : 'OFF',
                                          maxLines: 1,
                                          softWrap: false,
                                          style: TextStyle(
                                            fontFamily: 'Consolas',
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w700,
                                            color: state.active.liveprog.enabled
                                                ? AppColors.accentText
                                                : AppColors.disabledText,
                                          ),
                                        ),
                                      ),
                                      onChanged: (v) {
                                        state.update(
                                          (s) => s.liveprog.enabled = v,
                                        );
                                        if (v && _scriptContent.isNotEmpty) {
                                          _applyScript(state);
                                        }
                                      },
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          Expanded(
                            child: Center(
                              child: Padding(
                                padding: const EdgeInsets.all(20),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      FluentIcons.code,
                                      size: 32,
                                      color: AppColors.disabledText,
                                    ),
                                    const SizedBox(height: 10),
                                    Text(
                                      'Select an EEL2 DSP script from the sidebar or open the IDE',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        fontSize: 13,
                                        color: AppColors.subtitleText,
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                    Wrap(
                                      spacing: 8,
                                      runSpacing: 8,
                                      alignment: WrapAlignment.center,
                                      children: [
                                        FilledButton(
                                          onPressed: () {
                                            showDialog(
                                              context: context,
                                              builder: (ctx) => LiveprogIde(
                                                initialFilePath:
                                                    _selectedScriptPath,
                                                onSave: _reloadScriptList,
                                              ),
                                            );
                                          },
                                          child: const Text(
                                            'Open EEL Scripting IDE',
                                          ),
                                        ),
                                        Button(
                                          onPressed: () =>
                                              _openLiveprogFolder(state),
                                          child: const Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(
                                                FluentIcons.folder_open,
                                                size: 12,
                                              ),
                                              SizedBox(width: 6),
                                              Text('Open Liveprog Folder'),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    )
                  : Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _buildErrorBanner(),
                          GlassCard(
                            padding: const EdgeInsets.all(12),
                            child: Wrap(
                              spacing: 10,
                              runSpacing: 8,
                              alignment: WrapAlignment.spaceBetween,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 360,
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        _parsedInfo?.description.isNotEmpty ==
                                                true
                                            ? _parsedInfo!.description
                                            : p.basename(_selectedScriptPath),
                                        overflow: TextOverflow.ellipsis,
                                        maxLines: 1,
                                        style: TextStyle(
                                          fontSize: 14.5,
                                          fontWeight: FontWeight.w700,
                                          color: AppColors.enabledText,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        '${p.basename(_selectedScriptPath)}'
                                        '${_parsedInfo != null && _parsedInfo!.author.isNotEmpty ? "  •  by ${_parsedInfo!.author}" : ""}',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: AppColors.subtitleText,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 6,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    _buildConsoleStatusBadge(),
                                    ToggleSwitch(
                                      key: const ValueKey(
                                        'liveprog_enable_switch',
                                      ),
                                      checked: state.active.liveprog.enabled,
                                      leadingContent: true,
                                      content: LockedTextWidth(
                                        sizerSamples: const ['ON', 'OFF'],
                                        alignment: Alignment.centerRight,
                                        style: const TextStyle(
                                          fontFamily: 'Consolas',
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w700,
                                        ),
                                        child: Text(
                                          state.active.liveprog.enabled
                                              ? 'ON'
                                              : 'OFF',
                                          maxLines: 1,
                                          softWrap: false,
                                          style: TextStyle(
                                            fontFamily: 'Consolas',
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w700,
                                            color: state.active.liveprog.enabled
                                                ? AppColors.accentText
                                                : AppColors.disabledText,
                                          ),
                                        ),
                                      ),
                                      onChanged: (v) {
                                        state.update(
                                          (s) => s.liveprog.enabled = v,
                                        );
                                        if (v) _applyScript(state);
                                      },
                                    ),
                                    Button(
                                      onPressed: () {
                                        setState(() {
                                          if (_parsedInfo != null) {
                                            for (final param
                                                in _parsedInfo!.parameters) {
                                              _paramValues[param.key] =
                                                  param.defaultValue;
                                            }
                                          }
                                        });
                                        _applyScript(state, forceEnable: true);
                                      },
                                      child: const Text('Reset'),
                                    ),
                                    Button(
                                      key: const ValueKey('liveprog_clear_btn'),
                                      onPressed: () => _clearScript(state),
                                      child: const Text('Clear'),
                                    ),
                                    FilledButton(
                                      onPressed: () async {
                                        await showDialog(
                                          context: context,
                                          builder: (ctx) => LiveprogIde(
                                            initialFilePath:
                                                _selectedScriptPath,
                                            onSave: () {
                                              unawaited(_reloadScriptList());
                                            },
                                          ),
                                        );
                                      },
                                      child: const Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(FluentIcons.code, size: 13),
                                          SizedBox(width: 6),
                                          Text('Open EEL IDE'),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 14),
                          Expanded(
                            child: GlassCard(
                              child: _parsedInfo == null ||
                                      _parsedInfo!.parameters.isEmpty
                                  ? Center(
                                      child: Text(
                                        'This EEL2 script exposes no slider parameters. Open the EEL IDE to inspect or edit the code.',
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: AppColors.subtitleText,
                                        ),
                                      ),
                                    )
                                  : SingleChildScrollView(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children:
                                            _parsedInfo!.parameters.map((param) {
                                          final minVal = param.min;
                                          final maxVal = param.max > param.min
                                              ? param.max
                                              : param.min + 1.0;
                                          final rawVal =
                                              (_paramValues[param.key] ??
                                                      param.defaultValue)
                                                  .clamp(minVal, maxVal)
                                                  .toDouble();

                                          if (param.isList) {
                                            final int idx =
                                                param.optionIndexForValue(
                                              rawVal,
                                            );
                                            return Padding(
                                              padding: const EdgeInsets.only(
                                                bottom: 10,
                                              ),
                                              child: Row(
                                                children: [
                                                  SizedBox(
                                                    width: paramLabelW,
                                                    child: Text(
                                                      param.label,
                                                      style: TextStyle(
                                                        fontSize: 12,
                                                        color: AppColors
                                                            .subtitleText,
                                                      ),
                                                    ),
                                                  ),
                                                  Expanded(
                                                    child: ComboBox<int>(
                                                      value: idx,
                                                      isExpanded: true,
                                                      items: [
                                                        for (int i = 0;
                                                            i <
                                                                param.options
                                                                    .length;
                                                            i++)
                                                          ComboBoxItem(
                                                            value: i,
                                                            child: Text(
                                                              param.options[i],
                                                            ),
                                                          ),
                                                      ],
                                                      onChanged: (v) {
                                                        if (v == null) return;
                                                        final mapped = param
                                                            .valueForOptionIndex(
                                                          v,
                                                        );
                                                        setState(
                                                          () => _paramValues[
                                                                  param.key] =
                                                              mapped,
                                                        );
                                                        _applyScript(state);
                                                      },
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            );
                                          }

                                          final decimals = (param.step > 0 &&
                                                  param.step < 1.0)
                                              ? (param.step < 0.05 ? 2 : 1)
                                              : 0;
                                          int? divisions;
                                          if (param.step > 0 &&
                                              maxVal > minVal) {
                                            final rawDivs =
                                                ((maxVal - minVal) / param.step)
                                                    .round();
                                            if (rawDivs >= 1 &&
                                                rawDivs <= 500) {
                                              divisions = rawDivs;
                                            }
                                          }
                                          return Padding(
                                            padding: const EdgeInsets.only(
                                              bottom: 8,
                                            ),
                                            child: LabeledSlider(
                                              label: param.label,
                                              labelWidth: paramLabelW,
                                              value: rawVal,
                                              min: minVal,
                                              max: maxVal,
                                              divisions: divisions,
                                              decimals: decimals,
                                              valueFormatter: (v) =>
                                                  decimals == 0
                                                      ? v.round().toString()
                                                      : v.toStringAsFixed(
                                                          decimals,
                                                        ),
                                              onChanged: (v) {
                                                setState(
                                                  () => _paramValues[
                                                      param.key] = v,
                                                );
                                                state.active.liveprog
                                                        .paramValues[
                                                    param.key] = v;
                                              },
                                              onChangeEnd: (_) =>
                                                  _applyScript(state),
                                            ),
                                          );
                                        }).toList(),
                                      ),
                                    ),
                            ),
                          ),
                        ],
                      ),
                    ),
            ),
          ],
        );
      },
    );
  }
}
