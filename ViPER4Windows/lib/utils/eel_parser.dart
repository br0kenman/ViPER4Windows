import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Safe multi-encoding text reader/decoder for EEL2 scripts and legacy files.
///
/// Properly decodes UTF-8 (with or without BOM), UTF-16 LE BOM (`FF FE`),
/// UTF-16 BE BOM (`FE FF`), and falls back cleanly to ISO-8859-1 / Latin-1 for
/// legacy Windows-1252 scripts without ever throwing [FormatException].
/// Enforces a safe upper byte limit and strips embedded NUL code units so
/// oversized or corrupt files cannot exhaust RAM or truncate C++ strings.
class EelFileCodec {
  static const int maxScriptBytes = 2 * 1024 * 1024; // 2 MB cap (>1 MB SHM slot)

  static String decodeBytes(Uint8List bytes) {
    if (bytes.isEmpty) return '';

    String decoded;
    if (bytes.length >= 3 &&
        bytes[0] == 0xEF &&
        bytes[1] == 0xBB &&
        bytes[2] == 0xBF) {
      final slice = bytes.sublist(3);
      try {
        decoded = utf8.decode(slice);
      } catch (_) {
        decoded = latin1.decode(slice, allowInvalid: true);
      }
    } else if (bytes.length >= 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
      // UTF-16 LE BOM
      final count = (bytes.length - 2) ~/ 2;
      final units = Uint16List(count);
      for (int i = 0; i < count; i++) {
        final offset = 2 + i * 2;
        units[i] = bytes[offset] | (bytes[offset + 1] << 8);
      }
      decoded = String.fromCharCodes(units);
    } else if (bytes.length >= 2 && bytes[0] == 0xFE && bytes[1] == 0xFF) {
      // UTF-16 BE BOM
      final count = (bytes.length - 2) ~/ 2;
      final units = Uint16List(count);
      for (int i = 0; i < count; i++) {
        final offset = 2 + i * 2;
        units[i] = (bytes[offset] << 8) | bytes[offset + 1];
      }
      decoded = String.fromCharCodes(units);
    } else {
      try {
        decoded = utf8.decode(bytes);
      } catch (_) {
        decoded = latin1.decode(bytes, allowInvalid: true);
      }
    }

    return stripBom(decoded).replaceAll('\u0000', '');
  }

  static String stripBom(String text) {
    if (text.isNotEmpty && text.codeUnitAt(0) == 0xFEFF) {
      return text.substring(1);
    }
    return text;
  }

  static String readFileSync(String path, {int maxBytes = maxScriptBytes}) {
    final file = File(path);
    final len = file.lengthSync();
    if (len > maxBytes) {
      throw FileSystemException(
        'Script exceeds ${(maxBytes / (1024 * 1024)).toStringAsFixed(0)} MB safety limit ($len bytes)',
        path,
      );
    }
    return decodeBytes(file.readAsBytesSync());
  }

  static Future<String> readFile(
    String path, {
    int maxBytes = maxScriptBytes,
  }) async {
    final file = File(path);
    final len = await file.length();
    if (len > maxBytes) {
      throw FileSystemException(
        'Script exceeds ${(maxBytes / (1024 * 1024)).toStringAsFixed(0)} MB safety limit ($len bytes)',
        path,
      );
    }
    return decodeBytes(await file.readAsBytes());
  }
}

class EelParameter {
  final String key;
  final String label;
  final double defaultValue;
  final double min;
  final double max;
  final double step;
  final List<String> options; // Non-empty for {Opt1,Opt2,...} list params
  /// Optional explicit numeric value per option (e.g. `{64,128,256,512,1024,2048,4096}`).
  /// When empty, option index `i` maps to `min + i * step`.
  final List<double> optionValues;

  const EelParameter({
    required this.key,
    required this.label,
    required this.defaultValue,
    required this.min,
    required this.max,
    required this.step,
    this.options = const [],
    this.optionValues = const [],
  });

