import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

bool isMissingSimulatorProtection(PlatformException error) =>
    error.code == 'MEDIA_STORAGE_UNAVAILABLE' &&
    error.details == 'simulator_protection_missing';

/// Debug simulator only. No user media and no assertion of device protection.
/// The native channel still validates paths, file types, backup exclusion and
/// capacity. Only a nil protection readback is supported for this separate root.
abstract final class SimulatorMediaFixture {
  static const _channel = MethodChannel('chatflow/synthetic_media_storage');

  static Future<Map<Object?, Object?>> _read(String method,
      [Map<String, String>? arguments]) async {
    final result =
        await _channel.invokeMapMethod<Object?, Object?>(method, arguments);
    if (result == null ||
        result['protected'] != false ||
        result['backupExcluded'] != true) {
      throw StateError('Invalid simulator storage receipt');
    }
    return result;
  }

  static Future<(Directory, int)> _inspect() async {
    final info = await _read('pendingMediaDirectory');
    final path = info['path'];
    final bytes = info['availableBytes'];
    if (path is! String ||
        !p.posix.isAbsolute(path) ||
        p.posix.normalize(path) != path ||
        p.posix.basename(path) != 'synthetic-outbox-v1' ||
        bytes is! int ||
        bytes < 0) {
      throw StateError('Invalid simulator storage directory');
    }
    return (Directory(path), bytes);
  }

  static Future<Directory> directory() async => (await _inspect()).$1;
  static Future<int> availableBytes() async => (await _inspect()).$2;

  static Future<void> seal(String scope, String? sourceId) async {
    await _read('sealPendingFiles',
        {'scope': scope, if (sourceId != null) 'sourceId': sourceId});
  }
}
