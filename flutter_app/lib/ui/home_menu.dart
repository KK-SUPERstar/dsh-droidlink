import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/app_state.dart';
import '../core/native_bridge.dart';
import 'home_shared.dart';
import 'share_sheet.dart';
import 'uploads_page.dart';

/// 长按抽屉里的会话：重命名 / 置顶 / 归档 / 分叉（原有能力，测试钉着）。
Future<void> showSessionActions(
  BuildContext context,
  AppState state,
  Map<String, dynamic> s,
) async {
  final title = sessionTitle(s);
  final pinned = s['pinned'] == true;
  final archived = s['archived'] == true;
  final action = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.drive_file_rename_outline, size: 20),
            title: const Text('重命名'),
            onTap: () => Navigator.of(ctx).pop('rename'),
          ),
          ListTile(
            leading: Icon(
              pinned ? Icons.push_pin : Icons.push_pin_outlined,
              size: 20,
            ),
            title: Text(pinned ? '取消置顶' : '置顶'),
            onTap: () => Navigator.of(ctx).pop('pin'),
          ),
          ListTile(
            leading: const Icon(Icons.archive_outlined, size: 20),
            title: Text(archived ? '取消归档' : '归档'),
            onTap: () =>
                Navigator.of(ctx).pop(archived ? 'unarchive' : 'archive'),
          ),
          ListTile(
            leading: const Icon(Icons.call_split, size: 20),
            title: const Text('分叉出一个副本'),
            onTap: () => Navigator.of(ctx).pop('fork'),
          ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
  if (action == null || !context.mounted) return;
  await _runSessionAction(context, state, s, action);
}

Future<void> _runSessionAction(
  BuildContext context,
  AppState state,
  Map<String, dynamic> s,
  String action,
) async {
  final id = (s['id'] ?? '').toString();
  final title = sessionTitle(s);
  final pinned = s['pinned'] == true;
  if (action == 'rename') {
    final name = await showDialog<String>(
      context: context,
      builder: (_) => RenameDialog(initial: title),
    );
    if (name != null && name.trim().isNotEmpty) {
      await state.renameSession(id, name.trim());
    }
    return;
  }
  if (action == 'pin') {
    await state.pinSession(id, pinned: !pinned);
    return;
  }
  if (action == 'unarchive') {
    await state.unarchiveSession(id);
    return;
  }
  if (action == 'archive') {
    try {
      await state.archiveSession(id, archived: true);
    } on DshException catch (e) {
      if (!state.isSessionBusy(e) || !context.mounted) return;
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('这条会话还在跑'),
          content: const Text('停止并归档？'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('停掉并归档'),
            ),
          ],
        ),
      );
      if (ok == true)
        await state.archiveSession(id, archived: true, stop: true);
    }
    return;
  }
  if (action == 'fork') {
    final api = state.api;
    if (api == null) return;
    try {
      await api.forkSession(id);
      await state.refresh(silent: true);
      await state.loadAllSessions();
      if (context.mounted) {
        showToast(context, '已分叉');
      }
    } catch (e) {
      if (context.mounted) {
        showToast(context, '分叉失败');
      }
    }
  }
}