  bool get isList => options.isNotEmpty;

  /// Returns the EEL2 numeric value corresponding to ComboBox [index].
  double valueForOptionIndex(int index) {
    if (options.isEmpty) return defaultValue;
    final clampedIdx = index.clamp(0, options.length - 1);
    if (optionValues.length == options.length) {
      return optionValues[clampedIdx];
    }
    final s = step > 0 ? step : 1.0;
    return (min + clampedIdx * s).clamp(min, max).toDouble();
  }

  /// Resolves the nearest ComboBox option index for a numeric parameter [value].
  int optionIndexForValue(double value) {
    if (options.isEmpty) return 0;
    if (optionValues.length == options.length) {
      int bestIdx = 0;
      double bestDist = double.infinity;
      for (int i = 0; i < optionValues.length; i++) {
        final d = (optionValues[i] - value).abs();
        if (d < bestDist) {
          bestDist = d;
          bestIdx = i;
        }
      }
      return bestIdx;
    }
    final s = step > 0 ? step : 1.0;
    return ((value - min) / s).round().clamp(0, options.length - 1);
  }
}

class EelOutlineItem {
  final String name;
  final int lineNumber; // 1-based line number
  final bool isAnnotation;

  const EelOutlineItem({
    required this.name,
    required this.lineNumber,
    required this.isAnnotation,
  });
}

class EelScriptMetadata {
  final String description;
  final String author;
  final List<String> tags;
  final List<EelParameter> parameters;

  const EelScriptMetadata({
    required this.description,
    required this.author,
    required this.tags,
    required this.parameters,
  });
}

class EelParser {
  // Matches JDSP4Linux & JSFX EEL2 header parameter declarations (with or without leading `//`):
  //   varName:defaultVal<min,max,step>Label
  //   varName:defaultVal<min,max>Label
  //   varName:<min,max>Label
  //   varName:defaultVal<min,max,step{Opt1,Opt2,...}>Label
  //   varName:defaultVal<min,max,{Opt1,Opt2,...}>Label
  static final RegExp _paramRegex = RegExp(
    r'^([a-zA-Z_][a-zA-Z0-9_]*)\s*:\s*([-+]?[0-9]*\.?[0-9]+)?\s*<\s*([-+]?[0-9]*\.?[0-9]+)\s*,\s*([-+]?[0-9]*\.?[0-9]+)(?:\s*,\s*([-+]?[0-9]*\.?[0-9]+)?)?(?:\s*\{([^}]*)\})?\s*>\s*(.*)$',
  );

  // Matches JDSP4Linux discrete value-list header declarations without `<min,max>`:
  //   //fftsize:{64,128,256,512,1024,2048,4096}FFT Size
  static final RegExp _valueListParamRegex = RegExp(
    r'^([a-zA-Z_][a-zA-Z0-9_]*)\s*:\s*([-+]?[0-9]*\.?[0-9]+)?\s*\{([^}]+)\}\s*(.*)$',
  );

  static const Set<String> _reservedHeaderKeys = {
    'desc',
    'author',
    'tags',
    'in_pin',
    'out_pin',
    'options',
    'import',
  };

  static final RegExp _funcRegex = RegExp(
    r'^\s*function\s+([a-zA-Z_][a-zA-Z0-9_]*\s*\([^)]*\))',
  );

  static final RegExp _trailingOptionsRe = RegExp(r'\s*\{([^}]+)\}\s*$');

  static final RegExp _initAssignRe = RegExp(
    r'(?<=^|;)\s*([a-zA-Z_][a-zA-Z0-9_]*)\s*=\s*([-+]?(?:\d+\.?\d*|\.\d+)(?:[eE][-+]?\d+)?)\s*;',
  );

  static String? _extractDirective(String trimmed) {
    if (!trimmed.startsWith('@')) return null;
    final m = RegExp(r'^(@[a-zA-Z0-9_]+)').firstMatch(trimmed);
    return m?.group(1);
  }

