import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:archive/archive_io.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xingmubiao/src/models/checkin.dart';
import 'package:xingmubiao/src/models/goal.dart';
import 'package:xingmubiao/src/models/point.dart';
import 'package:xingmubiao/src/models/reward.dart';
import 'package:xingmubiao/src/models/user.dart';
import 'package:xingmubiao/src/services/checkin_service.dart';
import 'package:xingmubiao/src/services/goal_service.dart';
import 'package:xingmubiao/src/services/point_service.dart';
import 'package:xingmubiao/src/services/reward_service.dart';
import 'package:xingmubiao/src/services/user_service.dart';
import 'package:xingmubiao/src/storage/local_data_store.dart';

/// 备份/恢复过程中可预期的错误，[message] 可以直接展示给用户。
class BackupException implements Exception {
  BackupException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// 一份备份（或当前本机数据）里各类内容的数量，用于导出/导入前后核对。
class BackupSummary {
  const BackupSummary({
    required this.users,
    required this.goals,
    required this.checkins,
    required this.points,
    required this.rewards,
    required this.images,
    required this.settings,
  });

  final int users;
  final int goals;
  final int checkins;
  final int points;
  final int rewards;
  final int images;
  final int settings;

  Map<String, int> toJson() => {
        'users': users,
        'goals': goals,
        'checkins': checkins,
        'points': points,
        'rewards': rewards,
        'images': images,
        'settings': settings,
      };

  /// 多行文本，用于对话框。
  String toMultiline() => '成员：$users 人\n'
      '目标：$goals 个\n'
      '打卡记录：$checkins 条\n'
      '积分记录：$points 条\n'
      '奖励（心愿）：$rewards 个\n'
      '图片：$images 张\n'
      '设置项：$settings 项';
}

class ExportResult {
  const ExportResult({
    required this.summary,
    required this.missingImages,
    required this.warnings,
    required this.sizeBytes,
  });

  final BackupSummary summary;

  /// 数据里引用了、但手机上已经找不到文件的图片数量（无法放进备份）。
  final int missingImages;
  final List<String> warnings;
  final int sizeBytes;

  String get sizeText {
    final mb = sizeBytes / (1024 * 1024);
    if (mb >= 1) return '${mb.toStringAsFixed(1)} MB';
    return '${(sizeBytes / 1024).ceil()} KB';
  }
}

/// 已读取并通过校验、但还没有写入本机的备份。
class BackupPackage {
  const BackupPackage({
    required this.path,
    required this.isZip,
    required this.version,
    required this.exportedAt,
    required this.data,
    required this.summary,
    required this.imageNames,
  });

  final String path;
  final bool isZip;
  final int version;
  final DateTime? exportedAt;
  final Map<String, dynamic> data;
  final BackupSummary summary;
  final List<String> imageNames;

  String get exportedAtText {
    final t = exportedAt;
    if (t == null) return '未知';
    String two(int n) => n.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
  }
}

class ImportResult {
  const ImportResult({
    required this.summary,
    required this.restoredImages,
    required this.warnings,
  });

  /// 导入完成后，从本机存储重新读出来的实际数量。
  final BackupSummary summary;
  final int restoredImages;
  final List<String> warnings;
}

class BackupService {
  BackupService._();

  static const int _backupVersion = 3;
  static const String _dataFileName = 'xingmubiao_data.json';
  static const String _imageDirPrefix = 'backup_images';
  static const String _bgImageKeyPart = 'custom_bg_image';

  /// 以 JSON 数组形式保存的业务数据。
  static const List<String> _listKeys = [
    'users',
    'goals',
    'checkins',
    'points',
    'rewards',
  ];

  /// 业务数据里可能保存图片路径的字段。
  static const List<String> _imageFields = [
    'avatarUrl',
    'imageUrl',
    'imageUrls',
  ];

  static const Map<String, String> _recordLabels = {
    'users': '成员',
    'goals': '目标',
    'checkins': '打卡记录',
    'points': '积分记录',
    'rewards': '奖励',
  };

  // ---------------------------------------------------------------------------
  // 导出
  // ---------------------------------------------------------------------------