/// 聊天页右上角「⋮」菜单：照 ChatGPT 的条目排，但每条真实接得上才动手，
/// 接不上的当场把原因说清楚（DSH 没有对应接口，不伪造成功）。
Future<void> showChatMenu(
  BuildContext context,
  AppState state,
  String sessionId,
  String title,
) async {
  final session = state.allSessions.where((s) => s['id'] == sessionId).toList();
  final row = session.isEmpty
      ? <String, dynamic>{'id': sessionId, 'title': title}
      : session.first;
  final pinned = row['pinned'] == true;
  final archived = row['archived'] == true;
  final action = await showModalBottomSheet<String>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) => SafeArea(
      child: SizedBox(
        height: MediaQuery.of(ctx).size.height * 0.78,
        child: ListView(
          shrinkWrap: false,
          padding: EdgeInsets.zero,
          children: [
            ListTile(
              key: const ValueKey('gpt-menu-new-chat'),
              leading: const Icon(Icons.edit_outlined, size: 21),
              title: const Text('新聊天'),
              onTap: () => Navigator.of(ctx).pop('new'),
            ),
            ListTile(
              key: const ValueKey('gpt-menu-share'),
              leading: const Icon(Icons.ios_share_outlined, size: 21),
              title: const Text('分享'),
              onTap: () => Navigator.of(ctx).pop('share'),
            ),
            ListTile(
              key: const ValueKey('gpt-menu-pin'),
              leading: Icon(
                pinned ? Icons.push_pin : Icons.push_pin_outlined,
                size: 21,
              ),
              title: Text(pinned ? '取消置顶' : '置顶'),
              onTap: () => Navigator.of(ctx).pop('pin'),
            ),
            ListTile(
              key: const ValueKey('gpt-menu-lock'),
              leading: Icon(
                state.chatLockSessionId == sessionId
                    ? Icons.lock_open_rounded
                    : Icons.lock_outline,
                size: 21,
              ),
              title: Text(
                state.chatLockSessionId == sessionId ? '解除锁定' : '锁定聊天',
              ),
              onTap: () => Navigator.of(ctx).pop('lock'),
            ),
            ListTile(
              leading: const Icon(Icons.create_new_folder_outlined, size: 21),
              title: const Text('添加到项目'),
              onTap: () => Navigator.of(ctx).pop('project'),
            ),
            ListTile(
              key: const ValueKey('gpt-menu-files'),
              leading: const Icon(Icons.attach_file, size: 21),
              title: const Text('已上传文件'),
              onTap: () => Navigator.of(ctx).pop('files'),
            ),
            ListTile(
              key: const ValueKey('gpt-menu-find'),
              leading: const Icon(Icons.search, size: 21),
              title: const Text('在聊天中查找'),
              onTap: () => Navigator.of(ctx).pop('find'),
            ),
            ListTile(
              key: const ValueKey('gpt-menu-home'),
              leading: const Icon(Icons.add_to_home_screen_outlined, size: 21),
              title: const Text('添加到主屏幕'),
              onTap: () => Navigator.of(ctx).pop('home'),
            ),
            ListTile(
              leading: const Icon(Icons.drive_file_rename_outline, size: 21),
              title: const Text('重命名'),
              onTap: () => Navigator.of(ctx).pop('rename'),
            ),
            ListTile(
              key: const ValueKey('gpt-menu-archive'),
              leading: const Icon(Icons.archive_outlined, size: 21),
              title: Text(archived ? '取消归档' : '归档'),
              onTap: () =>
                  Navigator.of(ctx).pop(archived ? 'unarchive' : 'archive'),
            ),
            ListTile(
              key: const ValueKey('gpt-menu-delete'),
              leading: const Icon(
                Icons.delete_outline,
                size: 21,
                color: Color(0xFFE5484D),
              ),
              title: const Text(
                '删除',
                style: TextStyle(color: Color(0xFFE5484D)),
              ),
              onTap: () => Navigator.of(ctx).pop('delete'),
            ),
          ],
        ),
      ),
    ),
  );
  if (action == null || !context.mounted) return;
  switch (action) {
    case 'new':
      final d = defaultWorkspaceOf(state);
      final wid = (d?['id'] ?? '').toString();
      if (wid.isEmpty) {
        showToast(context, '暂无默认工作区');
        return;
      }
      final sid = await state.newSession(wid);
      if (sid == null && context.mounted)
        showToast(context, '新建失败');
      return;
    case 'share':
      await showShareSheet(context, state, sessionId, title);
      return;
    case 'lock':
      if (sessionId.isEmpty) {
        showToast(context, '当前没有打开的会话');
        return;
      }
      final wasLocked = state.chatLockSessionId == sessionId;
      final ok = await NativeBridge.biometricAuthenticate(
        reason: wasLocked ? '解除聊天锁定' : '锁定当前聊天',
      );
      if (!ok) {
        if (context.mounted) showToast(context, '验证未通过');
        return;
      }
      if (wasLocked) {
        await state.clearChatLock();
        if (context.mounted) showToast(context, '已解锁');
      } else {
        await state.setChatLock(sessionId);
        if (context.mounted) showToast(context, '已锁定');
      }
      return;
    case 'project':
      showToast(context, '暂不支持');
      return;
    case 'files':
      await Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const UploadsPage()),
      );
      return;
    case 'home':
      if (sessionId.isEmpty) {
        showToast(context, '当前没有打开的会话');
        return;
      }
      final ok = await NativeBridge.pinChatShortcut(
        sessionId: sessionId,
        title: title.isEmpty ? 'DSH' : title,
      );
      if (context.mounted) {
        showToast(context, ok ? '已添加' : '添加失败');
      }
      return;
    case 'delete':
      showToast(context, '暂不支持');
      return;
    case 'find':
      await showFindInChat(context, state);
      return;
    case 'rename':
    case 'pin':
    case 'archive':
    case 'unarchive':
      await _runSessionAction(context, state, row, action);
      return;
  }
}