  /// Strips comments from a single line while updating multiline `/* ... */`
  /// block-comment state, returning only the executable code portion.
  static ({String code, bool inBlockComment}) _stripLineComments(
    String line,
    bool inBlockComment,
  ) {
    final buf = StringBuffer();
    int i = 0;
    bool inBlock = inBlockComment;
    bool inString = false;
    while (i < line.length) {
      if (inBlock) {
        final endIdx = line.indexOf('*/', i);
        if (endIdx < 0) {
          return (code: buf.toString(), inBlockComment: true);
        }
        inBlock = false;
        i = endIdx + 2;
        continue;
      }
      final ch = line[i];
      if (inString) {
        buf.write(ch);
        if (ch == '\\' && i + 1 < line.length) {
          buf.write(line[i + 1]);
          i += 2;
          continue;
        }
        if (ch == '"') inString = false;
        i++;
        continue;
      }
      if (ch == '"') {
        inString = true;
        buf.write(ch);
        i++;
        continue;
      }
      if (ch == '/' && i + 1 < line.length && line[i + 1] == '/') {
        break;
      }
      if (ch == '/' && i + 1 < line.length && line[i + 1] == '*') {
        inBlock = true;
        i += 2;
        continue;
      }
      buf.write(ch);
      i++;
    }
    return (code: buf.toString(), inBlockComment: inBlock);
  }

  /// Extracts first explicit numeric variable assignments from `@init` / `@slider`
  /// sections (supporting multi-statement lines and scientific literals while
  /// ignoring comments and `@block`/`@sample`).
  static Map<String, double> extractInitValues(String content) {
    final clean = EelFileCodec.stripBom(content);
    return _extractInitAssignments(clean.split(RegExp(r'\r?\n')));
  }

