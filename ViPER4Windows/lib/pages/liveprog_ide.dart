import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/services/profile_file_manager.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/utils/eel_parser.dart';
import 'package:viper4windows/utils/folder_launcher.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';

/// Custom syntax-highlighting TextEditingController for EEL2 scripts.
class _EelSyntaxController extends TextEditingController {
  _EelSyntaxController();

  static final RegExp _tokenRegex = RegExp(
    r'(//[^\n]*)' // 1: line comment
    r'|(/\*[\s\S]*?\*/)' // 2: block comment
    r'|("(?:\\.|[^"\\])*")' // 3: string literal
    r'|(^@(?:init|sample|block|slider|gfx|serialize)\b)' // 4: section annotation
    r'|(^(?:desc|author|tags):)' // 5: header metadata key
    r'|(\b(?:function|this|loop|while|local|instance|global|globals|static)\b)' // 6: keyword
    r'|(\b[a-zA-Z_][a-zA-Z0-9_]*(?=\s*\())' // 7: function name / call
    r'|(\b0x[0-9a-fA-F]+\b|\b\d+(?:\.\d+)?(?:[eE][+-]?\d+)?\b)' // 8: number
    r'|(\b(?:spl0|spl1|srate|samplesblock|slider\d+)\b)', // 9: built-in DSP var
    multiLine: true,
  );

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final baseStyle = style ??
        const TextStyle(
          fontFamily: 'Consolas',
          fontSize: 13,
          height: 1.45,
          color: Color(0xFFDCDCDC),
        );

    final src = text;
    if (src.isEmpty) return TextSpan(style: baseStyle, text: '');

    final spans = <TextSpan>[];
    int lastEnd = 0;

    for (final m in _tokenRegex.allMatches(src)) {
      if (m.start > lastEnd) {
        spans.add(TextSpan(text: src.substring(lastEnd, m.start)));
      }
      final token = m.group(0)!;
      TextStyle? tokStyle;

      if (m.group(1) != null || m.group(2) != null) {
        tokStyle = const TextStyle(
          color: Color(0xFF7A8694),
          fontStyle: FontStyle.italic,
        );
      } else if (m.group(3) != null) {
        tokStyle = const TextStyle(color: Color(0xFF98C379));
      } else if (m.group(4) != null) {
        // @init / @sample / @block: italic bright green
        tokStyle = const TextStyle(
          color: Color(0xFF5FD35F),
          fontStyle: FontStyle.italic,
          fontWeight: FontWeight.w600,
        );
      } else if (m.group(5) != null) {
        // desc: / author: / tags:: cyan steel
        tokStyle = const TextStyle(
          color: Color(0xFF56B6C2),
          fontWeight: FontWeight.w600,
        );
      } else if (m.group(6) != null) {
        // function / this / loop / while: bold amber/orange
        tokStyle = const TextStyle(
          color: Color(0xFFE59838),
          fontWeight: FontWeight.w700,
        );
      } else if (m.group(7) != null) {
        // Function name: warm yellow
        tokStyle = const TextStyle(color: Color(0xFFE5C07B));
      } else if (m.group(8) != null) {
        // Number: sky blue
        tokStyle = const TextStyle(color: Color(0xFF6CA6CD));
      } else if (m.group(9) != null) {
        // Built-in DSP variables (spl0, spl1, srate)
        tokStyle = const TextStyle(color: Color(0xFF61AFEF));
      }

      spans.add(TextSpan(text: token, style: tokStyle));
      lastEnd = m.end;
    }

    if (lastEnd < src.length) {
      spans.add(TextSpan(text: src.substring(lastEnd)));
    }

    return TextSpan(style: baseStyle, children: spans);
  }
}

class _OpenEelFile {
  String path;
  String content;
  String savedContent;
  final List<String> undoStack = [];
  final List<String> redoStack = [];

  _OpenEelFile({
    required this.path,
    required this.content,
  }) : savedContent = content;

  bool get isDirty => content != savedContent;
  String get fileName => p.basename(path);
}

/// Full JDSP4Linux-style EEL Scripting IDE
/// - Menu bar (File, Edit, View, Navigation, Help)
/// - Toolbar (Open, Save, Save as, Find/Replace, Undo, Redo, Run code)
/// - Left dock: Loaded projects + collapsible Code outline (Annotations & Functions)
/// - Center pane: Syntax-highlighted editor with synchronized line-number gutter
/// - Bottom dock: Real EEL2 Console output (stdout printf + errors + init timing ms)
class LiveprogIde extends StatefulWidget {
  final String initialFilePath;
  final VoidCallback onSave;

  const LiveprogIde({
    super.key,
    required this.initialFilePath,
    required this.onSave,
  });

  @override
  State<LiveprogIde> createState() => _LiveprogIdeState();
}

class _LiveprogIdeState extends State<LiveprogIde> {
  final List<_OpenEelFile> _openFiles = [];
  int _activeIndex = 0;

  late final _EelSyntaxController _codeController;
  final FocusNode _editorFocus = FocusNode();
  final ScrollController _editorScroll = ScrollController();
  final ScrollController _gutterScroll = ScrollController();
  final ScrollController _consoleScroll = ScrollController();