/// 在当前会话历史里查找（手机端已经拿到的 history，只在当前打开的会话里找）。
Future<void> showFindInChat(BuildContext context, AppState state) async {
  final history = state.snap.history;
  final ctl = TextEditingController();
  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) {
        final q = ctl.text.trim().toLowerCase();
        final hits = q.isEmpty
            ? const <Map<String, dynamic>>[]
            : history.where((m) {
                final raw = m['text'];
                final t = raw is String
                    ? raw
                    : (raw is List ? raw.join('\n') : '$raw');
                return t.toLowerCase().contains(q);
              }).toList();
        return AlertDialog(
          title: const Text('在聊天中查找'),
          content: SizedBox(
            width: 340,
            height: 320,
            child: Column(
              children: [
                TextField(
                  controller: ctl,
                  autofocus: true,
                  onChanged: (_) => setLocal(() {}),
                  decoration: const InputDecoration(
                    isDense: true,
                    prefixIcon: Icon(Icons.search, size: 18),
                    hintText: '搜索',
                  ),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: q.isEmpty
                      ? const SizedBox.shrink()
                      : hits.isEmpty
                      ? const Align(
                          alignment: Alignment.topLeft,
                          child: Text(
                            '无结果',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: Color(0xFF9A9A9A),
                            ),
                          ),
                        )
                      : ListView.builder(
                          itemCount: hits.length,
                          itemBuilder: (_, i) {
                            final m = hits[i];
                            final raw = m['text'];
                            final t = raw is String
                                ? raw
                                : (raw is List ? raw.join('\n') : '$raw');
                            return ListTile(
                              dense: true,
                              leading: Icon(
                                m['role'] == 'user'
                                    ? Icons.person_outline
                                    : Icons.smart_toy_outlined,
                                size: 18,
                              ),
                              title: Text(
                                t.replaceAll('\n', ' '),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 12.5),
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('关闭'),
            ),
          ],
        );
      },
    ),
  );
}

class RenameDialog extends StatefulWidget {
  final String initial;
  const RenameDialog({super.key, required this.initial});

  @override
  State<RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<RenameDialog> {
  late final TextEditingController _ctrl = TextEditingController(
    text: widget.initial,
  );

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('重命名会话'),
    content: TextField(
      controller: _ctrl,
      autofocus: true,
      decoration: const InputDecoration(hintText: '会话名'),
      onSubmitted: (v) => Navigator.of(context).pop(v),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: () => Navigator.of(context).pop(_ctrl.text),
        child: const Text('保存'),
      ),
    ],
  );
}