  /// Parses EEL script metadata (`desc:`, `author:`, `tags:`) and UI parameters
  /// (numeric sliders, `<min,max,step{Opt1,Opt2}>` and `<min,max,{Opt1,Opt2}>`
  /// lists, trailing `{Opt1,Opt2}`, JDSP4Linux `//`-prefixed headers, and
  /// `{64,128,...}` discrete value lists).
  static EelScriptMetadata parse(String content) {
    final cleanContent = EelFileCodec.stripBom(content);
    String description = 'No description available.';
    String author = '';
    final tags = <String>[];
    final params = <EelParameter>[];
    final seenParamKeys = <String>{};

    final lines = cleanContent.split(RegExp(r'\r?\n'));
    final initValues = _extractInitAssignments(lines);

    for (final rawLine in lines) {
      final line = rawLine.trim();
      final dir = _extractDirective(line);
      if (dir == '@init' ||
          dir == '@slider' ||
          dir == '@sample' ||
          dir == '@block') {
        break;
      }
      if (line.isEmpty) continue;

      final isCommented = line.startsWith('//');
      final candidate = isCommented ? line.substring(2).trim() : line;
      if (candidate.isEmpty) continue;

      if (!isCommented) {
        if (candidate.startsWith('desc:')) {
          description = candidate.substring(5).trim();
          continue;
        }
        if (candidate.startsWith('author:')) {
          author = candidate.substring(7).trim();
          continue;
        }
        if (candidate.startsWith('tags:')) {
          tags.addAll(
            candidate
                .substring(5)
                .split(RegExp(r'[,\s]+'))
                .where((t) => t.trim().isNotEmpty),
          );
          continue;
        }
      }

      final match = _paramRegex.firstMatch(candidate);
      if (match != null) {
        final key = match.group(1)!;
        if (_reservedHeaderKeys.contains(key) || !seenParamKeys.add(key)) {
          continue;
        }
        final defStr = match.group(2);
        final rawMin = double.tryParse(match.group(3)!);
        final rawMax = double.tryParse(match.group(4)!);
        final a = (rawMin != null && rawMin.isFinite) ? rawMin : 0.0;
        final b = (rawMax != null && rawMax.isFinite) ? rawMax : 1.0;
        final minVal = a <= b ? a : b;
        final maxVal = a <= b ? b : a;
        final rawStep = double.tryParse(match.group(5) ?? '');
        var optGroup = match.group(6);
        var label = (match.group(7) ?? '').trim();

        // Also support `{Off,On}` at the end of the label (e.g. OT_RCInflator)
        if (optGroup == null) {
          final tailOpt = _trailingOptionsRe.firstMatch(label);
          if (tailOpt != null) {
            optGroup = tailOpt.group(1);
            label = label.substring(0, tailOpt.start).trim();
          }
        }

        final options = optGroup == null
            ? const <String>[]
            : optGroup
                .split(',')
                .map((s) => s.trim())
                .where((s) => s.isNotEmpty)
                .toList();

        final stepVal = (rawStep != null && rawStep.isFinite && rawStep > 0)
            ? rawStep
            : (options.isNotEmpty
                ? 1.0
                : ((maxVal - minVal) <= 2.0 ? 0.01 : 0.1));

        final parsedDefRaw = defStr != null ? double.tryParse(defStr) : null;
        final parsedDef =
            (parsedDefRaw != null && parsedDefRaw.isFinite) ? parsedDefRaw : null;
        final initVal = initValues[key];
        final resolvedDef =
            (parsedDef ?? initVal ?? minVal).clamp(minVal, maxVal).toDouble();

        params.add(
          EelParameter(
            key: key,
            label: label.isEmpty ? key : label,
            defaultValue: resolvedDef,
            min: minVal,
            max: maxVal,
            step: stepVal > 0 ? stepVal : 0.01,
            options: options,
          ),
        );
        continue;
      }

      // Discrete value-list declaration without `<min,max>`:
      // e.g. `//fftsize:{64,128,256,512,1024,2048,4096}FFT Size`
      final listMatch = _valueListParamRegex.firstMatch(candidate);
      if (listMatch != null) {
        final key = listMatch.group(1)!;
        if (_reservedHeaderKeys.contains(key) || seenParamKeys.contains(key)) {
          continue;
        }
        final rawOpts = listMatch
            .group(3)!
            .split(',')
            .map((s) => s.trim())
            .where((s) => s.isNotEmpty)
            .toList();
        if (rawOpts.length < 2) continue;

        final parsedNums = <double>[];
        bool allNumeric = true;
        for (final opt in rawOpts) {
          final v = double.tryParse(opt);
          if (v == null || !v.isFinite) {
            allNumeric = false;
            break;
          }
          parsedNums.add(v);
        }

        final defStr = listMatch.group(2);
        final parsedDefRaw = defStr != null ? double.tryParse(defStr) : null;
        final parsedDef =
            (parsedDefRaw != null && parsedDefRaw.isFinite) ? parsedDefRaw : null;
        final initVal = initValues[key];
        final label = (listMatch.group(4) ?? '').trim();

        seenParamKeys.add(key);
        if (allNumeric) {
          double minVal = parsedNums.first;
          double maxVal = parsedNums.first;
          for (final n in parsedNums) {
            if (n < minVal) minVal = n;
            if (n > maxVal) maxVal = n;
          }
          final targetDef = parsedDef ?? initVal ?? parsedNums.first;
          double snappedDef = parsedNums.first;
          double bestDist = double.infinity;
          for (final n in parsedNums) {
            final d = (n - targetDef).abs();
            if (d < bestDist) {
              bestDist = d;
              snappedDef = n;
            }
          }
          params.add(
            EelParameter(
              key: key,
              label: label.isEmpty ? key : label,
              defaultValue: snappedDef,
              min: minVal,
              max: maxVal,
              step: 1.0,
              options: rawOpts,
              optionValues: parsedNums,
            ),
          );
        } else {
          final maxIdx = (rawOpts.length - 1).toDouble();
          final resolvedDef =
              (parsedDef ?? initVal ?? 0.0).clamp(0.0, maxIdx).toDouble();
          params.add(
            EelParameter(
              key: key,
              label: label.isEmpty ? key : label,
              defaultValue: resolvedDef,
              min: 0.0,
              max: maxIdx,
              step: 1.0,
              options: rawOpts,
            ),
          );
        }
      }
    }

    return EelScriptMetadata(
      description: description,
      author: author,
      tags: tags,
      parameters: params,
    );
  }