  /// 把本应用的全部设置、数据和图片打成一个 zip，并调起系统分享。
  ///
  /// 打包完成后会重新打开生成的 zip 逐项核对，核对通过才会分享。
  static Future<ExportResult> exportAll({ValueNotifier<String>? progress}) async {
    progress?.value = '正在读取数据...';
    await LocalDataStore.init();
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final data = _readAllPrefs(prefs);

    final warnings = <String>[];
    final collector = _ImageCollector();
    _transformImages(data, collector.map, warnings);

    final summary = _summarize(data, collector.relToAbs.length);
    final manifest = <String, dynamic>{
      'version': _backupVersion,
      'app': 'xingmubiao',
      'exportedAt': DateTime.now().toIso8601String(),
      'imageCount': collector.relToAbs.length,
      'summary': summary.toJson(),
      'data': data,
    };
    final jsonBytes = Uint8List.fromList(utf8.encode(jsonEncode(manifest)));

    final dir = await getTemporaryDirectory();
    _cleanupOldExports(dir);
    final zipPath =
        '${dir.path}/xingmubiao_backup_${_stamp(DateTime.now())}.zip';

    progress?.value = '正在打包数据...';
    final encoder = ZipFileEncoder();
    encoder.create(zipPath);
    try {
      encoder.addArchiveFile(
        ArchiveFile(_dataFileName, jsonBytes.length, jsonBytes),
      );
      final total = collector.relToAbs.length;
      var done = 0;
      for (final entry in collector.relToAbs.entries) {
        // 图片本身已经是压缩格式，直接存储，速度更快、占内存更少。
        await encoder.addFile(File(entry.value), entry.key, ZipFileEncoder.STORE);
        done++;
        progress?.value = '正在打包图片 $done/$total...';
        // 让出一帧，保证进度提示能刷新、界面不假死。
        await Future<void>.delayed(Duration.zero);
      }
    } catch (e) {
      try {
        await encoder.close();
      } catch (_) {}
      try {
        File(zipPath).deleteSync();
      } catch (_) {}
      throw BackupException('导出失败：$e');
    }
    await encoder.close();

    progress?.value = '正在校验备份文件...';
    try {
      await _verifyZip(zipPath, collector.relToAbs);
    } catch (e) {
      try {
        File(zipPath).deleteSync();
      } catch (_) {}
      if (e is BackupException) rethrow;
      throw BackupException('备份文件校验失败：$e');
    }

    final size = File(zipPath).lengthSync();
    progress?.value = '已准备分享';
    await Share.shareXFiles(
      [XFile(zipPath, mimeType: 'application/zip')],
      text: '星目标数据备份',
    );

    return ExportResult(
      summary: summary,
      missingImages: collector.missing.length,
      warnings: warnings,
      sizeBytes: size,
    );
  }

  /// 重新打开刚生成的 zip，确认数据文件和每一张图片都在、大小一致。
  static Future<void> _verifyZip(
    String zipPath,
    Map<String, String> expectedImages,
  ) async {
    final input = InputFileStream(zipPath);
    try {
      final archive = ZipDecoder().decodeBuffer(input);
      if (archive.findFile(_dataFileName) == null) {
        throw BackupException('备份文件校验失败：缺少数据文件。');
      }
      final sizes = <String, int>{
        for (final f in archive.files)
          if (f.isFile) f.name: f.size,
      };
      for (final entry in expectedImages.entries) {
        final size = sizes[entry.key];
        if (size == null) {
          throw BackupException('备份文件校验失败：缺少图片 ${entry.key}。');
        }
        if (size != File(entry.value).lengthSync()) {
          throw BackupException('备份文件校验失败：图片 ${entry.key} 大小不一致。');
        }
      }
    } finally {
      await input.close();
    }
  }

