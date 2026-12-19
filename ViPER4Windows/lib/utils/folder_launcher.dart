import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:viper4windows/services/file_logger.dart';
import 'package:win32/win32.dart';

final _log = AppLogger('FolderLauncher');

/// Opens local Windows directories directly via Win32 `ShellExecuteW("explore")`
/// with zero `Process.run`, zero `cmd.exe`, and zero PowerShell child spawning.
class FolderLauncher {
  static final RegExp _localDriveRootRe = RegExp(r'^[A-Za-z]:\\');

  /// Test hook invoked instead of Win32 `ShellExecuteW` after path validation
  /// and optional directory creation succeed.
  @visibleForTesting
  static bool Function(String path, {required bool createIfMissing})?
      debugOpenHandler;

  /// Validates and opens a local Windows directory [path] in File Explorer.
  ///
  /// Strictly requires a drive-rooted local path (`X:\...`), refusing empty
  /// strings, NUL bytes, URI schemes (`://`, `shell:`, `ms-settings:`), UNC
  /// shares (`\\server\share`), device prefixes (`\\?\`), relative paths,
  /// files, and symlinks/NTFS junctions so `ShellExecuteW` can never execute a
  /// file, invoke a URL handler, or trigger an outbound SMB request.
  static bool openDirectory(String path, {bool createIfMissing = true}) {
    final trimmed = path.trim();
    if (trimmed.isEmpty ||
        trimmed.contains('\u0000') ||
        trimmed.contains('://') ||
        trimmed.startsWith(r'\\') ||
        trimmed.startsWith('//')) {
      _log.warning('Refused invalid folder path: "$path"');
      return false;
    }

    final normalized = p.normalize(trimmed);
    if (!_localDriveRootRe.hasMatch(normalized)) {
      _log.warning('Refused non-local or relative folder path: "$path"');
      return false;
    }

    final entityType = FileSystemEntity.typeSync(normalized, followLinks: false);
    if (entityType != FileSystemEntityType.directory &&
        entityType != FileSystemEntityType.notFound) {
      _log.warning('Refused non-directory path ($entityType): "$normalized"');
      return false;
    }

    if (entityType == FileSystemEntityType.notFound) {
      if (!createIfMissing) {
        _log.warning('Directory does not exist: "$normalized"');
        return false;
      }
      try {
        Directory(normalized).createSync(recursive: true);
      } catch (e) {
        _log.error('Could not create directory "$normalized": $e');
        return false;
      }
    }

    if (FileSystemEntity.typeSync(normalized, followLinks: false) !=
        FileSystemEntityType.directory) {
      _log.warning('Target path is not a local directory: "$normalized"');
      return false;
    }

    final hook = debugOpenHandler;
    if (hook != null) {
      return hook(normalized, createIfMissing: createIfMissing);
    }

    if (!Platform.isWindows) return false;

    final verbPtr = 'explore'.toNativeUtf16();
    final pathPtr = normalized.toNativeUtf16();
    try {
      final rc = ShellExecute(
        NULL,
        verbPtr,
        pathPtr,
        nullptr,
        nullptr,
        SW_SHOWNORMAL,
      );
      if (rc <= 32) {
        _log.error('ShellExecuteW explore failed (rc=$rc) for "$normalized"');
        return false;
      }
      return true;
    } catch (e) {
      _log.error('ShellExecuteW threw for "$normalized": $e');
      return false;
    } finally {
      calloc.free(verbPtr);
      calloc.free(pathPtr);
    }
  }
}
