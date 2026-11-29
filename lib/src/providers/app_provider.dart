import 'package:flutter/material.dart';
import 'package:xingmubiao/src/models/user.dart';
import 'package:xingmubiao/src/services/checkin_service.dart';
import 'package:xingmubiao/src/services/goal_service.dart';
import 'package:xingmubiao/src/services/point_service.dart';
import 'package:xingmubiao/src/services/reward_service.dart';
import 'package:xingmubiao/src/services/user_service.dart';
import 'package:xingmubiao/src/storage/local_data_store.dart';
import 'package:flutter/material.dart' show Color;

enum ThemeStyle { day, night, simple, cool, custom }

enum AnimationIntensity { off, low, medium, high }

class AppProvider with ChangeNotifier {
  AppProvider() {
    _init();
  }

  static const _selectedChildKey = 'selected_child_id';

  List<User> _users = [];
  String? _selectedChildId;
  bool _initialized = false;
  int _dataEpoch = 0;

  // Theme related
  ThemeStyle _themeStyle = ThemeStyle.day;
  String? _customBgColorHex;
  String? _customBgImage; // could be a URL or local path
  double _customBgColorOpacity = 0.4;
  AnimationIntensity _animationIntensity = AnimationIntensity.medium;

  ThemeStyle get themeStyle => _themeStyle;
  String? get customBgColorHex => _customBgColorHex;
  String? get customBgImage => _customBgImage;
  double get customBgColorOpacity => _customBgColorOpacity;
  AnimationIntensity get animationIntensity => _animationIntensity;

  List<User> get users => _users;

  List<User> get children => _users; // 所有成员（含管理员）均可作为任务执行者
  List<User> get members => _users;
  User? get admin { final admins = _users.where((u) => u.isAdmin).toList(); return admins.isNotEmpty ? admins.first : null; }

  User? get selectedChild {
    if (_selectedChildId == null) return null;
    try {
      return children.firstWhere((child) => child.id == _selectedChildId);
    } catch (_) {
      return children.isNotEmpty ? children.first : null;
    }
  }

  bool get isInitialized => _initialized;

  /// 每次整体重新加载数据（例如导入备份）后递增，界面据此整体重建。
  int get dataEpoch => _dataEpoch;

  Future<void> _init() async {
    await UserService.ensureDefaultUsers();
    await _loadUsers();
    await _loadSelectedChild();
    await _loadThemeSettings();
    _initialized = true;
    notifyListeners();
  }

  Future<void> reload() async {
    // 所有带内存缓存的服务都必须重置，否则导入后界面仍显示旧数据，
    // 且下一次保存会把旧缓存写回、覆盖刚导入的数据。
    UserService.resetCache();
    GoalService.resetCache();
    CheckinService.resetCache();
    PointService.resetCache();
    RewardService.resetCache();

    // 把内存中的状态恢复为初始值，再从存储重新读取，
    // 避免备份里没有的设置项沿用旧值。
    _users = [];
    _selectedChildId = null;
    _themeStyle = ThemeStyle.day;
    _customBgColorHex = null;
    _customBgImage = null;
    _customBgColorOpacity = 0.4;
    _animationIntensity = AnimationIntensity.medium;

    // 先递增，_init() 结束时的那次通知就会带着新的版本号，触发整体重建。
    _dataEpoch++;
    await _init();
  }

  Future<void> _loadThemeSettings() async {
    String themeKey = _prefixedKey('theme_style');
    String colorKey = _prefixedKey('custom_bg_color');
    String imageKey = _prefixedKey('custom_bg_image');
  String opacityKey = _prefixedKey('custom_bg_color_opacity');
    String animKey = _prefixedKey('anim_intensity');

    final style = await LocalDataStore.getString(themeKey);
    if (style != null) {
      try {
        _themeStyle = ThemeStyle.values.firstWhere((e) => e.toString().split('.').last == style);
      } catch (_) {
        _themeStyle = ThemeStyle.day;
      }
    }
    _customBgColorHex = await LocalDataStore.getString(colorKey);
    _customBgImage = await LocalDataStore.getString(imageKey);
    final opacityStr = await LocalDataStore.getString(opacityKey);
    if (opacityStr != null) {
      try {
        _customBgColorOpacity = double.parse(opacityStr);
      } catch (_) {
        _customBgColorOpacity = 0.4;
      }
    }
    final anim = await LocalDataStore.getString(animKey);
    if (anim != null) {
      try {
        _animationIntensity = AnimationIntensity.values.firstWhere((e) => e.toString().split('.').last == anim);
      } catch (_) {
        _animationIntensity = AnimationIntensity.high;
      }
    }
  }

  String _prefixedKey(String key) {
    if (_selectedChildId == null) return key;
    return '${_selectedChildId}_$key';
  }

  Future<void> setThemeStyle(ThemeStyle style) async {
    if (_themeStyle == style) return;
    _themeStyle = style;
    await LocalDataStore.setString(_prefixedKey('theme_style'), style.toString().split('.').last);
    notifyListeners();
  }

  Future<void> setCustomBgColorHex(String? hex) async {
    _customBgColorHex = hex;
    if (hex == null) {
      await LocalDataStore.clearKey(_prefixedKey('custom_bg_color'));
    } else {
      await LocalDataStore.setString(_prefixedKey('custom_bg_color'), hex);
    }
    notifyListeners();
  }

  Future<void> setCustomBgColorOpacity(double opacity) async {
    _customBgColorOpacity = opacity.clamp(0.0, 1.0);
    await LocalDataStore.setString(_prefixedKey('custom_bg_color_opacity'), _customBgColorOpacity.toString());
    notifyListeners();
  }

  Future<void> setCustomBgImage(String? image) async {
    _customBgImage = image;
    if (image == null) {
      await LocalDataStore.clearKey(_prefixedKey('custom_bg_image'));
    } else {
      await LocalDataStore.setString(_prefixedKey('custom_bg_image'), image);
    }
    notifyListeners();
  }

  Future<void> setAnimationIntensity(AnimationIntensity intensity) async {
    _animationIntensity = intensity;
    await LocalDataStore.setString(_prefixedKey('anim_intensity'), intensity.toString().split('.').last);
    notifyListeners();
  }

  Future<void> _loadUsers() async {
    _users = await UserService.getUsers();
  }

  Future<void> _loadSelectedChild() async {
    final savedId = await LocalDataStore.getString(_selectedChildKey);
    final childExists = savedId != null &&
        children.any((child) => child.id == savedId);
    if (childExists) {
      _selectedChildId = savedId;
    } else if (children.isNotEmpty) {
      _selectedChildId = children.first.id;
      await LocalDataStore.setString(_selectedChildKey, _selectedChildId!);
    } else {
      _selectedChildId = null;
    }
  }

  void notifyDataChanged() => notifyListeners();

  Future<void> refreshUsers() async {
    await _loadUsers();
    await _loadSelectedChild();
    notifyListeners();
  }

  Future<void> setSelectedChildId(String childId) async {
    if (_selectedChildId == childId) return;
    _selectedChildId = childId;
    await LocalDataStore.setString(_selectedChildKey, childId);
    // load settings for the newly selected child
    await _loadThemeSettings();
    notifyListeners();
  }

  Future<void> addUser(User user) async {
    await UserService.addUser(user);
    await refreshUsers();
    if (user.role == 'child') {
      await setSelectedChildId(user.id);
    }
  }

  Future<void> removeUser(String userId) async {
    await UserService.deleteUser(userId);
    await refreshUsers();
  }
}
