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

  /// 启动时自动清理：距上次清理超过 7 天，或缓存+临时文件超过 50MB 时执行。
  static Future<void> autoCleanIfNeeded() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final last = prefs.getInt('last_auto_clean') ?? 0;
      final now = DateTime.now().millisecondsSinceEpoch;
      const week = 7 * 24 * 60 * 60 * 1000;
      var should = (now - last) > week;

      if (!should) {
        var size = 0;
        try {
          final tmp = await getTemporaryDirectory();
          if (await tmp.exists()) {
            await for (final e in tmp.list(recursive: true)) {
              if (e is File) size += await e.length();
            }
          }
          final cache = await getApplicationCacheDirectory();
          if (await cache.exists()) {
            await for (final e in cache.list(recursive: true)) {
              if (e is File) size += await e.length();
            }
          }
        } catch (_) {}
        if (size > 50 * 1024 * 1024) should = true;
      }

      if (should) {
        await cleanOrphans();
        await prefs.setInt('last_auto_clean', now);
      }
    } catch (_) {}
  }


  static Future<String> sizeReport() async {
    Future<int> dirSize(Directory d) async {
      var s = 0;
      if (!await d.exists()) return 0;
      try {
        await for (final e in d.list(recursive: true)) {
          if (e is File) {
            try { s += await e.length(); } catch (_) {}
          }
        }
      } catch (_) {}
      return s;
    }
    String fmt(int b) {
      final mb = b / (1024 * 1024);
      if (mb >= 1) return '${mb.toStringAsFixed(1)} MB';
      return '${(b / 1024).ceil()} KB';
    }
    final app = await getApplicationDocumentsDirectory();
    final cache = await getApplicationCacheDirectory();
    final tmp = await getTemporaryDirectory();
    final img = Directory('${app.path}/backup_images');
    final a = await dirSize(app);
    final c = await dirSize(cache);
    final t2 = await dirSize(tmp);
    final i = await dirSize(img);
    return '应用文件：${fmt(a)}\n'
        '其中备份图片：${fmt(i)}\n'
        '缓存目录：${fmt(c)}\n'
        '临时目录：${fmt(t2)}';
  }

}