  final TextEditingController _findController = TextEditingController();
  final TextEditingController _replaceController = TextEditingController();
  bool _showFindBar = false;
  bool _showProjectsDock = true;
  bool _showOutlineDock = true;
  bool _showConsoleDock = true;
  bool _annotationsExpanded = true;
  bool _functionsExpanded = true;
  double _fontSize = 13.0;

  bool _suppressUndoRecord = false;
  int _currentLine = 1;
  List<EelOutlineItem> _annotations = [];
  List<EelOutlineItem> _functions = [];

  static const int _maxConsoleBurstTicks = 20;

  final List<({String text, Color color})> _consoleLines = [];
  int _lastSeenCompileSeq = 0;
  Timer? _consolePollTimer;
  int _consoleBurstTicksRemaining = 0;

  _OpenEelFile? get _activeFile =>
      (_activeIndex >= 0 && _activeIndex < _openFiles.length)
          ? _openFiles[_activeIndex]
          : null;

  @override
  void initState() {
    super.initState();
    _codeController = _EelSyntaxController();
    _editorScroll.addListener(_syncGutterScroll);
    _codeController.addListener(_onEditorChanged);

    final state = context.read<ViperState>();
    _openInitialFiles(state);

    // Sync baseline compileSeq so we only print fresh compile outputs
    final snap = state.readLiveprogConsole();
    if (snap != null) {
      _lastSeenCompileSeq = snap.compileSeq;
    }
  }

  static bool _isSupportedScriptPath(String path) {
    final lower = path.toLowerCase();
    return lower.endsWith('.eel') ||
        lower.endsWith('.eel2') ||
        lower.endsWith('.txt');
  }

  void _openInitialFiles(ViperState state) {
    final resolvedInit = widget.initialFilePath.isNotEmpty
        ? state.fileManager.resolveLiveprogPath(widget.initialFilePath)
        : null;
    if (resolvedInit != null) {
      _loadFileIntoWorkspace(resolvedInit, select: true, useSetState: false);
    }
    // Prefer already-loaded Liveprog list to avoid synchronous directory scans on the UI isolate
    if (_openFiles.isEmpty && !state.fileManager.isInMemory) {
      if (state.liveprogFiles.isNotEmpty) {
        for (final name in state.liveprogFiles.take(2)) {
          final fp = state.fileManager.filePath(name, ProfileFileType.liveprog);
          if (File(fp).existsSync()) {
            _loadFileIntoWorkspace(
              fp,
              select: _openFiles.isEmpty,
              useSetState: false,
            );
          }
        }
      } else {
        final dirPath = state.fileManager.directoryPath(
          ProfileFileType.liveprog,
        );
        final dir = Directory(dirPath);
        if (dirPath.isNotEmpty && dir.existsSync()) {
          final first = dir
              .listSync(followLinks: false)
              .whereType<File>()
              .where((f) => _isSupportedScriptPath(f.path))
              .take(2)
              .toList();
          for (final f in first) {
            _loadFileIntoWorkspace(
              f.path,
              select: _openFiles.isEmpty,
              useSetState: false,
            );
          }
        }
      }
    }
    final parsed = EelParser.parseOutline(_codeController.text);
    _annotations = parsed.annotations;
    _functions = parsed.functions;
  }

  void _loadFileIntoWorkspace(
    String path, {
    bool select = true,
    bool useSetState = true,
  }) {
    final existingIdx = _openFiles.indexWhere(
      (f) => f.path.toLowerCase() == path.toLowerCase(),
    );
    if (existingIdx >= 0) {
      if (select) _switchToFile(existingIdx, useSetState: useSetState);
      return;
    }
    try {
      final content = EelFileCodec.readFileSync(path);
      final entry = _OpenEelFile(path: path, content: content);
      if (useSetState && mounted) {
        setState(() {
          _openFiles.add(entry);
        });
      } else {
        _openFiles.add(entry);
      }
      if (select) {
        _switchToFile(_openFiles.length - 1, useSetState: useSetState);
      }
    } catch (e) {
      if (useSetState) {
        _appendConsole('Error reading "$path": $e', const Color(0xFFF87171));
      } else {
        _consoleLines.add((
          text: 'Error reading "$path": $e',
          color: const Color(0xFFF87171),
        ));
      }
    }
  }

  void _switchToFile(int index, {bool useSetState = true}) {
    if (index < 0 || index >= _openFiles.length) return;
    void apply() {
      _activeIndex = index;
      _suppressUndoRecord = true;
      _codeController.text = _openFiles[index].content;
      _codeController.selection = const TextSelection.collapsed(offset: 0);
      _suppressUndoRecord = false;
      _currentLine = 1;
    }

    if (useSetState && mounted) {
      setState(apply);
      _refreshOutline();
    } else {
      apply();
    }
  }

  void _syncGutterScroll() {
    if (_gutterScroll.hasClients && _editorScroll.hasClients) {
      _gutterScroll.jumpTo(_editorScroll.offset);
    }
  }

  void _onEditorChanged() {
    final active = _activeFile;
    if (active == null) return;

    final newText = _codeController.text;
    if (newText != active.content) {
      if (!_suppressUndoRecord) {
        active.undoStack.add(active.content);
        if (active.undoStack.length > 100) active.undoStack.removeAt(0);
        active.redoStack.clear();
      }
      active.content = newText;
      _refreshOutline();
    }

    final sel = _codeController.selection;
    if (sel.baseOffset >= 0 && sel.baseOffset <= newText.length) {
      final line = '\n'.allMatches(newText.substring(0, sel.baseOffset)).length + 1;
      if (line != _currentLine && mounted) {
        setState(() => _currentLine = line);
      }
    }
  }

