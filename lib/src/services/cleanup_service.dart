import 'dart:convert';
import 'dart:io';

import 'package:flutter/painting.dart';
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

    var removed = 0;
    var freed = 0;
    var scanned = 0;

    Future<void> deleteIfOrphan(File file) async {
      scanned++;
      if (referenced.contains(file.path)) return;
      try {
        final len = await file.length();
        await file.delete();
        removed++;
        freed += len;
      } catch (_) {}
    }

    // 1. backup_images 里不再被引用的图片
    final appDir = await getApplicationDocumentsDirectory();
    final imgDir = Directory('${appDir.path}/backup_images');
    if (await imgDir.exists()) {
      await for (final entity in imgDir.list(recursive: true)) {
        if (entity is File) await deleteIfOrphan(entity);
      }
    }

    // 2. 临时目录全部清掉（导出 zip、临时图片等）
    final tmp = await getTemporaryDirectory();
    if (await tmp.exists()) {
      await for (final entity in tmp.list(recursive: true)) {
        if (entity is File) {
          scanned++;
          try {
            final len = await entity.length();
            await entity.delete();
            removed++;
            freed += len;
          } catch (_) {}
        }
      }
    }

    // 3. 应用缓存目录
    try {
      final cacheDir = await getApplicationCacheDirectory();
      if (await cacheDir.exists()) {
        await for (final entity in cacheDir.list(recursive: true)) {
          if (entity is File) {
            scanned++;
            try {
              final len = await entity.length();
              await entity.delete();
              removed++;
              freed += len;
            } catch (_) {}
          }
        }
      }
    } catch (_) {}

    // 4. Flutter 内存图片缓存
    try {
      PaintingBinding.instance.imageCache.clear();
      PaintingBinding.instance.imageCache.clearLiveImages();
    } catch (_) {}

    return CleanupResult(
      removedFiles: removed,
      freedBytes: freed,
      scannedFiles: scanned,
    );
  }
}
