import 'dart:convert';
import 'dart:io';

import 'package:flutter/painting.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xingmubiao/src/services/image_store.dart';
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

/// 清理无用文件。
///
/// 安全原则：**只删除没有被任何数据引用的文件**。
/// 头像、打卡照片、自定义背景的路径都记录在应用数据里，只要还被引用就绝不能删；
/// 另外刚拍的照片可能还没来得及保存进数据，所以太新的文件也一律跳过。
class CleanupService {
  CleanupService._();

  /// 永久图片目录里的孤立文件，超过这个时间才会被清理。
  static const Duration _imageGrace = Duration(hours: 24);

  /// 缓存 / 临时目录里的文件，超过这个时间才会被清理。
  static const Duration _cacheGrace = Duration(hours: 1);

  /// 收集数据里所有被引用的文件路径。
  static Future<Set<String>> _referencedPaths() async {
    await LocalDataStore.init();
    final prefs = await SharedPreferences.getInstance();
    final referenced = <String>{};

    void collect(dynamic value) {
      if (value is String) {
        if (value.contains('/') || value.contains('\\')) referenced.add(value);
      } else if (value is List) {
        for (final v in value) {
          collect(v);
        }
      } else if (value is Map) {
        for (final v in value.values) {
          collect(v);
        }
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
      } else if (raw is List) {
        collect(raw);
      }
    }
    return referenced;
  }

  static Future<CleanupResult> cleanOrphans() async {
    final referenced = await _referencedPaths();
    final now = DateTime.now();

    var removed = 0;
    var freed = 0;
    var scanned = 0;

    /// 删除目录下「没被引用、且不是刚生成」的文件。
    Future<void> sweep(Directory dir, Duration grace) async {
      if (!await dir.exists()) return;
      try {
        await for (final entity in dir.list(recursive: true)) {
          if (entity is! File) continue;
          scanned++;
          if (referenced.contains(entity.path)) continue;
          try {
            final stat = await entity.stat();
            if (now.difference(stat.modified) < grace) continue;
            await entity.delete();
            removed++;
            freed += stat.size;
          } catch (_) {}
        }
      } catch (_) {}
    }

    // 1. 永久图片目录（含旧版本遗留的 backup_images*）里不再被引用的图片
    final appDir = await getApplicationDocumentsDirectory();
    await sweep(Directory('${appDir.path}/${ImageStore.dirName}'), _imageGrace);
    try {
      await for (final entity in appDir.list()) {
        if (entity is Directory &&
            ImageStore.baseName(entity.path).startsWith('backup_images')) {
          await sweep(entity, _imageGrace);
        }
      }
    } catch (_) {}

    // 2. 临时目录（导出 zip、临时图片等）
    await sweep(await getTemporaryDirectory(), _cacheGrace);

    // 3. 应用缓存目录
    try {
      await sweep(await getApplicationCacheDirectory(), _cacheGrace);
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
            try {
              s += await e.length();
            } catch (_) {}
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
    var images = await dirSize(Directory('${app.path}/${ImageStore.dirName}'));
    try {
      await for (final entity in app.list()) {
        if (entity is Directory &&
            ImageStore.baseName(entity.path).startsWith('backup_images')) {
          images += await dirSize(entity);
        }
      }
    } catch (_) {}
    final a = await dirSize(app);
    final c = await dirSize(cache);
    final t = await dirSize(tmp);
    return '应用文件：${fmt(a)}\n'
        '其中图片（头像、打卡照片、背景）：${fmt(images)}\n'
        '缓存目录：${fmt(c)}\n'
        '临时目录：${fmt(t)}';
  }
}
