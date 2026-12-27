import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../main.dart';
import 'home_menu.dart';
import 'home_shared.dart';
import 'workspace_folder_picker.dart';

/// 打开「项目」页；用户在项目里点开/新建了某条会话时，把会话 id 交回调用方。
Future<void> openProjectsPage(
  BuildContext context, {
  required Future<void> Function(String? sessionId) onOpenSession,
}) async {
  final result = await Navigator.of(context).push<_ProjectPick>(
    MaterialPageRoute(builder: (_) => const ProjectsPage()),
  );
  if (result == null) return;
  await onOpenSession(result.sessionId);
}

class _ProjectPick {
  final String? sessionId;
  const _ProjectPick(this.sessionId);
}

class ProjectsPage extends StatefulWidget {
  const ProjectsPage({super.key});

  @override
  State<ProjectsPage> createState() => _ProjectsPageState();
}

class _ProjectsPageState extends State<ProjectsPage> {
  bool _picking = false;

  Future<void> _newProject(AppState state) async {
    if (_picking) return;
    setState(() => _picking = true);
    try {
      final picked = await showModalBottomSheet<Map<String, dynamic>>(
        context: context,
        showDragHandle: true,
        isScrollControlled: true,
        builder: (ctx) => SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(ctx).size.height * 0.86,
            ),
            child: WorkspaceFolderPicker(state: state),
          ),
        ),
      );
      if (!mounted || picked == null) return;
      await state.loadAllSessions(refresh: true);
      if (!mounted) return;
      showToast(context, '已创建项目');
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final projects = projectWorkspacesOf(state);
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      appBar: AppBar(
        title: const Text('项目'),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: () => state.loadAllSessions(refresh: true),
            icon: const Icon(Icons.refresh, size: 20),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        key: const ValueKey('gpt-new-project'),
        onPressed: _picking ? null : () => _newProject(state),
        icon: const Icon(Icons.create_new_folder_outlined, size: 19),
        label: const Text('新建项目'),
      ),
      body: RefreshIndicator(
        onRefresh: () => state.loadAllSessions(refresh: true),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 96),
          children: [
            if (state.sessionsLoading && !state.sessionsLoaded)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 50),
                child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
              )
            else if (state.sessionsError != null && state.navWorkspaces.isEmpty)
              Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  children: [
                    Text(
                      '加载失败',
                      style: const TextStyle(fontSize: 13),
                    ),
                    const SizedBox(height: 10),
                    OutlinedButton(
                      onPressed: () => state.loadAllSessions(refresh: true),
                      child: const Text('重试'),
                    ),
                  ],
                ),
              )
            else if (projects.isEmpty)
              Container(
                key: const ValueKey('gpt-projects-empty'),
                margin: const EdgeInsets.only(top: 30),
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: dark
                      ? const Color(0xFF1E2128)
                      : const Color(0xFFF7F8FA),
                  borderRadius: BorderRadius.circular(18),
                ),
                child: const Column(
                  children: [
                    Icon(
                      Icons.folder_open_rounded,
                      size: 34,
                      color: Color(0xFF2F9BEF),
                    ),
                    SizedBox(height: 10),
                    Text(
                      '暂无项目',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              )
            else
              for (final w in projects)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Material(
                    color: dark ? const Color(0xFF1E2128) : Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                      side: BorderSide(
                        color: dark
                            ? const Color(0xFF2A2D34)
                            : const Color(0xFFECEDEF),
                      ),
                    ),
                    child: ListTile(
                      key: ValueKey('gpt-project-${w['id']}'),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                      leading: Container(
                        width: 38,
                        height: 38,
                        decoration: BoxDecoration(
                          color: const Color(0x1A2F9BEF),
                          borderRadius: BorderRadius.circular(11),
                        ),
                        child: const Icon(
                          Icons.folder_rounded,
                          color: Color(0xFF2F9BEF),
                          size: 22,
                        ),
                      ),
                      title: Text(
                        (w['title'] ?? '未命名项目').toString(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      trailing: const Icon(Icons.chevron_right, size: 20),
                      onTap: () async {
                        final picked = await Navigator.of(context)
                            .push<_ProjectPick>(
                              MaterialPageRoute(
                                builder: (_) =>
                                    ProjectDetailPage(workspace: w),
                              ),
                            );
                        if (picked != null && mounted) {
                          Navigator.of(context).pop(picked);
                        }
                      },
                    ),
                  ),
                ),
          ],
        ),
      ),
    );
  }
}

