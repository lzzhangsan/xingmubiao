import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xingmubiao/src/storage/local_data_store.dart';

/// 图片的永久存放处。
///
/// 拍照 / 相册选图后，ImagePicker 返回的是应用「缓存目录」里的临时文件，
/// 系统或清理功能随时可能把它删掉，数据里记录的路径就会失效，备份时也找不到图片。
/// 所以所有需要长期保存的图片，都要先复制到这里再记录路径。
class ImageStore {
  ImageStore._();

  static const String dirName = 'user_images';

  /// 以 JSON 数组形式保存的业务数据。
  static const List<String> listKeys = [
    'users',
    'goals',
    'checkins',
    'points',
    'rewards',
  ];

  /// 业务数据里可能保存图片路径的字段。
  static const List<String> imageFields = [
    'avatarUrl',
    'imageUrl',
    'imageUrls',
  ];

  /// 每个孩子各自的自定义背景图，键名里包含这段。
  static const String bgImageKeyPart = 'custom_bg_image';

  static const Map<String, String> _labels = {
    'users': '成员',
    'goals': '目标',
    'checkins': '打卡记录',
    'points': '积分记录',
    'rewards': '奖励',
  };

  static int _seq = 0;

  static Future<Directory> rootDir() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory('${docs.path}/$dirName');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  /// 把图片复制到永久目录，返回新路径。
  ///
  /// 任何一步失败都原样返回原路径——宁可沿用旧路径，也不能让用户的图片丢失。
  static Future<String> persist(String sourcePath) async {
    try {
      if (sourcePath.isEmpty || isRemote(sourcePath)) return sourcePath;
      final src = File(sourcePath);
      if (!await src.exists()) return sourcePath;
      final root = await rootDir();
      if (isInside(sourcePath, root.path)) return sourcePath;
      final dest = File(
        '${root.path}/img_${DateTime.now().microsecondsSinceEpoch}_${_seq++}'
        '${extensionOf(sourcePath)}',
      );
      await src.copy(dest.path);
      if (await dest.length() != await src.length()) {
        try {
          await dest.delete();
        } catch (_) {}
        return sourcePath;
      }
      return dest.path;
    } catch (_) {
      return sourcePath;
    }
  }

  /// 启动时执行：把数据里仍然指向缓存 / 临时目录的图片，搬到永久目录并改写路径。
  /// 返回搬迁的图片数量。必须在自动清理之前执行。
  static Future<int> migrateCachedImages() async {
    try {
      await LocalDataStore.init();
      final prefs = await SharedPreferences.getInstance();
      final original = <String, String>{};
      for (final key in prefs.getKeys()) {
        if (!listKeys.contains(key) && !key.contains(bgImageKeyPart)) continue;
        final value = prefs.get(key);
        if (value is String) original[key] = value;
      }
      if (original.isEmpty) return 0;

      final root = await rootDir();
      final toMove = <String>{};
      transformPaths(Map<String, dynamic>.of(original), (v) {
        if (v.isNotEmpty &&
            !isRemote(v) &&
            !isInside(v, root.path) &&
            File(v).existsSync()) {
          toMove.add(v);
        }
        return v;
      }, <String>[]);
      if (toMove.isEmpty) return 0;

      final moved = <String, String>{};
      for (final path in toMove) {
        final target = await persist(path);
        if (target != path) moved[path] = target;
      }
      if (moved.isEmpty) return 0;

      final updated = Map<String, dynamic>.of(original);
      transformPaths(updated, (v) => moved[v] ?? v, <String>[]);
      for (final entry in updated.entries) {
        if (entry.value != original[entry.key]) {
          await prefs.setString(entry.key, entry.value as String);
        }
      }
      return moved.length;
    } catch (_) {
      return 0;
    }
  }

  /// 对业务数据里所有图片路径（成员头像、打卡图片、奖励图片、每个孩子的自定义背景）
  /// 统一应用 [mapper]。导出、导入、迁移都用这一处，保证覆盖范围一致。
  static void transformPaths(
    Map<String, dynamic> data,
    String Function(String) mapper,
    List<String> warnings,
  ) {
    for (final key in listKeys) {
      final raw = data[key];
      if (raw is! String || raw.isEmpty) continue;
      try {
        final decoded = jsonDecode(raw);
        if (decoded is! List) {
          warnings.add('「${_labels[key]}」数据格式异常，已原样处理。');
          continue;
        }
        for (final item in decoded) {
          if (item is! Map) continue;
          for (final field in imageFields) {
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
        warnings.add('「${_labels[key]}」数据解析失败，已原样处理：$e');
      }
    }
    for (final key in data.keys.toList()) {
      if (!key.contains(bgImageKeyPart)) continue;
      final value = data[key];
      if (value is String) data[key] = mapper(value);
    }
  }

  static bool isRemote(String value) =>
      value.startsWith('http://') ||
      value.startsWith('https://') ||
      value.startsWith('data:');

  static bool isInside(String path, String dir) =>
      path.startsWith('$dir/') || path.startsWith('$dir\\');

  static String baseName(String path) => path.split(RegExp(r'[\\/]')).last;

  static String extensionOf(String path) {
    final name = baseName(path);
    final dot = name.lastIndexOf('.');
    if (dot <= 0 || dot == name.length - 1) return '.jpg';
    final ext = name.substring(dot).toLowerCase();
    return RegExp(r'^\.[a-z0-9]{1,5}$').hasMatch(ext) ? ext : '.jpg';
  }
}