  void _refreshOutline() {
    final parsed = EelParser.parseOutline(_codeController.text);
    if (mounted) {
      setState(() {
        _annotations = parsed.annotations;
        _functions = parsed.functions;
      });
    }
  }

  void _jumpToLine(int lineNumber) {
    final lines = _codeController.text.split('\n');
    int offset = 0;
    final target = lineNumber.clamp(1, lines.length);
    for (int i = 0; i < target - 1; i++) {
      offset += lines[i].length + 1;
    }
    _codeController.selection = TextSelection.collapsed(offset: offset);
    _editorFocus.requestFocus();
    if (_editorScroll.hasClients) {
      final approxY = ((target - 1) * (_fontSize * 1.45) - 60.0)
          .clamp(0.0, _editorScroll.position.maxScrollExtent);
      _editorScroll.animateTo(
        approxY,
        duration: const Duration(milliseconds: 140),
        curve: Curves.easeOut,
      );
    }
    setState(() => _currentLine = target);
  }

  Future<void> _openFileDialog() async {
    final state = context.read<ViperState>();
    final initialDir = state.fileManager.directoryPath(ProfileFileType.liveprog);
    final result = await FilePicker.pickFiles(
      dialogTitle: 'Open EEL Script',
      initialDirectory:
          initialDir.isNotEmpty && Directory(initialDir).existsSync()
              ? initialDir
              : null,
      type: FileType.custom,
      allowedExtensions: ['eel', 'eel2', 'txt'],
      allowMultiple: true,
    );
    if (!mounted || result == null) return;
    for (final f in result.files) {
      if (f.path != null) _loadFileIntoWorkspace(f.path!, select: true);
    }
  }

  Future<void> _newScript() async {
    final state = context.read<ViperState>();
    if (state.fileManager.isInMemory) return;
    final dirPath = state.fileManager.directoryPath(ProfileFileType.liveprog);
    if (dirPath.isEmpty) return;
    final dir = Directory(dirPath);
    if (!dir.existsSync()) dir.createSync(recursive: true);
    int idx = 1;
    String candidate;
    do {
      candidate = p.join(dir.path, 'custom_script_$idx.eel');
      idx++;
    } while (File(candidate).existsSync());

    const template = '''desc: New Custom EEL2 Effect
author: User

gainDb:0<-12,12,0.5>Gain (dB)

@init
gainDb = 0;
linGain = 10 ^ (gainDb / 20);
printf("Initialized custom script!\\n");

@sample
spl0 *= linGain;
spl1 *= linGain;
''';
    File(candidate).writeAsStringSync(template);
    _loadFileIntoWorkspace(candidate, select: true);
    widget.onSave();
  }

  void _saveActiveFile() {
    final active = _activeFile;
    if (active == null) return;
    try {
      File(active.path).writeAsStringSync(active.content);
      setState(() => active.savedContent = active.content);
      widget.onSave();
      _appendConsole("Saved '${active.fileName}'.", const Color(0xFF94A3B8));
    } catch (e) {
      _appendConsole("Save failed: $e", const Color(0xFFF87171));
    }
  }

  Future<void> _saveAsDialog() async {
    final active = _activeFile;
    if (active == null) return;
    final state = context.read<ViperState>();
    final initialDir = state.fileManager.directoryPath(ProfileFileType.liveprog);
    final outPath = await FilePicker.saveFile(
      dialogTitle: 'Save EEL Script As',
      fileName: active.fileName,
      initialDirectory:
          initialDir.isNotEmpty && Directory(initialDir).existsSync()
              ? initialDir
              : null,
      type: FileType.custom,
      allowedExtensions: ['eel', 'eel2', 'txt'],
    );
    if (!mounted || outPath == null || outPath.isEmpty) return;
    try {
      File(outPath).writeAsStringSync(active.content);
      setState(() {
        active.path = outPath;
        active.savedContent = active.content;
        // Deduplicate if outPath overwrote another currently open tab
        for (int i = _openFiles.length - 1; i >= 0; i--) {
          if (i == _activeIndex) continue;
          if (p.equals(_openFiles[i].path, outPath)) {
            _openFiles.removeAt(i);
            if (i < _activeIndex) _activeIndex--;
          }
        }
      });
      widget.onSave();
      _appendConsole(
        "Saved as '${p.basename(outPath)}'.",
        const Color(0xFF94A3B8),
      );
    } catch (e) {
      _appendConsole("Save As failed: $e", const Color(0xFFF87171));
    }
  }

  void _undo() {
    final active = _activeFile;
    if (active == null || active.undoStack.isEmpty) return;
    final prev = active.undoStack.removeLast();
    active.redoStack.add(active.content);
    setState(() {
      _suppressUndoRecord = true;
      active.content = prev;
      _codeController.text = prev;
      _suppressUndoRecord = false;
    });
    _refreshOutline();
  }

  void _redo() {
    final active = _activeFile;
    if (active == null || active.redoStack.isEmpty) return;
    final next = active.redoStack.removeLast();
    active.undoStack.add(active.content);
    setState(() {
      _suppressUndoRecord = true;
      active.content = next;
      _codeController.text = next;
      _suppressUndoRecord = false;
    });
    _refreshOutline();
  }

