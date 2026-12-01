import 'package:flutter/material.dart';
import 'dart:io';

import 'package:provider/provider.dart';
import 'package:xingmubiao/src/services/backup_service.dart';
import 'package:xingmubiao/src/services/cleanup_service.dart';
import 'package:xingmubiao/src/services/image_store.dart';
import 'package:xingmubiao/src/services/point_service.dart';
import 'package:xingmubiao/src/services/checkin_service.dart';
import 'package:image_picker/image_picker.dart';
import 'package:flutter_colorpicker/flutter_colorpicker.dart';
import 'package:xingmubiao/src/providers/app_provider.dart';
import 'package:xingmubiao/src/screens/user_management_screen.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  // local temp fields for UI
  ThemeStyle? _selectedStyle;
  String? _customColorHex;
  TextEditingController _imageController = TextEditingController();

  // 导出/导入进行中时禁用两个按钮，避免重复点击。
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    // load handled in didChangeDependencies via provider
  }

  @override
  void dispose() {
    _imageController.dispose();
    super.dispose();
  }
  void _navigateToUserManagement() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (context) => const UserManagementScreen()),
    );
  }


  Future<void> _resetAllPoints(BuildContext context) async {
    final first = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('确认清零所有分数'),
        content: const Text('确定要将所有成员的分数清零吗？\n成员、目标、设置都会保留，仅分数记录被清除。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('继续', style: TextStyle(color: Colors.orange))),
        ],
      ),
    );
    if (first != true) return;

    final second = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('最后确认'),
        content: const Text('这是最后确认。\n清零后所有成员的历史分数和剩余积分都会变为 0，且无法恢复。\n确定要继续吗？'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('确定清零', style: TextStyle(color: Colors.red))),
        ],
      ),
    );
    if (second != true) return;

    await PointService.clear();
    await CheckinService.clear();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('所有成员分数已清零')));
    }
  }

  // ---------------------------------------------------------------------------
  // 数据迁移（导出 / 导入全部数据）
  // ---------------------------------------------------------------------------

  String _errorText(Object? e) => e is BackupException ? e.message : '$e';

  /// 不可手动关闭的进度对话框；配合 [_closeProgressDialog] 成对使用。
  void _showProgressDialog(ValueNotifier<String> progress) {
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: ValueListenableBuilder<String>(
            valueListenable: progress,
            builder: (_, msg, __) => Row(
              children: [
                const CircularProgressIndicator(),
                const SizedBox(width: 16),
                Expanded(child: Text(msg)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _closeProgressDialog() {
    if (mounted) Navigator.of(context, rootNavigator: true).pop();
  }

  Future<void> _showMessage(String title, String message, {String button = '知道了'}) {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(child: Text(message)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: Text(button)),
        ],
      ),
    );
  }

  
  Future<void> _cleanOrphans() async {
    if (_busy) return;
    setState(() => _busy = true);
    final progress = ValueNotifier<String>('正在扫描...');
    _showProgressDialog(progress);
    CleanupResult? result;
    Object? error;
    try {
      result = await CleanupService.cleanOrphans();
    } catch (e) {
      error = e;
    }
    _closeProgressDialog();
    progress.dispose();
    if (mounted) setState(() => _busy = false);
    if (!mounted) return;
    if (result == null) {
      await _showMessage('清理失败', '$error');
      return;
    }
    final after = await CleanupService.sizeReport();
    await _showMessage(
      '清理完成',
      '扫描了 ${result.scannedFiles} 个文件\n'
      '删除了 ${result.removedFiles} 个无用文件\n'
      '释放空间：${result.freedText}\n\n'
      '当前占用：\n$after\n\n'
      '说明：系统设罾里的「缓存」包含部分系统管理的引擎缓存，'
      '应用内部无法完全清除，需要在系统设置里点「清除缓存」才能彻底清掉。',
    );
  }

Future<void> _exportData() async {
    if (_busy) return;
    setState(() => _busy = true);
    final progress = ValueNotifier<String>('准备中...');
    _showProgressDialog(progress);
    ExportResult? result;
    Object? error;
    try {
      result = await BackupService.exportAll(progress: progress);
    } catch (e) {
      error = e;
    }
    _closeProgressDialog();
    progress.dispose();
    if (mounted) setState(() => _busy = false);
    if (!mounted) return;

    if (result == null) {
      await _showMessage('导出失败', _errorText(error));
      return;
    }

    final buffer = StringBuffer()
      ..writeln('备份文件已生成（${result.sizeText}），并已通过校验。')
      ..writeln('请在弹出的分享面板里选择“发送到微信/QQ”或“保存到文件”，把它传到新手机。')
      ..writeln()
      ..writeln('本次备份包含：')
      ..writeln(result.summary.toMultiline())
      ..writeln()
      ..write('在新手机上安装同一应用后，进入 设置 → 数据迁移 → 导入全部数据，选择这个文件即可。');
    if (result.missingImages > 0) {
      buffer
        ..writeln()
        ..writeln()
        ..write('注意：有 ${result.missingImages} 张图片在本机上已找不到原文件'
            '（可能被系统清理或手动删除），无法放进备份。');
    }
    for (final w in result.warnings) {
      buffer
        ..writeln()
        ..write('注意：$w');
    }
    await _showMessage('导出完成', buffer.toString());
  }

  Future<void> _importData() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await _runImport();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runImport() async {
    // 1. 选择文件
    String? path;
    try {
      path = await BackupService.pickBackupPath();
    } catch (e) {
      if (mounted) await _showMessage('无法选择文件', _errorText(e));
      return;
    }
    if (path == null || !mounted) return;

    // 2. 读取并校验（不改动本机任何数据）
    final checking = ValueNotifier<String>('正在检查备份文件...');
    _showProgressDialog(checking);
    BackupPackage? package;
    Object? checkError;
    try {
      package = await BackupService.readPackage(path);
    } catch (e) {
      checkError = e;
    }
    _closeProgressDialog();
    checking.dispose();
    if (!mounted) return;
    if (package == null) {
      await _showMessage('这份备份无法导入', '${_errorText(checkError)}\n\n本机现有数据没有被改动。');
      return;
    }

    // 3. 让用户确认，并说明将发生什么
    final BackupPackage pkg = package;
    final confirmed = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('确认导入'),
        content: SingleChildScrollView(
          child: Text(
            '备份时间：${pkg.exportedAtText}\n\n'
            '备份内容：\n${pkg.summary.toMultiline()}\n\n'
            '导入会用备份内容完整替换本机现有的全部数据和设置，且无法撤销。\n'
            '如果导入中途出错，会自动恢复到导入前的状态。',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('覆盖并导入', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    // 4. 恢复数据，并立刻刷新整个应用的界面
    final progress = ValueNotifier<String>('准备中...');
    _showProgressDialog(progress);
    ImportResult? result;
    Object? restoreError;
    Object? refreshError;
    try {
      result = await BackupService.restore(package, progress: progress);
      progress.value = '正在刷新界面...';
      if (mounted) {
        // 设置页自己缓存的临时状态也要丢弃，重新按导入后的设置显示。
        _selectedStyle = null;
        _customColorHex = null;
        try {
          await context.read<AppProvider>().reload();
        } catch (e) {
          refreshError = e;
        }
      }
    } catch (e) {
      restoreError = e;
    }
    _closeProgressDialog();
    progress.dispose();
    if (!mounted) return;

    if (result == null) {
      await _showMessage('导入失败', _errorText(restoreError));
      return;
    }

    if (refreshError != null) {
      await _showMessage(
        '数据已导入',
        '备份数据已经完整写入，但界面刷新时出错了。\n'
        '请完全关闭应用后重新打开，就能看到导入的数据。\n\n($refreshError)',
      );
      return;
    }

    final buffer = StringBuffer()
      ..writeln('已导入并刷新，当前应用里的内容为：')
      ..write(result.summary.toMultiline());
    for (final w in result.warnings) {
      buffer
        ..writeln()
        ..write('注意：$w');
    }
    await _showMessage('导入成功', buffer.toString(), button: '查看数据');
    if (mounted) {
      // 回到主界面，直接看到刚导入的数据。
      Navigator.of(context).popUntil((route) => route.isFirst);
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = Provider.of<AppProvider>(context);
    _selectedStyle ??= provider.themeStyle;
    _customColorHex ??= provider.customBgColorHex;
    _imageController.text = provider.customBgImage ?? '';
    final child = provider.selectedChild;
    final childName = child?.name ?? '未选择孩子';

    return Scaffold(
      appBar: AppBar(
        title: const Text('设置'),
      ),
      // show which child these settings apply to
      body: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('正在为：$childName 配置', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              const SizedBox(height: 12),
              const SizedBox.shrink(),
              const SizedBox(height: 12),
              const Text('主题设置', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              const SizedBox(height: 12),
              Card(
                child: Column(
                  children: [
                    RadioListTile<ThemeStyle>(
                      title: const Text('白天'),
                      value: ThemeStyle.day,
                      groupValue: _selectedStyle,
                      onChanged: (v) async {
                        if (v == null) return;
                        setState(() => _selectedStyle = v);
                        await provider.setThemeStyle(v);
                      },
                    ),
                    RadioListTile<ThemeStyle>(
                      title: const Text('晚上'),
                      value: ThemeStyle.night,
                      groupValue: _selectedStyle,
                      onChanged: (v) async {
                        if (v == null) return;
                        setState(() => _selectedStyle = v);
                        await provider.setThemeStyle(v);
                      },
                    ),
                    RadioListTile<ThemeStyle>(
                      title: const Text('简洁'),
                      value: ThemeStyle.simple,
                      groupValue: _selectedStyle,
                      onChanged: (v) async {
                        if (v == null) return;
                        setState(() => _selectedStyle = v);
                        await provider.setThemeStyle(v);
                      },
                    ),
                    RadioListTile<ThemeStyle>(
                      title: const Text('炫酷'),
                      value: ThemeStyle.cool,
                      groupValue: _selectedStyle,
                      onChanged: (v) async {
                        if (v == null) return;
                        setState(() => _selectedStyle = v);
                        await provider.setThemeStyle(v);
                      },
                    ),
                    RadioListTile<ThemeStyle>(
                      title: const Text('自定义（背景颜色/图片）'),
                      value: ThemeStyle.custom,
                      groupValue: _selectedStyle,
                      onChanged: (v) async {
                        if (v == null) return;
                        setState(() => _selectedStyle = v);
                        await provider.setThemeStyle(v);
                      },
                    ),
                  ],
                ),
              ),

              const SizedBox(height: 20),
              const Text('自定义背景', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              const SizedBox(height: 12),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SizedBox(height: 6),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          ElevatedButton(
                            onPressed: () async {
                              // pick from gallery
                              final picker = ImagePicker();
                              final XFile? file = await picker.pickImage(source: ImageSource.gallery);
                              if (file != null) {
                                final saved = await ImageStore.persist(file.path);
                                await provider.setCustomBgImage(saved);
                                _imageController.text = saved;
                                setState(() {});
                              }
                            },
                            child: const Text('从相册选择'),
                          ),
                          const SizedBox(width: 12),
                          ElevatedButton(
                            onPressed: () async {
                              // take photo
                              final picker = ImagePicker();
                              final XFile? file = await picker.pickImage(source: ImageSource.camera);
                              if (file != null) {
                                final saved = await ImageStore.persist(file.path);
                                await provider.setCustomBgImage(saved);
                                _imageController.text = saved;
                                setState(() {});
                              }
                            },
                            child: const Text('拍照'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          ElevatedButton(
                            onPressed: () async {
                              // open color picker dialog
                              Color current = _customColorHex != null
                                  ? _hexToColor(_customColorHex!)
                                  : (provider.customBgColorHex != null ? _hexToColor(provider.customBgColorHex!) : const Color(0xFFFFFFFF));
                              Color picked = current;
                              await showDialog(
                                context: context,
                                builder: (context) => AlertDialog(
                                  title: const Text('选择颜色（作为上层覆盖）'),
                                  content: SingleChildScrollView(
                                    child: ColorPicker(
                                      pickerColor: current,
                                      onColorChanged: (c) => picked = c,
                                      showLabel: true,
                                      pickerAreaHeightPercent: 0.7,
                                    ),
                                  ),
                                  actions: [
                                    TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('取消')),
                                    TextButton(
                                      onPressed: () async {
                                        final hex = '#${picked.value.toRadixString(16).padLeft(8, '0').substring(2)}';
                                        await provider.setCustomBgColorHex(hex);
                                        _customColorHex = hex;
                                        // switch to custom theme
                                        await provider.setThemeStyle(ThemeStyle.custom);
                                        Navigator.of(context).pop();
                                        setState(() {});
                                      },
                                      child: const Text('确定'),
                                    ),
                                  ],
                                ),
                              );
                            },
                            child: const Text('选择颜色'),
                          ),
                          const SizedBox(width: 12),
                          ElevatedButton(
                            onPressed: () async {
                              // clear custom image
                              _imageController.clear();
                              await provider.setCustomBgImage(null);
                              setState(() {});
                            },
                            child: const Text('清除图片'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          const Text('颜色不透明度：'),
                          Expanded(
                            child: Slider(
                              value: provider.customBgColorOpacity,
                              min: 0.0,
                              max: 1.0,
                              divisions: 10,
                              label: (provider.customBgColorOpacity * 100).round().toString() + '%',
                              onChanged: (v) async {
                                await provider.setCustomBgColorOpacity(v);
                                // ensure custom theme selected
                                if (_selectedStyle != ThemeStyle.custom) {
                                  _selectedStyle = ThemeStyle.custom;
                                  await provider.setThemeStyle(ThemeStyle.custom);
                                }
                                setState(() {});
                              },
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      const Text('预览'),
                      const SizedBox(height: 8),
                      // Preview: image as bottom layer, color overlay on top with opacity
                      Container(
                        height: 140,
                        width: double.infinity,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(8),
                          color: Colors.grey.shade200,
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: Stack(
                            children: [
                              // image layer (from local file or network)
                              if (provider.customBgImage != null && provider.customBgImage!.isNotEmpty)
                                Positioned.fill(
                                  child: provider.customBgImage!.startsWith('http')
                                      ? Image.network(provider.customBgImage!, fit: BoxFit.cover)
                                      : Image.file(File(provider.customBgImage!), fit: BoxFit.cover),
                                ),
                              // color overlay
                              if (( _customColorHex != null && _customColorHex!.isNotEmpty) || provider.customBgColorHex != null)
                                Positioned.fill(
                                  child: Container(
                                    color: (_customColorHex != null ? _hexToColor(_customColorHex!) : (provider.customBgColorHex != null ? _hexToColor(provider.customBgColorHex!) : const Color(0x00000000))).withOpacity(provider.customBgColorOpacity),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 24),
              const Text('动画强度', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              const SizedBox(height: 12),
              Card(
                child: Column(
                  children: [
                    RadioListTile<AnimationIntensity>(
                      title: const Text('关（关闭动画）'),
                      value: AnimationIntensity.off,
                      groupValue: provider.animationIntensity,
                      onChanged: (v) async {
                        if (v == null) return;
                        await provider.setAnimationIntensity(v);
                        setState(() {});
                      },
                    ),
                    RadioListTile<AnimationIntensity>(
                      title: const Text('低（省电）'),
                      value: AnimationIntensity.low,
                      groupValue: provider.animationIntensity,
                      onChanged: (v) async {
                        if (v == null) return;
                        await provider.setAnimationIntensity(v);
                        setState(() {});
                      },
                    ),
                    RadioListTile<AnimationIntensity>(
                      title: const Text('中（适中）'),
                      value: AnimationIntensity.medium,
                      groupValue: provider.animationIntensity,
                      onChanged: (v) async {
                        if (v == null) return;
                        await provider.setAnimationIntensity(v);
                        setState(() {});
                      },
                    ),
                    RadioListTile<AnimationIntensity>(
                      title: const Text('高（默认）'),
                      value: AnimationIntensity.high,
                      groupValue: provider.animationIntensity,
                      onChanged: (v) async {
                        if (v == null) return;
                        await provider.setAnimationIntensity(v);
                        setState(() {});
                      },
                    ),
                  ],
                ),
              ),
              SizedBox(
                width: double.infinity,
                child: ElevatedButton(
                  onPressed: _navigateToUserManagement,
                  child: const Text('用户管理'),
                ),
              ),
              const SizedBox(height: 12),
              const SizedBox(height: 12),

              const SizedBox(height: 32),
              Center(
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.restart_alt, color: Colors.red),
                  label: const Text('全员分数清零', style: TextStyle(color: Colors.red)),
                  onPressed: () => _resetAllPoints(context),
                ),
              ),
              const SizedBox(height: 24),
              const Text('数据迁移', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              const SizedBox(height: 4),
              const Text(
                '换手机时：先在旧手机点“导出”，把生成的文件传到新手机；'
                '新手机装好同一应用后点“导入”，选择该文件。'
                '会完整迁移所有成员、目标、打卡（含图片）、积分、奖励和各项设置。',
                style: TextStyle(fontSize: 12, color: Colors.black54),
              ),
              const SizedBox(height: 8),
              ElevatedButton(
                onPressed: _busy ? null : _exportData,
                child: const Text('导出全部数据'),
              ),
              const SizedBox(height: 8),
              ElevatedButton(
                onPressed: _busy ? null : _importData,
                child: const Text('导入全部数据'),
              ),
              const SizedBox(height: 16),
              const Text('空间清理', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              ElevatedButton(
                onPressed: _busy ? null : _cleanOrphans,
                child: const Text('清理无用文件'),
              ),
              const SizedBox(height: 16),
            ],
          ),
        ),
      ),
    );
  }

  Widget _colorChip(String hex, AppProvider provider) {
    final color = _hexToColor(hex);
    return GestureDetector(
      onTap: () async {
        _customColorHex = hex;
        await provider.setCustomBgColorHex(hex);
        // ensure custom style selected
        if (_selectedStyle != ThemeStyle.custom) {
          _selectedStyle = ThemeStyle.custom;
          await provider.setThemeStyle(ThemeStyle.custom);
        }
        setState(() {});
      },
      child: Container(
        width: 36,
        height: 36,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: Colors.grey.shade300),
        ),
      ),
    );
  }

  static Color _hexToColor(String hex) {
    try {
      return Color(int.parse(hex.replaceFirst('#', '0xff')));
    } catch (_) {
      return const Color(0xFFFFFFFF);
    }
  }
}
