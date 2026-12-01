import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import 'package:xingmubiao/src/models/user.dart';
import 'package:xingmubiao/src/providers/app_provider.dart';
import 'package:xingmubiao/src/services/image_store.dart';
import 'package:xingmubiao/src/services/user_service.dart';
// 添加头像编辑器的导入
import 'package:xingmubiao/src/widgets/avatar_editor.dart';

class UserManagementScreen extends StatefulWidget {
  const UserManagementScreen({super.key});

  @override
  State<UserManagementScreen> createState() => _UserManagementScreenState();
}

class _UserManagementScreenState extends State<UserManagementScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  XFile? _pickedAvatar;
  String _selectedRole = 'child';
  // 添加头像编辑相关的变量
  double? _avatarScale;
  Offset? _avatarOffset;

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  Future<void> _addUser(BuildContext context) async {
    if (!_formKey.currentState!.validate()) return;

    final user = User(
      id: DateTime.now().millisecondsSinceEpoch.toString(),
      name: _nameController.text.trim(),
      email: '',
      role: _selectedRole,
      avatarUrl: _pickedAvatar?.path ?? '',
      createdAt: DateTime.now(),
    );

    final provider = context.read<AppProvider>();
    final navigator = Navigator.of(context);
    await provider.addUser(user);

    if (!mounted) return;
    _nameController.clear();
    _pickedAvatar = null;
    _selectedRole = 'child';
    navigator.pop();
  }

  // 修改_pickAvatar方法以支持头像编辑
  void _showPickAvatarSheet({required void Function(XFile) onPicked}) {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Wrap(
          children: [
            ListTile(
              leading: const Icon(Icons.photo_camera),
              title: const Text('拍照'),
              onTap: () async {
                final image = await ImagePicker().pickImage(source: ImageSource.camera);
                if (image != null) {
                  final saved = await ImageStore.persist(image.path);
                  onPicked(XFile(saved));
                }
                if (mounted) Navigator.pop(ctx);
              },
            ),
            ListTile(
              leading: const Icon(Icons.photo_library),
              title: const Text('从相册选择'),
              onTap: () async {
                final image = await ImagePicker().pickImage(source: ImageSource.gallery);
                if (image != null) {
                  // 从相册选择后可以进行编辑
                  final result = await _editAvatar(context, image);
                  if (result != null && mounted) {
                    final saved = await ImageStore.persist(result.path);
                    onPicked(XFile(saved));
                  }
                }
                if (mounted) Navigator.pop(ctx);
              },
            ),
          ],
        ),
      ),
    );
  }

  // 添加头像编辑方法
  Future<XFile?> _editAvatar(BuildContext context, XFile imageFile) async {
    final result = await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (context) => AvatarEditor(
          imageFile: File(imageFile.path),
          initialScale: _avatarScale,
          initialOffset: _avatarOffset,
        ),
      ),
    );

    if (result != null) {
      // 保存编辑参数，以便下次使用
      _avatarScale = result['scale'] as double?;
      _avatarOffset = result['offset'] as Offset?;
      return imageFile;
    }
    return null;
  }

  Future<void> _deleteUser(BuildContext context, User user) async {
    // 第一道确认
    final first = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('确认删除成员'),
        content: Text('确定要删除「${user.name}」吗？\n删除后该成员的所有目标、打卡、积分都会消失。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('继续', style: TextStyle(color: Colors.orange))),
        ],
      ),
    );
    if (first != true) return;

    // 第二道确认
    final second = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('再次确认'),
        content: Text('这是最后确认。\n删除「${user.name}」后数据将无法恢复，确定要删除吗？'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('确定删除', style: TextStyle(color: Colors.red))),
        ],
      ),
    );
    if (second != true) return;

    final provider = context.read<AppProvider>();
    final messenger = ScaffoldMessenger.of(context);

    if (user.role == 'parent') {
      messenger.showSnackBar(const SnackBar(content: Text('不能删除家长账户')));
      return;
    }

    final children = provider.children;
    if (user.role == 'child' && children.length <= 1) {
      messenger.showSnackBar(const SnackBar(content: Text('至少保留一名孩子成员')));
      return;
    }

    await provider.removeUser(user.id);
  }

  void _showAddUserDialog(BuildContext context) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return AlertDialog(
          title: const Text('添加成员'),
          content: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                GestureDetector(
                  onTap: () => _showPickAvatarSheet(onPicked: (img) => setState(() => _pickedAvatar = img)),
                  child: CircleAvatar(
                    // 将半径从36增加到72（双倍大小）
                    radius: 48,
                    backgroundImage: _pickedAvatar != null ? FileImage(File(_pickedAvatar!.path)) : null,
                    child: _pickedAvatar == null
                        // 将图标大小从28增加到56（双倍大小）
                        ? const Icon(Icons.camera_alt, size: 56)
                        : null,
                  ),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _nameController,
                  decoration: const InputDecoration(
                    labelText: '姓名',
                    border: OutlineInputBorder(),
                  ),
                  validator: (value) {
                    if (value == null || value.trim().isEmpty) {
                      return '请输入姓名';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<String>(
                  value: _selectedRole,
                  decoration: const InputDecoration(
                    labelText: '身份',
                    border: OutlineInputBorder(),
                  ),
                  items: const [
                    DropdownMenuItem(value: 'child', child: Text('孩子')),
                    DropdownMenuItem(value: 'parent', child: Text('家长')),
                  ],
                  onChanged: (value) {
                    if (value != null) {
                      setState(() => _selectedRole = value);
                    }
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => _addUser(context),
              child: const Text('确定'),
            ),
          ],
        );
      },
    );
  }

  void _showEditUserDialog(BuildContext context, User user) {
    final editFormKey = GlobalKey<FormState>();
    final editNameController = TextEditingController(text: user.name);
    String editRole = user.role;
    bool editIsAdmin = user.isAdmin;
    bool editIsDeputy = user.isDeputyAdmin;
    XFile? editPicked;

    showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setStateDialog) {
            return AlertDialog(
              title: const Text('编辑成员'),
              content: SingleChildScrollView(
                child: Form(
                key: editFormKey,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    GestureDetector(
                      onTap: () => _showPickAvatarSheet(onPicked: (img) {
                        editPicked = img;
                        setStateDialog(() {});
                      }),
                      child: CircleAvatar(
                        // 将半径从36增加到72（双倍大小）
                        radius: 48,
                        backgroundImage: editPicked != null
                            ? FileImage(File(editPicked!.path))
                            : (user.avatarUrl.isNotEmpty ? FileImage(File(user.avatarUrl)) : null),
                        child: (editPicked == null && user.avatarUrl.isEmpty)
                            // 将图标大小从28增加到56（双倍大小）
                            ? const Icon(Icons.camera_alt, size: 56)
                            : null,
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: editNameController,
                      decoration: const InputDecoration(
                        labelText: '姓名',
                        border: OutlineInputBorder(),
                      ),
                      validator: (value) => (value == null || value.trim().isEmpty) ? '请输入姓名' : null,
                    ),
                    const SizedBox(height: 16),
                    DropdownButtonFormField<String>(
                      value: editRole,
                      decoration: const InputDecoration(
                        labelText: '身份',
                        border: OutlineInputBorder(),
                      ),
                      items: const [
                        DropdownMenuItem(value: 'child', child: Text('孩子')),
                        DropdownMenuItem(value: 'parent', child: Text('家长')),
                      ],
                      onChanged: (value) {
                        if (value != null) setStateDialog(() => editRole = value);
                      },
                    ),
                    const SizedBox(height: 12),
                    SwitchListTile(
                      title: const Text('设为管理员'),
                      subtitle: const Text('只能有 1 个'),
                      value: editIsAdmin,
                      onChanged: (v) => setStateDialog(() => editIsAdmin = v),
                    ),
                    SwitchListTile(
                      title: const Text('设为副管理员'),
                      subtitle: const Text('最多 3 个'),
                      value: editIsDeputy,
                      onChanged: (v) => setStateDialog(() => editIsDeputy = v),
                    ),
                  ],
                ),
              ),
            ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () async {
                    if (!(editFormKey.currentState?.validate() ?? false)) return;
                    // 执行管理员/副管理员数量限制
                    final provider = context.read<AppProvider>();
                    final all = provider.users;
                    final otherAdmins = all.where((u) => u.id != user.id && u.isAdmin).length;
                    final otherDeputies = all.where((u) => u.id != user.id && u.isDeputyAdmin).length;
                    bool finalAdmin = editIsAdmin;
                    bool finalDeputy = editIsDeputy;
                    if (finalAdmin && otherAdmins >= 1) finalAdmin = false;
                    if (finalDeputy && otherDeputies >= 3) finalDeputy = false;
                    if (finalAdmin) finalDeputy = false; // 管理员不能同时是副管理员

                    final updated = User(
                      id: user.id,
                      name: editNameController.text.trim(),
                      email: user.email,
                      role: editRole,
                      isAdmin: finalAdmin,
                      isDeputyAdmin: finalDeputy,
                      avatarUrl: editPicked?.path ?? user.avatarUrl,
                      createdAt: user.createdAt,
                    );
                    await UserService.updateUser(updated);
                    await context.read<AppProvider>().refreshUsers();
                    if (mounted) Navigator.of(dialogContext).pop();
                  },
                  child: const Text('保存'),
                ),
              ],
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<AppProvider>();
    final users = provider.users;

    return Scaffold(
      appBar: AppBar(
        title: const Text('成员管理'),
        actions: [
          IconButton(
            icon: const Icon(Icons.add),
            tooltip: '添加成员',
            onPressed: () => _showAddUserDialog(context),
          ),
        ],
      ),
      body: !provider.isInitialized
          ? const Center(child: CircularProgressIndicator())
          : users.isEmpty
              ? const Center(child: Text('暂无成员，点击右上角添加。'))
              : ListView.builder(
                  padding: const EdgeInsets.all(16),
                  itemCount: users.length,
                  itemBuilder: (context, index) {
                    final user = users[index];
                    final isAdmin = user.isAdmin;
                    return Card(
                      margin: const EdgeInsets.only(bottom: 12),
                      child: ListTile(
                        leading: CircleAvatar(
                          // 将半径从默认值增加到双倍大小
                          radius: 24,
                          backgroundImage: user.avatarUrl.isNotEmpty
                              ? FileImage(File(user.avatarUrl))
                              : null,
                          child: user.avatarUrl.isEmpty
                              ? Text(user.name.isNotEmpty ? user.name[0] : '?')
                              : null,
                        ),
                        title: Row(
                          children: [
                            Expanded(child: Text(user.name)),
                            if (isAdmin)
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: Colors.orange.shade100,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: const Text('管理员', style: TextStyle(fontSize: 11, color: Colors.orange)),
                              ),
                            if (user.isDeputyAdmin)
                              Container(
                                margin: const EdgeInsets.only(left: 4),
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: Colors.blue.shade100,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: const Text('副管理员', style: TextStyle(fontSize: 11, color: Colors.blue)),
                              ),
                          ],
                        ),
                        subtitle: Text(user.role == 'parent' ? '家长' : '孩子'),
                        onTap: () => _showEditUserDialog(context, user),
                        trailing: !isAdmin
                            ? IconButton(
                                icon: const Icon(Icons.delete_outline),
                                onPressed: () => _deleteUser(context, user),
                              )
                            : null,
                      ),
                    );
                  },
                ),
    );
  }
}