class ProjectDetailPage extends StatefulWidget {
  final Map<String, dynamic> workspace;
  const ProjectDetailPage({super.key, required this.workspace});

  @override
  State<ProjectDetailPage> createState() => _ProjectDetailPageState();
}

class _ProjectDetailPageState extends State<ProjectDetailPage> {
  bool _creating = false;

  Future<void> _newChat(AppState state) async {
    if (_creating) return;
    setState(() => _creating = true);
    final id = (widget.workspace['id'] ?? '').toString();
    final sid = await state.newSession(id);
    if (!mounted) return;
    setState(() => _creating = false);
    if (sid == null) {
      showToast(context, '新建失败');
      return;
    }
    // 用新建返回的会话 id，不再读 snap.boundSessionId（那是旧会话）。
    Navigator.of(context).pop(_ProjectPick(sid));
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final id = (widget.workspace['id'] ?? '').toString();
    final title = (widget.workspace['title'] ?? '项目').toString();
    final sessions = sessionsOfWorkspace(state, id);
    final active = sessions.where((s) => s['archived'] != true).toList();
    final archived = sessions.where((s) => s['archived'] == true).toList();
    return Scaffold(
      appBar: AppBar(
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      floatingActionButton: FloatingActionButton.extended(
        key: const ValueKey('project-new-chat'),
        onPressed: _creating ? null : () => _newChat(state),
        icon: const Icon(Icons.add_comment_outlined, size: 18),
        label: const Text('新聊天'),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
        children: [
          if (sessions.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 40),
              child: Center(
                child: Text(
                  '暂无聊天',
                  style: TextStyle(fontSize: 13, color: Color(0xFF8C8C8C)),
                ),
              ),
            ),
          if (active.isNotEmpty) ...[
            const Padding(
              padding: EdgeInsets.fromLTRB(6, 6, 6, 6),
              child: Text(
                '聊天',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF8C8C8C),
                ),
              ),
            ),
            for (final s in active) _sessionTile(state, s),
          ],
          if (archived.isNotEmpty) ...[
            const Padding(
              padding: EdgeInsets.fromLTRB(6, 16, 6, 6),
              child: Text(
                '已归档',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF8C8C8C),
                ),
              ),
            ),
            for (final s in archived) _sessionTile(state, s),
          ],
        ],
      ),
    );
  }

  Widget _sessionTile(AppState state, Map<String, dynamic> s) {
    final id = (s['id'] ?? '').toString();
    final archived = s['archived'] == true;
    final pinned = s['pinned'] == true;
    final when = formatWhen((s['createdAt'] as num?)?.toInt() ?? 0);
    return ListTile(
      dense: true,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      leading: Icon(
        archived ? Icons.archive_outlined : Icons.chat_bubble_outline_rounded,
        size: 19,
        color: archived ? const Color(0xFF9A9A9A) : null,
      ),
      title: Row(
        children: [
          if (pinned)
            const Padding(
              padding: EdgeInsets.only(right: 4),
              child: Icon(Icons.push_pin, size: 13, color: Color(0xFF4D6BFE)),
            ),
          Expanded(
            child: Text(
              sessionTitle(s),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14,
                color: archived ? const Color(0xFF9A9A9A) : null,
              ),
            ),
          ),
        ],
      ),
      subtitle: when.isEmpty
          ? null
          : Text(when, style: const TextStyle(fontSize: 11)),
      onTap: archived
          ? null
          : () => Navigator.of(context).pop(_ProjectPick(id)),
      onLongPress: () => showSessionActions(context, state, s),
    );
  }
}