  static Map<String, double> _extractInitAssignments(List<String> lines) {
    final map = <String, double>{};
    bool inInit = false;
    bool inBlockComment = false;
    for (final raw in lines) {
      final trimmed = raw.trim();
      final dir = _extractDirective(trimmed);
      if (dir == '@init' || dir == '@slider') {
        inInit = true;
        inBlockComment = false;
        continue;
      }
      if (dir != null) {
        inInit = false;
        inBlockComment = false;
        continue;
      }
      if (!inInit) continue;
      final stripped = _stripLineComments(raw, inBlockComment);
      inBlockComment = stripped.inBlockComment;
      if (stripped.code.isEmpty) continue;
      for (final m in _initAssignRe.allMatches(stripped.code)) {
        final key = m.group(1)!;
        final v = double.tryParse(m.group(2)!);
        if (v != null && v.isFinite && !map.containsKey(key)) {
          map[key] = v;
        }
      }
    }
    return map;
  }

  /// Extracts Code Outline annotations (`@init`, `@block`, `@sample`, `@slider`)
  /// and `function Name(args)` definitions with 1-based line numbers for the
  /// EEL Scripting IDE outline tree ().
  static ({List<EelOutlineItem> annotations, List<EelOutlineItem> functions})
  parseOutline(String content) {
    final cleanContent = EelFileCodec.stripBom(content);
    final annotations = <EelOutlineItem>[];
    final functions = <EelOutlineItem>[];
    final lines = cleanContent.split(RegExp(r'\r?\n'));

    for (int i = 0; i < lines.length; i++) {
      final lineNum = i + 1;
      final trimmed = lines[i].trim();
      final dir = _extractDirective(trimmed);
      if (dir == '@init' ||
          dir == '@sample' ||
          dir == '@block' ||
          dir == '@slider') {
        annotations.add(
          EelOutlineItem(
            name: dir!,
            lineNumber: lineNum,
            isAnnotation: true,
          ),
        );
        continue;
      }

      final fnMatch = _funcRegex.firstMatch(lines[i]);
      if (fnMatch != null) {
        functions.add(
          EelOutlineItem(
            name: fnMatch.group(1)!.trim(),
            lineNumber: lineNum,
            isAnnotation: false,
          ),
        );
      }
    }

    return (annotations: annotations, functions: functions);
  }

  static String _formatParamNumber(double raw) {
    if (raw == raw.roundToDouble() && raw.abs() < 9e15) {
      return raw.toInt().toString();
    }
    final fixed = raw
        .toStringAsFixed(6)
        .replaceFirst(RegExp(r'0+$'), '')
        .replaceFirst(RegExp(r'\.$'), '');
    return fixed == '-0' ? '0' : fixed;
  }