  void _findNext() {
    final query = _findController.text;
    if (query.isEmpty) return;
    final text = _codeController.text;
    final lower = text.toLowerCase();
    final qLower = query.toLowerCase();
    final start = (_codeController.selection.end).clamp(0, text.length);
    var idx = lower.indexOf(qLower, start);
    if (idx < 0) idx = lower.indexOf(qLower, 0);
    if (idx >= 0) {
      _codeController.selection = TextSelection(
        baseOffset: idx,
        extentOffset: idx + query.length,
      );
      _editorFocus.requestFocus();
    }
  }

  void _replaceAll() {
    final query = _findController.text;
    if (query.isEmpty) return;
    final replacement = _replaceController.text;
    final next = _codeController.text.replaceAll(query, replacement);
    _codeController.text = next;
  }

  void _runCode() {
    final active = _activeFile;
    if (active == null) return;
    _saveActiveFile();

    final now = DateTime.now();
    final ts =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:'
        '${now.second.toString().padLeft(2, '0')}.${now.millisecond.toString().padLeft(3, '0')}';

    _appendConsole(
      "'${active.fileName}' started compiling at $ts",
      const Color(0xFFE2E8F0),
    );

    final state = context.read<ViperState>();
    final parsed = EelParser.parse(active.content);
    final initValues = EelParser.extractInitValues(active.content);
    // Preserve edited @init assignments so Run code never clobbers user code back to header defaults!
    final syncedParams = <String, double>{
      for (final param in parsed.parameters)
        param.key: (initValues[param.key] ?? param.defaultValue)
            .clamp(param.min, param.max)
            .toDouble(),
    };
    state.update((s) {
      s.liveprog.selectedScriptPath = active.path;
      s.liveprog.paramValues = syncedParams;
      s.liveprog.enabled = true;
    });
    final runnable = EelFileCodec.stripBom(active.content);
    state.loadLiveprogScript(runnable, force: true);
    _startConsoleBurstPoll(state);

    if (!state.apoProcessing) {
      _appendConsole(
        'Script staged in persistent BulkData Slot 3 (play audio for APO VM output).',
        const Color(0xFFFBBF24),
      );
    }
  }

  void _stopConsoleBurstPoll() {
    _consolePollTimer?.cancel();
    _consolePollTimer = null;
    _consoleBurstTicksRemaining = 0;
  }

  void _startConsoleBurstPoll(ViperState state) {
    if (_pollApoConsole()) return;
    if (state.isHeadlessTestMode || !state.uiVisible) return;
    _consoleBurstTicksRemaining = _maxConsoleBurstTicks;
    _consolePollTimer?.cancel();
    _consolePollTimer = Timer.periodic(
      const Duration(milliseconds: 120),
      (_) {
        if (!mounted || !state.uiVisible) {
          _stopConsoleBurstPoll();
          return;
        }
        if (_pollApoConsole()) {
          _stopConsoleBurstPoll();
          return;
        }
        _consoleBurstTicksRemaining--;
        if (_consoleBurstTicksRemaining <= 0) {
          _stopConsoleBurstPoll();
        }
      },
    );
  }

  bool _pollApoConsole() {
    if (!mounted) return false;
    final state = context.read<ViperState>();
    final snap = state.readLiveprogConsole();
    if (snap == null || snap.compileSeq == _lastSeenCompileSeq) return false;
    _lastSeenCompileSeq = snap.compileSeq;

    if (snap.consoleText.isNotEmpty) {
      for (final line in snap.consoleText.split(RegExp(r'\r?\n'))) {
        if (line.isNotEmpty) {
          _appendConsole(line, const Color(0xFFCBD5E1));
        }
      }
    }
    if (!snap.isOk) {
      _appendConsole(
        'Compile error (${snap.statusCode}): ${snap.errorMsg}',
        const Color(0xFFF87171),
      );
    } else {
      final initMs = (snap.initTimeUs / 1000.0).toStringAsFixed(6);
      _appendConsole('Ready!', const Color(0xFF4ADE80));
      _appendConsole(
        'Script initialization took ${initMs}ms',
        const Color(0xFF94A3B8),
      );
    }
    return true;
  }

