import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xingmubiao/src/storage/local_data_store.dart';

class CleanupResult {
  const CleanupResult({
    required this.removedFiles,
    required this.freedBytes,
    required this.scannedFiles,
  });

  final int removedFiles;
  final int freedBytes;
  final int scannedFiles;

  String get freedText {
    final mb = freedBytes / (1024 * 1024);
    if (mb >= 1) return '${mb.toStringAsFixed(1)} MB';
    return '${(freedBytes / 1024).ceil()} KB';
  }
}

class CleanupService {
  CleanupService._();

  static Future<CleanupResult> cleanOrphans() async {
    await LocalDataStore.init();
    final prefs = await SharedPreferences.getInstance();
    final referenced = <String>{};

    void collect(dynamic value) {
      if (value is String) {
        if (value.contains('/') || value.contains('\\')) referenced.add(value);
      } else if (value is List) {
        for (final v in value) collect(v);
      } else if (value is Map) {
        for (final v in value.values) collect(v);
      }
    }

    for (final key in prefs.getKeys()) {
      final raw = prefs.get(key);
      if (raw is String) {
        try {
          collect(jsonDecode(raw));
        } catch (_) {
          collect(raw);
        }
      }
    }

    final appDir = await getApplicationDocumentsDirectory();
    final imgDir = Directory('${appDir.path}/backup_images');
    var removed = 0;
    var freed = 0;
    var scanned = 0;

    if (await imgDir.exists()) {
      await for (final entity in imgDir.list(recursive: true)) {
        if (entity is! File) continue;
        scanned++;
        if (!referenced.contains(entity.path)) {
          try {
            final len = await entity.length();
            await entity.delete();
            removed++;
            freed += len;
          } catch (_) {}
        }
      }
    }

    final tmp = await getTemporaryDirectory();
    try {
      await for (final entity in tmp.list()) {
        if (entity is File && entity.path.contains('xingmubiao_backup_')) {
          scanned++;
          try {
            final len = await entity.length();
            await entity.delete();
            removed++;
            freed += len;
          } catch (_) {}
        }
      }
    } catch (_) {}

    return CleanupResult(
      removedFiles: removed,
      freedBytes: freed,
      scannedFiles: scanned,
    );
  }
}
