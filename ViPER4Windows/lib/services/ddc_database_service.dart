import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:viper4windows/services/file_logger.dart';

final _log = AppLogger('DdcDb');

class BuiltInDdcEntry {
  final String id;
  final String company;
  final String model;
  final String vdcText;

  const BuiltInDdcEntry({
    required this.id,
    required this.company,
    required this.model,
    required this.vdcText,
  });

  String get displayName =>
      company.isEmpty ? model : '$company - $model';
}

/// Loads the bundled JDSP4Linux headphone VDC database (`assets/DDCData.json`)
/// once lazily and provides instant search across hundreds of headphones.
class DdcDatabaseService {
  DdcDatabaseService._();
  static final DdcDatabaseService instance = DdcDatabaseService._();

  List<BuiltInDdcEntry>? _entries;
  Future<List<BuiltInDdcEntry>>? _loading;

  Future<List<BuiltInDdcEntry>> loadEntries() {
    if (_entries != null) return Future.value(_entries!);
    return _loading ??= _loadInternal();
  }

  Future<List<BuiltInDdcEntry>> _loadInternal() async {
    try {
      final raw = await rootBundle.loadString('assets/DDCData.json');
      final decoded = jsonDecode(raw);
      final list = <BuiltInDdcEntry>[];

      if (decoded is Map<String, dynamic>) {
        // JDSP4Linux DDCData.json format: { "<id>": { "Company": "...", "Model": "...", "SR_44100": "...", "SR_48000": "..." } }
        for (final entry in decoded.entries) {
          final val = entry.value;
          if (val is! Map<String, dynamic>) continue;
          final company = (val['Company'] ?? val['company'] ?? '').toString().trim();
          final model = (val['Model'] ?? val['model'] ?? entry.key).toString().trim();
          final sr44 = (val['SR_44100'] ?? '').toString().trim();
          final sr48 = (val['SR_48000'] ?? '').toString().trim();
          if (sr44.isEmpty && sr48.isEmpty) continue;
          final buf = StringBuffer();
          if (sr44.isNotEmpty) buf.writeln('SR_44100:$sr44');
          if (sr48.isNotEmpty) buf.writeln('SR_48000:$sr48');
          list.add(
            BuiltInDdcEntry(
              id: entry.key,
              company: company,
              model: model,
              vdcText: buf.toString(),
            ),
          );
        }
      } else if (decoded is List) {
        for (int i = 0; i < decoded.length; i++) {
          final val = decoded[i];
          if (val is! Map<String, dynamic>) continue;
          final company = (val['Company'] ?? val['company'] ?? '').toString().trim();
          final model = (val['Model'] ?? val['model'] ?? 'Headphone #$i').toString().trim();
          final sr44 = (val['SR_44100'] ?? '').toString().trim();
          final sr48 = (val['SR_48000'] ?? '').toString().trim();
          if (sr44.isEmpty && sr48.isEmpty) continue;
          final buf = StringBuffer();
          if (sr44.isNotEmpty) buf.writeln('SR_44100:$sr44');
          if (sr48.isNotEmpty) buf.writeln('SR_48000:$sr48');
          list.add(
            BuiltInDdcEntry(
              id: '$i',
              company: company,
              model: model,
              vdcText: buf.toString(),
            ),
          );
        }
      }

      list.sort((a, b) => a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase()));
      _entries = list;
      _log.info('Loaded ${list.length} built-in headphone profiles from DDCData.json');
      return list;
    } catch (e) {
      _log.error('Failed to load bundled DDCData.json: $e');
      _entries = [];
      return [];
    }
  }
}