  /// Section-scoped parameter injector that preserves original line endings
  /// (`\r\n` vs `\n`) and NEVER mutates `@block` or `@sample` code:
  /// 1. In the header section (before first `@init`/`@slider`/`@block`/`@sample`),
  ///    updates `key:<default><min,max...>`, `//key:<default><min,max...>`, and
  ///    `//key:<default>{v1,v2,...}` so `LiveprogWrapper` pre-registers the
  ///    value directly into the EEL2 VM via `NSEEL_VM_regvar`.
  /// 2. In `@init` / `@slider` sections (outside comments), updates the first
  ///    explicit `key = <number>;` assignment if present.
  static String injectParameters(
    String content,
    Map<String, double> overrides,
  ) {
    final clean = EelFileCodec.stripBom(content);
    if (overrides.isEmpty) return clean;

    final validEntries = <String, String>{};
    for (final entry in overrides.entries) {
      if (entry.value.isFinite) {
        validEntries[entry.key] = _formatParamNumber(entry.value);
      }
    }
    if (validEntries.isEmpty) return clean;

    final hdrRegexes = <String, RegExp>{
      for (final key in validEntries.keys)
        key: RegExp(
          '^([ \\t]*(?://[ \\t]*)?)${RegExp.escape(key)}([ \\t]*:[ \\t]*)([-+]?[0-9]*\\.?[0-9]+)?([ \\t]*[<\\{])',
        ),
    };
    final assignRegexes = <String, RegExp>{
      for (final key in validEntries.keys)
        key: RegExp(
          '(?<=^|;)([ \\t]*)${RegExp.escape(key)}([ \\t]*=[ \\t]*)([-+]?(?:\\d+\\.?\\d*|\\.\\d+)(?:[eE][-+]?\\d+)?)([ \\t]*;)',
        ),
    };

    final updatedHeader = <String>{};
    final updatedInit = <String>{};

    // Preserve exact line endings (`\r\n` vs `\n`).
    final lineTokenRe = RegExp(r'[^\r\n]*(\r\n|\n|$)');
    final out = StringBuffer();
    int section = 0; // 0 = header, 1 = @init/@slider, 2 = @block/@sample/other
    bool inBlockComment = false;

    for (final match in lineTokenRe.allMatches(clean)) {
      if (match.start == match.end) break;
      final token = match.group(0)!;
      final eol = match.group(1)!;
      var line = token.substring(0, token.length - eol.length);

      final trimmed = line.trim();
      final dir = _extractDirective(trimmed);
      if (dir != null) {
        if (dir == '@init' || dir == '@slider') {
          section = 1;
        } else {
          section = 2;
        }
        inBlockComment = false;
        out.write(line);
        out.write(eol);
        continue;
      }

      if (section == 0) {
        for (final entry in validEntries.entries) {
          if (updatedHeader.contains(entry.key)) continue;
          final re = hdrRegexes[entry.key]!;
          if (re.hasMatch(line)) {
            line = line.replaceFirstMapped(
              re,
              (m) =>
                  '${m.group(1)}${entry.key}${m.group(2)}${entry.value}${m.group(4)}',
            );
            updatedHeader.add(entry.key);
            break;
          }
        }
      } else if (section == 1) {
        final stripped = _stripLineComments(line, inBlockComment);
        final wasInBlock = inBlockComment;
        inBlockComment = stripped.inBlockComment;

        if (!wasInBlock && stripped.code.isNotEmpty) {
          // Only rewrite inside the non-comment prefix of the line (before `//` or `/*`).
          final commentStart = _firstCommentIndex(line);
          var codePart =
              commentStart >= 0 ? line.substring(0, commentStart) : line;
          final commentPart =
              commentStart >= 0 ? line.substring(commentStart) : '';

          for (final entry in validEntries.entries) {
            if (updatedInit.contains(entry.key)) continue;
            final re = assignRegexes[entry.key]!;
            if (re.hasMatch(codePart)) {
              codePart = codePart.replaceFirstMapped(
                re,
                (m) =>
                    '${m.group(1)}${entry.key}${m.group(2)}${entry.value}${m.group(4)}',
              );
              updatedInit.add(entry.key);
            }
          }
          line = '$codePart$commentPart';
        }
      }

      out.write(line);
      out.write(eol);
    }

    return out.toString();
  }

  static int _firstCommentIndex(String line) {
    bool inString = false;
    for (int i = 0; i < line.length - 1; i++) {
      final ch = line[i];
      if (inString) {
        if (ch == '\\') {
          i++;
        } else if (ch == '"') {
          inString = false;
        }
        continue;
      }
      if (ch == '"') {
        inString = true;
      } else if (ch == '/' && (line[i + 1] == '/' || line[i + 1] == '*')) {
        return i;
      }
    }
    return -1;
  }
}