  static void _cleanupOldExports(Directory dir) {
    try {
      for (final entity in dir.listSync()) {
        if (entity is! File) continue;
        final name = _baseName(entity.path);
        if (name.startsWith('xingmubiao_backup_') && name.endsWith('.zip')) {
          try {
            entity.deleteSync();
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  // ---------------------------------------------------------------------------
  // 导入：先选择并校验，用户确认后再恢复
  // ---------------------------------------------------------------------------

  /// 让用户选择备份文件，返回文件路径；返回 null 表示用户取消。
  /// 选好之后再调用 [readPackage] 校验——拆开是为了校验大文件时界面能显示进度。
  static Future<String?> pickBackupPath() async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['zip', 'json'],
    );
    if (picked == null || picked.files.isEmpty) return null;
    final path = picked.files.single.path;
    if (path == null) {
      throw BackupException('无法读取所选文件，请先把备份文件保存到手机本地存储，再重新选择。');
    }
    return path;
  }

  /// 读取并校验备份文件，不改动本机数据。校验不通过会抛出 [BackupException]。
  static Future<BackupPackage> readPackage(String path) async {
    final file = File(path);
    if (!await file.exists()) {
      throw BackupException('找不到所选文件。');
    }
    final isZip = await _looksLikeZip(file);

    String jsonStr;
    var imageNames = <String>[];
    if (isZip) {
      final input = InputFileStream(path);
      try {
        final archive = ZipDecoder().decodeBuffer(input);
        final dataFile = archive.findFile(_dataFileName);
        if (dataFile == null) {
          throw BackupException('这不是本应用导出的备份文件（缺少数据文件）。');
        }
        jsonStr = utf8.decode(dataFile.content as List<int>);
        imageNames = [
          for (final f in archive.files)
            if (f.isFile && f.name.startsWith('images/')) f.name,
        ];
      } on BackupException {
        rethrow;
      } catch (e) {
        throw BackupException('备份文件已损坏或无法读取：$e');
      } finally {
        await input.close();
      }
    } else {
      try {
        jsonStr = await file.readAsString();
      } catch (e) {
        throw BackupException('无法读取备份文件：$e');
      }
    }

    Object? decoded;
    try {
      decoded = jsonDecode(jsonStr);
    } catch (_) {
      throw BackupException('备份文件内容已损坏，无法解析。');
    }
    if (decoded is! Map) {
      throw BackupException('备份文件格式不正确。');
    }
    final version = decoded['version'];
    if (version is! int) {
      throw BackupException('备份文件缺少版本信息，不是本应用导出的文件。');
    }
    if (version > _backupVersion) {
      throw BackupException(
        '这个备份来自更新版本的应用（备份版本 $version），请先把本机应用升级到最新版本再导入。',
      );
    }
    final rawData = decoded['data'];
    if (rawData is! Map) {
      throw BackupException('备份文件中没有数据内容。');
    }

    final data = <String, dynamic>{};
    for (final entry in rawData.entries) {
      final key = entry.key.toString();
      final value = entry.value;
      if (value is String || value is int || value is double || value is bool) {
        data[key] = value;
      } else if (value is List && value.every((e) => e is String)) {
        data[key] = List<String>.from(value);
      } else {
        throw BackupException('备份中的数据项「$key」类型无法识别。');
      }
    }
    _validateRecords(data);

    // 备份里引用的每一张图片，zip 里都必须真的有。
    final referenced = <String>{};
    _transformImages(Map<String, dynamic>.of(data), (v) {
      if (v.startsWith('images/')) referenced.add(v);
      return v;
    }, <String>[]);
    if (referenced.isNotEmpty) {
      if (!isZip) {
        throw BackupException('这份备份引用了图片，但所选文件里没有图片数据。请选择 .zip 格式的完整备份。');
      }
      final available = imageNames.toSet();
      final missing = referenced.where((r) => !available.contains(r)).length;
      if (missing > 0) {
        throw BackupException(
          '备份文件不完整：缺少 $missing 张图片。请回到旧手机重新导出，并确认传输过程中文件没有被截断。',
        );
      }
    }
    final declared = decoded['imageCount'];
    if (isZip && declared is int && imageNames.length < declared) {
      throw BackupException(
        '备份文件不完整：应包含 $declared 张图片，实际只有 ${imageNames.length} 张。请重新导出。',
      );
    }

    return BackupPackage(
      path: path,
      isZip: isZip,
      version: version,
      exportedAt: DateTime.tryParse(decoded['exportedAt']?.toString() ?? ''),
      data: data,
      summary: _summarize(data, imageNames.length),
      imageNames: imageNames,
    );
  }

  /// 把校验通过的备份完整恢复到本机（覆盖现有数据）。
  ///
  /// 恢复过程：先还原图片 → 一次性写入全部设置和数据 → 从存储重新读出并逐项比对 →
  /// 重置所有内存缓存。任何一步失败，都会自动恢复到导入前的数据。
  /// 成功后请调用 `AppProvider.reload()` 刷新界面。
  static Future<ImportResult> restore(
    BackupPackage package, {
    ValueNotifier<String>? progress,
  }) async {
    await LocalDataStore.init();
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    // 导入前的完整快照，失败时用它原样恢复。
    final snapshot = _readAllPrefs(prefs);

    final appDir = await getApplicationDocumentsDirectory();
    final newImageDir = Directory(
      '${appDir.path}/${_imageDirPrefix}_${DateTime.now().millisecondsSinceEpoch}',
    );
    final warnings = <String>[];
    var wroteData = false;

    try {
      // 1. 还原图片到新的目录（旧目录保持不动，失败时可以回退）。
      final pathMap = <String, String>{};
      if (package.isZip && package.imageNames.isNotEmpty) {
        progress?.value = '正在还原图片...';
        newImageDir.createSync(recursive: true);
        final input = InputFileStream(package.path);
        try {
          final archive = ZipDecoder().decodeBuffer(input);
          var restored = 0;
          for (final f in archive.files) {
            if (!f.isFile || !f.name.startsWith('images/')) continue;
            final base = _baseName(f.name);
            if (base.isEmpty) continue;
            final dest = File('${newImageDir.path}/$base');
            await dest.writeAsBytes(f.content as List<int>, flush: true);
            f.clear();
            if (await dest.length() != f.size) {
              throw BackupException('图片还原校验失败：${f.name}');
            }
            pathMap[f.name] = dest.path;
            restored++;
            progress?.value =
                '正在还原图片 $restored/${package.imageNames.length}...';
            await Future<void>.delayed(Duration.zero);
          }
        } finally {
          await input.close();
        }
        if (pathMap.length < package.imageNames.length) {
          throw BackupException(
            '图片还原不完整：应还原 ${package.imageNames.length} 张，实际 ${pathMap.length} 张。',
          );
        }
      }

      // 2. 把备份里的相对图片路径改写成本机真实路径。
      final data = Map<String, dynamic>.of(package.data);
      _transformImages(data, (v) => pathMap[v] ?? v, warnings);

      // 3. 一次性写入全部设置和数据。
      progress?.value = '正在写入数据...';
      wroteData = true;
      await _writeAll(prefs, data);

      // 4. 从存储重新读出，逐项比对，确认写进去的就是备份里的。
      progress?.value = '正在核对导入结果...';
      await prefs.reload();
      final stored = _readAllPrefs(prefs);
      if (_canonical(stored) != _canonical(data)) {
        throw BackupException('写入后核对失败：本机数据与备份内容不一致。');
      }
      final missingFiles = <String>[];
      _transformImages(Map<String, dynamic>.of(stored), (v) {
        if (v.startsWith(newImageDir.path) && !File(v).existsSync()) {
          missingFiles.add(v);
        }
        return v;
      }, <String>[]);
      if (missingFiles.isNotEmpty) {
        throw BackupException('图片核对失败：有 ${missingFiles.length} 张图片文件不存在。');
      }

      // 5. 重置所有带内存缓存的服务，之后读到的就是刚导入的数据。
      _resetServiceCaches();

      // 6. 清理旧的图片目录（所有数据已被整体替换，不会再被引用）。
      _cleanupOldImageDirs(appDir, keep: newImageDir.path);

      return ImportResult(
        summary: _summarize(stored, pathMap.length),
        restoredImages: pathMap.length,
        warnings: warnings,
      );
    } catch (e) {
      var rolledBack = !wroteData;
      if (wroteData) {
        try {
          await _writeAll(prefs, snapshot);
          rolledBack = true;
        } catch (_) {
          rolledBack = false;
        }
      }
      try {
        if (newImageDir.existsSync()) newImageDir.deleteSync(recursive: true);
      } catch (_) {}
      if (!rolledBack) {
        throw BackupException(
          '导入失败，并且恢复导入前的数据时也出错了。请不要继续操作，先重新导入同一份备份文件。\n原因：${_reason(e)}',
        );
      }
      final tail = wroteData ? '已自动恢复到导入前的数据。' : '当前数据没有被改动。';
      throw BackupException('${_reason(e)}\n$tail');
    }
  }

  // ---------------------------------------------------------------------------
  // 内部工具
  // ---------------------------------------------------------------------------

  static String _reason(Object e) =>
      e is BackupException ? e.message : '导入失败：$e';

  static Map<String, dynamic> _readAllPrefs(SharedPreferences prefs) {
    final map = <String, dynamic>{};
    for (final key in prefs.getKeys()) {
      final value = prefs.get(key);
      if (value is List) {
        map[key] = value.map((e) => e.toString()).toList();
      } else if (value != null) {
        map[key] = value;
      }
    }
    return map;
  }

  static Future<void> _writeAll(
    SharedPreferences prefs,
    Map<String, dynamic> data,
  ) async {
    await prefs.clear();
    for (final entry in data.entries) {
      await _putPref(prefs, entry.key, entry.value);
    }
  }

  static Future<void> _putPref(
    SharedPreferences prefs,
    String key,
    dynamic value,
  ) async {
    bool ok;
    if (value is String) {
      ok = await prefs.setString(key, value);
    } else if (value is bool) {
      ok = await prefs.setBool(key, value);
    } else if (value is int) {
      ok = await prefs.setInt(key, value);
    } else if (value is double) {
      ok = await prefs.setDouble(key, value);
    } else if (value is List) {
      ok = await prefs.setStringList(
        key,
        value.map((e) => e.toString()).toList(),
      );
    } else {
      throw BackupException('数据项「$key」类型无法识别。');
    }
    if (!ok) {
      throw BackupException('写入数据项「$key」失败。');
    }
  }

  /// 按键排序后序列化，用于比较两份数据是否完全一致。
  static String _canonical(Map<String, dynamic> map) {
    final keys = map.keys.toList()..sort();
    return jsonEncode({for (final k in keys) k: map[k]});
  }

  static BackupSummary _summarize(Map<String, dynamic> data, int images) {
    int count(String key) {
      final raw = data[key];
      if (raw is! String || raw.isEmpty) return 0;
      try {
        final decoded = jsonDecode(raw);
        return decoded is List ? decoded.length : 0;
      } catch (_) {
        return 0;
      }
    }

    return BackupSummary(
      users: count('users'),
      goals: count('goals'),
      checkins: count('checkins'),
      points: count('points'),
      rewards: count('rewards'),
      images: images,
      settings: data.keys.where((k) => !_listKeys.contains(k)).length,
    );
  }

  /// 对业务数据里所有图片路径（成员头像、打卡图片、奖励图片、每个孩子的自定义背景）
  /// 统一应用 [mapper]。导出和导入共用这一处，保证两边覆盖范围一致。
  static void _transformImages(
    Map<String, dynamic> data,
    String Function(String) mapper,
    List<String> warnings,
  ) {
    for (final key in _listKeys) {
      final raw = data[key];
      if (raw is! String || raw.isEmpty) continue;
      try {
        final decoded = jsonDecode(raw);
        if (decoded is! List) {
          warnings.add('「${_recordLabels[key]}」数据格式异常，已原样处理。');
          continue;
        }
        for (final item in decoded) {
          if (item is! Map) continue;
          for (final field in _imageFields) {
            final value = item[field];
            if (value is String) {
              item[field] = mapper(value);
            } else if (value is List) {
              item[field] =
                  value.map((e) => e is String ? mapper(e) : e).toList();
            }
          }
        }
        data[key] = jsonEncode(decoded);
      } catch (e) {
        warnings.add('「${_recordLabels[key]}」数据解析失败，已原样处理：$e');
      }
    }
    for (final key in data.keys.toList()) {
      if (!key.contains(_bgImageKeyPart)) continue;
      final value = data[key];
      if (value is String) data[key] = mapper(value);
    }
  }

  /// 逐条用数据模型解析一遍：能解析，导入后应用才不会在启动时因为坏记录而崩溃。
  static void _validateRecords(Map<String, dynamic> data) {
    final builders = <String, Object Function(Map<String, dynamic>)>{
      'users': User.fromJson,
      'goals': Goal.fromJson,
      'checkins': Checkin.fromJson,
      'points': Point.fromJson,
      'rewards': Reward.fromJson,
    };
    for (final entry in builders.entries) {
      final raw = data[entry.key];
      if (raw == null) continue;
      final label = _recordLabels[entry.key]!;
      if (raw is! String) {
        throw BackupException('备份中的「$label」数据格式不正确。');
      }
      if (raw.isEmpty) continue;
      Object? decoded;
      try {
        decoded = jsonDecode(raw);
      } catch (_) {
        throw BackupException('备份中的「$label」数据已损坏。');
      }
      if (decoded is! List) {
        throw BackupException('备份中的「$label」数据格式不正确。');
      }
      for (final item in decoded) {
        try {
          if (item is! Map) throw const FormatException('not a map');
          entry.value(Map<String, dynamic>.from(item));
        } catch (_) {
          throw BackupException('备份中的「$label」含有无法识别的记录，可能来自不兼容的版本。');
        }
      }
    }
  }

  static void _resetServiceCaches() {
    UserService.resetCache();
    GoalService.resetCache();
    CheckinService.resetCache();
    PointService.resetCache();
    RewardService.resetCache();
  }

  static void _cleanupOldImageDirs(Directory appDir, {required String keep}) {
    try {
      for (final entity in appDir.listSync()) {
        if (entity is! Directory || entity.path == keep) continue;
        if (_baseName(entity.path).startsWith(_imageDirPrefix)) {
          try {
            entity.deleteSync(recursive: true);
          } catch (_) {}
        }
      }
    } catch (_) {}
  }

  /// 通过文件头（PK）判断是不是 zip，不依赖扩展名（微信等转发后文件名可能被改）。
  static Future<bool> _looksLikeZip(File file) async {
    RandomAccessFile? raf;
    try {
      raf = await file.open();
      final head = await raf.read(2);
      return head.length == 2 && head[0] == 0x50 && head[1] == 0x4B;
    } catch (_) {
      return false;
    } finally {
      await raf?.close();
    }
  }

  static String _stamp(DateTime t) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${t.year}${two(t.month)}${two(t.day)}_'
        '${two(t.hour)}${two(t.minute)}${two(t.second)}';
  }
}

String _baseName(String path) => path.split(RegExp(r'[\\/]')).last;

bool _isRemote(String value) =>
    value.startsWith('http://') ||
    value.startsWith('https://') ||
    value.startsWith('data:');

String _extensionOf(String path) {
  final name = _baseName(path);
  final dot = name.lastIndexOf('.');
  if (dot <= 0 || dot == name.length - 1) return '.jpg';
  final ext = name.substring(dot).toLowerCase();
  return RegExp(r'^\.[a-z0-9]{1,5}$').hasMatch(ext) ? ext : '.jpg';
}

/// 导出时收集所有本地图片：同一个文件只打包一次，网络图片原样保留。
class _ImageCollector {
  /// 备份内相对路径 -> 手机上的真实路径。
  final Map<String, String> relToAbs = <String, String>{};
  final Map<String, String> _absToRel = <String, String>{};

  /// 数据里引用了、但文件已经不存在的路径。
  final Set<String> missing = <String>{};
  int _next = 0;

  String map(String value) {
    if (value.isEmpty || _isRemote(value)) return value;
    final known = _absToRel[value];
    if (known != null) return known;
    if (missing.contains(value)) return value;
    if (!File(value).existsSync()) {
      missing.add(value);
      return value;
    }
    final rel = 'images/img_${_next++}${_extensionOf(value)}';
    relToAbs[rel] = value;
    _absToRel[value] = rel;
    return rel;
  }
}