  void _appendConsole(String text, Color color) {
    if (!mounted) return;
    setState(() {
      _consoleLines.add((text: text, color: color));
      if (_consoleLines.length > 300) _consoleLines.removeAt(0);
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_consoleScroll.hasClients) {
        _consoleScroll.jumpTo(_consoleScroll.position.maxScrollExtent);
      }
    });
  }

  @override
  void dispose() {
    _consolePollTimer?.cancel();
    _codeController.dispose();
    _editorFocus.dispose();
    _editorScroll.dispose();
    _gutterScroll.dispose();
    _consoleScroll.dispose();
    _findController.dispose();
    _replaceController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final active = _activeFile;
    final lineCount = '\n'.allMatches(_codeController.text).length + 1;

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyS, control: true):
            _saveActiveFile,
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): () =>
            setState(() => _showFindBar = !_showFindBar),
        const SingleActivator(LogicalKeyboardKey.enter, control: true):
            _runCode,
        const SingleActivator(LogicalKeyboardKey.f5): _runCode,
      },
      child: ContentDialog(
        constraints: BoxConstraints(
          maxWidth: math.min(screen.width * 0.94, 1180.0),
          maxHeight: math.min(screen.height * 0.92, 860.0),
        ),
        style: ContentDialogThemeData(
          padding: EdgeInsets.zero,
          bodyPadding: EdgeInsets.zero,
          titlePadding: EdgeInsets.zero,
          actionsPadding: EdgeInsets.zero,
          decoration: BoxDecoration(
            color: AppColors.background,
            borderRadius: BorderRadius.circular(3),
            border: Border.all(color: AppColors.hairlineHover),
          ),
        ),
        content: ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Title Bar
              Container(
                height: 36,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  color: AppColors.panelBackground,
                  border: Border(bottom: BorderSide(color: AppColors.hairline)),
                ),
                child: Row(
                  children: [
                    Icon(FluentIcons.code, size: 15, color: AppColors.accent),
                    const SizedBox(width: 8),
                    Text(
                      'EEL Scripting IDE',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: AppColors.enabledText,
                      ),
                    ),
                    if (active != null) ...[
                      const SizedBox(width: 8),
                      Text(
                        '/ ${active.fileName}${active.isDirty ? " *" : ""}',
                        style: TextStyle(
                          fontSize: 12,
                          color: AppColors.subtitleText,
                        ),
                      ),
                    ],
                    const Spacer(),
                    Text(
                      'Ln $_currentLine  •  $lineCount lines',
                      style: TextStyle(
                        fontFamily: 'Consolas',
                        fontSize: 11,
                        color: AppColors.disabledText,
                      ),
                    ),
                    const SizedBox(width: 12),
                    IconButton(
                      icon: const Icon(FluentIcons.chrome_close, size: 12),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
              ),

              // Menu Bar (File, Edit, View, Navigation, Help)
              Container(
                height: 30,
                padding: const EdgeInsets.symmetric(horizontal: 6),
                decoration: BoxDecoration(
                  color: AppColors.background,
                  border: Border(bottom: BorderSide(color: AppColors.hairline)),
                ),
                child: Row(
                  children: [
                    _menuButton('File', [
                      MenuFlyoutItem(
                        leading: const Icon(FluentIcons.add, size: 13),
                        text: const Text('New Script'),
                        onPressed: _newScript,
                      ),
                      MenuFlyoutItem(
                        leading: const Icon(FluentIcons.open_folder_horizontal, size: 13),
                        text: const Text('Open...'),
                        onPressed: _openFileDialog,
                      ),
                      MenuFlyoutItem(
                        leading: const Icon(FluentIcons.save, size: 13),
                        text: const Text('Save (Ctrl+S)'),
                        onPressed: _saveActiveFile,
                      ),
                      MenuFlyoutItem(
                        leading: const Icon(FluentIcons.save_as, size: 13),
                        text: const Text('Save As...'),
                        onPressed: _saveAsDialog,
                      ),
                      MenuFlyoutItem(
                        leading: const Icon(FluentIcons.folder_open, size: 13),
                        text: const Text('Open Liveprog Folder'),
                        onPressed: () {
                          final dir = context
                              .read<ViperState>()
                              .fileManager
                              .directoryPath(ProfileFileType.liveprog);
                          if (dir.isNotEmpty) {
                            FolderLauncher.openDirectory(dir);
                          }
                        },
                      ),
                      const MenuFlyoutSeparator(),
                      MenuFlyoutItem(
                        text: const Text('Close IDE'),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ]),
                    _menuButton('Edit', [
                      MenuFlyoutItem(
                        leading: const Icon(FluentIcons.undo, size: 13),
                        text: const Text('Undo'),
                        onPressed: active != null && active.undoStack.isNotEmpty
                            ? _undo
                            : null,
                      ),
                      MenuFlyoutItem(
                        leading: const Icon(FluentIcons.redo, size: 13),
                        text: const Text('Redo'),
                        onPressed: active != null && active.redoStack.isNotEmpty
                            ? _redo
                            : null,
                      ),
                      const MenuFlyoutSeparator(),
                      MenuFlyoutItem(
                        leading: const Icon(FluentIcons.search, size: 13),
                        text: const Text('Find / Replace (Ctrl+F)'),
                        onPressed: () =>
                            setState(() => _showFindBar = !_showFindBar),
                      ),
                    ]),
                    _menuButton('View', [
                      MenuFlyoutItem(
                        text: Text(
                          '${_showProjectsDock ? "✓ " : "   "}Loaded projects',
                        ),
                        onPressed: () => setState(
                          () => _showProjectsDock = !_showProjectsDock,
                        ),
                      ),
                      MenuFlyoutItem(
                        text: Text(
                          '${_showOutlineDock ? "✓ " : "   "}Code outline',
                        ),
                        onPressed: () => setState(
                          () => _showOutlineDock = !_showOutlineDock,
                        ),
                      ),
                      MenuFlyoutItem(
                        text: Text(
                          '${_showConsoleDock ? "✓ " : "   "}Console output',
                        ),
                        onPressed: () => setState(
                          () => _showConsoleDock = !_showConsoleDock,
                        ),
                      ),
                      const MenuFlyoutSeparator(),
                      MenuFlyoutItem(
                        text: const Text('Increase Font Size'),
                        onPressed: () => setState(
                          () => _fontSize = (_fontSize + 1).clamp(10, 22),
                        ),
                      ),
                      MenuFlyoutItem(
                        text: const Text('Decrease Font Size'),
                        onPressed: () => setState(
                          () => _fontSize = (_fontSize - 1).clamp(10, 22),
                        ),
                      ),
                    ]),
                    _menuButton('Navigation', [
                      for (final ann in _annotations)
                        MenuFlyoutItem(
                          text: Text('Jump to ${ann.name} (Ln ${ann.lineNumber})'),
                          onPressed: () => _jumpToLine(ann.lineNumber),
                        ),
                      if (_annotations.isEmpty)
                        MenuFlyoutItem(
                          text: const Text('No @annotations found'),
                          onPressed: null,
                        ),
                    ]),
                    _menuButton('Help', [
                      MenuFlyoutItem(
                        text: const Text('EEL2 Quick Reference'),
                        onPressed: () {
                          _appendConsole(
                            'EEL2 Ref: sections @init, @block, @sample | vars: spl0, spl1, srate, samplesblock | printf("val=%f\\n", x);',
                            const Color(0xFF38BDF8),
                          );
                        },
                      ),
                    ]),
                  ],
                ),
              ),

              // Icon + Label Toolbar (Open, Save, Save as, Find/Replace | Undo, Redo | Run code)
              Container(
                height: 54,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: AppColors.cardBackground,
                  border: Border(bottom: BorderSide(color: AppColors.hairline)),
                ),
                child: Row(
                  children: [
                    _toolbarBtn(
                      icon: FluentIcons.open_folder_horizontal,
                      label: 'Open',
                      iconColor: const Color(0xFFF59E0B),
                      onPressed: _openFileDialog,
                    ),
                    _toolbarBtn(
                      icon: FluentIcons.save,
                      label: 'Save',
                      iconColor: const Color(0xFF38BDF8),
                      onPressed: active != null ? _saveActiveFile : null,
                    ),
                    _toolbarBtn(
                      icon: FluentIcons.save_as,
                      label: 'Save as',
                      iconColor: const Color(0xFF60A5FA),
                      onPressed: active != null ? _saveAsDialog : null,
                    ),
                    _toolbarBtn(
                      icon: FluentIcons.search,
                      label: 'Find/Replace',
                      iconColor: const Color(0xFFA5B4FC),
                      active: _showFindBar,
                      onPressed: () =>
                          setState(() => _showFindBar = !_showFindBar),
                    ),
                    _toolbarDivider(),
                    _toolbarBtn(
                      icon: FluentIcons.undo,
                      label: 'Undo',
                      iconColor: const Color(0xFF60A5FA),
                      onPressed: active != null && active.undoStack.isNotEmpty
                          ? _undo
                          : null,
                    ),
                    _toolbarBtn(
                      icon: FluentIcons.redo,
                      label: 'Redo',
                      iconColor: const Color(0xFF60A5FA),
                      onPressed: active != null && active.redoStack.isNotEmpty
                          ? _redo
                          : null,
                    ),
                    _toolbarDivider(),
                    _toolbarBtn(
                      icon: FluentIcons.play_solid,
                      label: 'Run code',
                      iconColor: const Color(0xFF22C55E),
                      onPressed: active != null ? _runCode : null,
                    ),
                  ],
                ),
              ),

              // Main IDE Workspace (Left Docks + Syntax-Highlighted Code Editor)
              Expanded(
                flex: 7,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_showProjectsDock || _showOutlineDock)
                      Container(
                        width: 245,
                        decoration: BoxDecoration(
                          color: AppColors.panelBackground,
                          border: Border(
                            right: BorderSide(color: AppColors.hairline),
                          ),
                        ),
                        child: Column(
                          children: [
                            if (_showProjectsDock)
                              Expanded(
                                flex: 4,
                                child: _buildDockPanel(
                                  title: 'Loaded projects',
                                  onClose: () =>
                                      setState(() => _showProjectsDock = false),
                                  child: ListView.builder(
                                    itemCount: _openFiles.length,
                                    itemBuilder: (ctx, i) {
                                      final f = _openFiles[i];
                                      final selected = i == _activeIndex;
                                      return HoverButton(
                                        onPressed: () => _switchToFile(i),
                                        builder: (ctx, states) => Container(
                                          height: 28,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 8,
                                          ),
                                          color: selected
                                              ? AppColors.accent.withValues(
                                                  alpha: 0.25,
                                                )
                                              : states.isHovered
                                              ? Colors.white.withValues(
                                                  alpha: 0.04,
                                                )
                                              : Colors.transparent,
                                          child: Row(
                                            children: [
                                              Expanded(
                                                child: Text(
                                                  '${f.fileName}${f.isDirty ? " *" : ""}',
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                  style: TextStyle(
                                                    fontSize: 12,
                                                    color: selected
                                                        ? AppColors.enabledText
                                                        : AppColors
                                                              .subtitleText,
                                                    fontWeight: selected
                                                        ? FontWeight.w600
                                                        : FontWeight.w400,
                                                  ),
                                                ),
                                              ),
                                              if (_openFiles.length > 1)
                                                StudioPressable(
                                                  semanticLabel:
                                                      'Close ${f.fileName}',
                                                  onPressed: () {
                                                    final wasActive =
                                                        i == _activeIndex;
                                                    int nextIdx = _activeIndex;
                                                    if (i < _activeIndex) {
                                                      nextIdx =
                                                          _activeIndex - 1;
                                                    }
                                                    setState(() {
                                                      _openFiles.removeAt(i);
                                                      if (_openFiles.isEmpty) {
                                                        _activeIndex = -1;
                                                      } else {
                                                        _activeIndex = nextIdx
                                                            .clamp(
                                                              0,
                                                              _openFiles.length -
                                                                  1,
                                                            );
                                                      }
                                                    });
                                                    if (wasActive &&
                                                        _activeIndex >= 0) {
                                                      _switchToFile(
                                                        _activeIndex,
                                                      );
                                                    }
                                                  },
                                                  builder: (c, h, p, f) => Icon(
                                                    FluentIcons.chrome_close,
                                                    size: 9,
                                                    color: h
                                                        ? AppColors.enabledText
                                                        : AppColors.subtitleText,
                                                  ),
                                                ),
                                            ],
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                                ),
                              ),
                            if (_showOutlineDock)
                              Expanded(
                                flex: 6,
                                child: _buildDockPanel(
                                  title: 'Code outline',
                                  onClose: () =>
                                      setState(() => _showOutlineDock = false),
                                  child: ListView(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 4,
                                    ),
                                    children: [
                                      _outlineGroupHeader(
                                        'Annotations',
                                        _annotationsExpanded,
                                        () => setState(
                                          () => _annotationsExpanded =
                                              !_annotationsExpanded,
                                        ),
                                      ),
                                      if (_annotationsExpanded)
                                        for (final item in _annotations)
                                          _outlineRow(item),
                                      _outlineGroupHeader(
                                        'Functions',
                                        _functionsExpanded,
                                        () => setState(
                                          () => _functionsExpanded =
                                              !_functionsExpanded,
                                        ),
                                      ),
                                      if (_functionsExpanded)
                                        for (final item in _functions)
                                          _outlineRow(item),
                                    ],
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),

                    // Center Code Editor + Find/Replace Bar
                    Expanded(
                      child: Column(
                        children: [
                          if (_showFindBar)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 6,
                              ),
                              decoration: BoxDecoration(
                                color: AppColors.cardBackground,
                                border: Border(
                                  bottom: BorderSide(color: AppColors.hairline),
                                ),
                              ),
                              child: Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  SizedBox(
                                    width: 160,
                                    height: 28,
                                    child: TextBox(
                                      controller: _findController,
                                      placeholder: 'Find...',
                                      style: const TextStyle(fontSize: 12),
                                      onSubmitted: (_) => _findNext(),
                                    ),
                                  ),
                                  SizedBox(
                                    width: 160,
                                    height: 28,
                                    child: TextBox(
                                      controller: _replaceController,
                                      placeholder: 'Replace...',
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                  ),
                                  Button(
                                    onPressed: _findNext,
                                    child: const Text(
                                      'Find Next',
                                      style: TextStyle(fontSize: 11),
                                    ),
                                  ),
                                  Button(
                                    onPressed: _replaceAll,
                                    child: const Text(
                                      'Replace All',
                                      style: TextStyle(fontSize: 11),
                                    ),
                                  ),
                                  IconButton(
                                    icon: const Icon(
                                      FluentIcons.chrome_close,
                                      size: 10,
                                    ),
                                    onPressed: () =>
                                        setState(() => _showFindBar = false),
                                  ),
                                ],
                              ),
                            ),
                          Expanded(
                            child: Container(
                              color: const Color(0xFF070709),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  // Synchronized Line-Number Gutter
                                  Container(
                                    width: 46,
                                    color: const Color(0xFF030305),
                                    padding: const EdgeInsets.only(
                                      top: 10,
                                      right: 8,
                                    ),
                                    child: ScrollConfiguration(
                                      behavior: ScrollConfiguration.of(
                                        context,
                                      ).copyWith(scrollbars: false),
                                      child: SingleChildScrollView(
                                        controller: _gutterScroll,
                                        physics:
                                            const NeverScrollableScrollPhysics(),
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.end,
                                          children: List.generate(lineCount, (
                                            i,
                                          ) {
                                            final ln = i + 1;
                                            final isCur = ln == _currentLine;
                                            return Text(
                                              '$ln',
                                              style: TextStyle(
                                                fontFamily: 'Consolas',
                                                fontSize: _fontSize,
                                                height: 1.45,
                                                color: isCur
                                                    ? const Color(0xFFE2E8F0)
                                                    : const Color(0xFF5A6270),
                                                fontWeight: isCur
                                                    ? FontWeight.w600
                                                    : FontWeight.w400,
                                              ),
                                            );
                                          }),
                                        ),
                                      ),
                                    ),
                                  ),
                                  // Syntax-Highlighted Monospace Editor
                                  Expanded(
                                    child: TextBox(
                                      controller: _codeController,
                                      focusNode: _editorFocus,
                                      scrollController: _editorScroll,
                                      maxLines: null,
                                      expands: true,
                                      padding: const EdgeInsets.all(10),
                                      decoration: WidgetStateProperty.all(
                                        const BoxDecoration(
                                          color: Color(0xFF070709),
                                        ),
                                      ),
                                      highlightColor: Colors.transparent,
                                      unfocusedColor: Colors.transparent,
                                      style: TextStyle(
                                        fontFamily: 'Consolas',
                                        fontSize: _fontSize,
                                        height: 1.45,
                                        color: const Color(0xFFDCDCDC),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              // Bottom Console Output Dock
              if (_showConsoleDock)
                Expanded(
                  flex: 3,
                  child: Container(
                    decoration: BoxDecoration(
                      color: const Color(0xFF000000),
                      border: Border(
                        top: BorderSide(color: AppColors.hairlineHover),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Container(
                          height: 26,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          color: AppColors.panelBackground,
                          child: Row(
                            children: [
                              Text(
                                'Console output',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: AppColors.enabledText,
                                ),
                              ),
                              const Spacer(),
                              Tooltip(
                                message: 'Clear console',
                                child: IconButton(
                                  icon: const Icon(
                                    FluentIcons.delete,
                                    size: 11,
                                  ),
                                  onPressed: () =>
                                      setState(() => _consoleLines.clear()),
                                ),
                              ),
                              IconButton(
                                icon: const Icon(
                                  FluentIcons.chrome_close,
                                  size: 10,
                                ),
                                onPressed: () =>
                                    setState(() => _showConsoleDock = false),
                              ),
                            ],
                          ),
                        ),
                        Expanded(
                          child: SelectionArea(
                            child: ListView.builder(
                              controller: _consoleScroll,
                              padding: const EdgeInsets.all(10),
                              itemCount: _consoleLines.length,
                              itemBuilder: (ctx, i) {
                                final line = _consoleLines[i];
                                return Text(
                                  line.text,
                                  style: TextStyle(
                                    fontFamily: 'Consolas',
                                    fontSize: 12,
                                    height: 1.4,
                                    color: line.color,
                                  ),
                                );
                              },
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _menuButton(String label, List<MenuFlyoutItemBase> items) {
    return DropDownButton(
      title: Text(
        label,
        style: TextStyle(fontSize: 12, color: AppColors.subtitleText),
      ),
      trailing: const SizedBox.shrink(),
      buttonBuilder: (ctx, onOpen) => HoverButton(
        onPressed: onOpen,
        builder: (c, states) => Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: states.isHovered
                ? Colors.white.withValues(alpha: 0.08)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Text(
            label,
            style: TextStyle(fontSize: 12, color: AppColors.enabledText),
          ),
        ),
      ),
      items: items,
    );
  }

  Widget _toolbarBtn({
    required IconData icon,
    required String label,
    required Color iconColor,
    required VoidCallback? onPressed,
    bool active = false,
  }) {
    final enabled = onPressed != null;
    return HoverButton(
      onPressed: onPressed,
      builder: (ctx, states) => Container(
        margin: const EdgeInsets.symmetric(horizontal: 2),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(
          color: active
              ? AppColors.accent.withValues(alpha: 0.2)
              : states.isHovered && enabled
              ? Colors.white.withValues(alpha: 0.07)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(2.5),
        ),
        child: Opacity(
          opacity: enabled ? 1.0 : 0.35,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 16, color: iconColor),
              const SizedBox(height: 3),
              Text(
                label,
                style: TextStyle(
                  fontSize: 10.5,
                  color: AppColors.enabledText,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _toolbarDivider() => Container(
    width: 1,
    height: 30,
    margin: const EdgeInsets.symmetric(horizontal: 6),
    color: AppColors.hairline,
  );

  Widget _buildDockPanel({
    required String title,
    required VoidCallback onClose,
    required Widget child,
  }) {
    return Container(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: AppColors.hairline)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            height: 26,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            color: AppColors.cardBackground,
            child: Row(
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: AppColors.enabledText,
                  ),
                ),
                const Spacer(),
                IconButton(
                  icon: const Icon(FluentIcons.chrome_close, size: 9),
                  onPressed: onClose,
                ),
              ],
            ),
          ),
          Expanded(child: child),
        ],
      ),
    );
  }

  Widget _outlineGroupHeader(
    String title,
    bool expanded,
    VoidCallback onToggle,
  ) {
    return HoverButton(
      onPressed: onToggle,
      builder: (ctx, states) => Container(
        height: 24,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        color: states.isHovered
            ? Colors.white.withValues(alpha: 0.04)
            : Colors.transparent,
        child: Row(
          children: [
            Icon(
              expanded ? FluentIcons.chevron_down : FluentIcons.chevron_right,
              size: 9,
              color: AppColors.subtitleText,
            ),
            const SizedBox(width: 6),
            Text(
              title,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: AppColors.enabledText,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _outlineRow(EelOutlineItem item) {
    return HoverButton(
      onPressed: () => _jumpToLine(item.lineNumber),
      builder: (ctx, states) => Container(
        height: 24,
        padding: const EdgeInsets.only(left: 20, right: 8),
        color: states.isHovered
            ? Colors.white.withValues(alpha: 0.06)
            : Colors.transparent,
        child: Row(
          children: [
            if (item.isAnnotation)
              const Text(
                '{ }',
                style: TextStyle(
                  fontFamily: 'Consolas',
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF94A3B8),
                ),
              )
            else
              const Icon(
                FluentIcons.cube_shape,
                size: 12,
                color: Color(0xFFA78BFA),
              ),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                item.name,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  color: item.isAnnotation
                      ? const Color(0xFF86EFAC)
                      : AppColors.subtitleText,
                ),
              ),
            ),
            Text(
              ':${item.lineNumber}',
              style: TextStyle(
                fontFamily: 'Consolas',
                fontSize: 10,
                color: AppColors.disabledText,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
