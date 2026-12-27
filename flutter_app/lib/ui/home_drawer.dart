import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../main.dart';
import 'home_menu.dart';
import 'feature_grid.dart';
import 'home_search.dart';
import 'home_shared.dart';

/// ChatGPT 式侧边抽屉：置顶 / 项目 / 纯聊天 分开列，不再把项目和纯聊天混在
/// 一个「我的会话」里。底部是 新建会话、搜索、设置。
class HomeDrawer extends StatefulWidget {
  final void Function(String sessionId) onPick;
  final VoidCallback onNew;
  final VoidCallback? onGoHome;
  final VoidCallback? onGoMore;
  final Future<void> Function()? onOpenProjects;
  final VoidCallback? onOpenSettings;
  final Future<void> Function(FeatureAppSpec app)? onOpenFeature;
  final bool showHomeEntries;

  const HomeDrawer({
    super.key,
    required this.onPick,
    required this.onNew,
    this.onGoHome,
    this.onGoMore,
    this.onOpenProjects,
    this.onOpenSettings,
    this.onOpenFeature,
    this.showHomeEntries = true,
  });

  @override
  State<HomeDrawer> createState() => _HomeDrawerState();
}

class _HomeDrawerState extends State<HomeDrawer> {
  AppState? _state;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 用非依赖查找：AppScope.of 会把抽屉挂到 AppState 的全局通知上，
    // 流式期间每帧都会白重建整个抽屉；这里只订阅独立的会话列表通知源。
    final s = context.getInheritedWidgetOfExactType<AppScope>()?.notifier;
    if (s == null || identical(s, _state)) return;
    _state?.sessionListNotifier.removeListener(_onSessionList);
    _state = s;
    s.sessionListNotifier.addListener(_onSessionList);
  }

  void _onSessionList() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _state?.sessionListNotifier.removeListener(_onSessionList);
    super.dispose();
  }

  Future<void> _search(AppState state) async {
    final nav = Navigator.of(context);
    Navigator.of(context).pop();
    final hit = await showSearchSheet(nav.context, state);
    if (hit == null || !mounted) return;
    switch (hit.kind) {
      case SearchHitKind.session:
        if (hit.id.isNotEmpty) widget.onPick(hit.id);
      case SearchHitKind.feature:
        final app = kFeatureApps.where((a) => a.id == hit.id).firstOrNull;
        if (app != null && app.available) {
          await widget.onOpenFeature?.call(app);
        }
      case SearchHitKind.workspace:
        await widget.onOpenProjects?.call();
      case SearchHitKind.settings:
        widget.onOpenSettings?.call();
    }
  }

  Future<void> _openArchived(AppState state) async {
    final archived = state.allSessions
        .where((s) => s['archived'] == true)
        .toList();
    final id = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(ctx).size.height * 0.6,
          ),
          child: ListView(
            shrinkWrap: true,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text(
                  '已归档',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                ),
              ),
              if (archived.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(20),
                  child: Text(
                    '暂无归档',
                    style: TextStyle(fontSize: 13, color: Color(0xFF8C8C8C)),
                  ),
                ),
              for (final s in archived)
                ListTile(
                  leading: const Icon(Icons.archive_outlined, size: 19),
                  title: Text(
                    sessionTitle(s),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: TextButton(
                    onPressed: () async {
                      await state.unarchiveSession((s['id'] ?? '').toString());
                      if (ctx.mounted) Navigator.of(ctx).pop();
                    },
                    child: const Text('取消归档'),
                  ),
                  onTap: () =>
                      Navigator.of(ctx).pop((s['id'] ?? '').toString()),
                ),
            ],
          ),
        ),
      ),
    );
    if (id != null && id.isNotEmpty && mounted) widget.onPick(id);
  }

  @override
  Widget build(BuildContext context) {
    // 只订阅会话列表通知（审计 P1）：流式 token / live 文本每帧通知不再重建抽屉。
    final state = _state!;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final bg = dark ? const Color(0xFF191B20) : const Color(0xFFF7F7F8);
    final pinned = pinnedSessionsOf(state);
    final projects = projectWorkspacesOf(state);
    final chats = pureChatSessionsOf(state);
    final archivedCount = state.allSessions
        .where((s) => s['archived'] == true)
        .length;
    return Drawer(
      backgroundColor: bg,
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          state.account?.machine ?? '这台电脑',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF8C8C8C),
                          ),
                        ),
                      ),
                      _LinkDot(link: state.link),
                    ],
                  ),
                  const SizedBox(height: 4),
                  if (widget.showHomeEntries) ...[
                    _navTile(
                      context,
                      Icons.home_outlined,
                      '首页',
                      widget.onGoHome,
                    ),
                    _navTile(
                      context,
                      Icons.grid_view_rounded,
                      '更多',
                      widget.onGoMore,
                    ),
                    const Divider(height: 18),
                  ],
                  if (state.sessionsLoading && !state.sessionsLoaded)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 26),
                      child: Center(
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  else if (state.sessionsError != null &&
                      state.allSessions.isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '加载失败',
                            style: const TextStyle(fontSize: 12.5),
                          ),
                          const SizedBox(height: 6),
                          OutlinedButton(
                            onPressed: () =>
                                state.loadAllSessions(refresh: true),
                            child: const Text('重试'),
                          ),
                        ],
                      ),
                    )
                  else ...[
                    if (pinned.isNotEmpty) ...[
                      _section('置顶'),
                      for (final s in pinned) _sessionRow(context, state, s),
                    ],
                    _section('项目'),
                    if (projects.isEmpty)
                      const Padding(
                        padding: EdgeInsets.fromLTRB(12, 2, 12, 4),
                        child: Text(
                          '暂无项目',
                          style: TextStyle(
                            fontSize: 12,
                            color: Color(0xFF9A9A9A),
                          ),
                        ),
                      )
                    else
                      for (final w in projects)
                        ListTile(
                          key: ValueKey('drawer-project-${w['id']}'),
                          dense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                          leading: const Icon(
                            Icons.folder_rounded,
                            size: 19,
                            color: Color(0xFF2F9BEF),
                          ),
                          title: Text(
                            (w['title'] ?? '未命名项目').toString(),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 14),
                          ),
                          trailing: const Icon(Icons.chevron_right, size: 18),
                          onTap: widget.onOpenProjects == null
                              ? null
                              : () async {
                                  Navigator.of(context).pop();
                                  await widget.onOpenProjects!();
                                },
                        ),
                    if (widget.onOpenProjects != null)
                      ListTile(
                        dense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                        ),
                        visualDensity: VisualDensity.compact,
                        leading: const Icon(
                          Icons.create_new_folder_outlined,
                          size: 18,
                        ),
                        title: const Text(
                          '新建项目',
                          style: TextStyle(fontSize: 13),
                        ),
                        onTap: () async {
                          Navigator.of(context).pop();
                          await widget.onOpenProjects!();
                        },
                      ),
                    const Divider(height: 18),
                    _section('聊天'),
                    if (chats.isEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 2, 12, 4),
                        child: Text(
                          state.sessionsLoaded ? '暂无聊天' : '',
                          style: const TextStyle(
                            fontSize: 12,
                            color: Color(0xFF9A9A9A),
                          ),
                        ),
                      )
                    else
                      for (final s in chats) _sessionRow(context, state, s),
                    if (archivedCount > 0)
                      ListTile(
                        dense: true,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 12,
                        ),
                        leading: const Icon(Icons.archive_outlined, size: 18),
                        title: Text(
                          '已归档 ($archivedCount)',
                          style: const TextStyle(fontSize: 13),
                        ),
                        onTap: () => _openArchived(state),
                      ),
                  ],
                ],
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
              child: Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      key: const ValueKey('drawer-new-chat'),
                      onPressed: () {
                        Navigator.of(context).pop();
                        widget.onNew();
                      },
                      icon: const Icon(Icons.edit_outlined, size: 17),
                      label: const Text(
                        '新建会话',
                        style: TextStyle(fontSize: 13.5),
                      ),
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 11),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(22),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  IconButton(
                    key: const ValueKey('drawer-search'),
                    tooltip: '搜索',
                    onPressed: () => _search(state),
                    icon: const Icon(Icons.search, size: 21),
                  ),
                  IconButton(
                    key: const ValueKey('drawer-settings'),
                    tooltip: '设置',
                    onPressed: widget.onOpenSettings,
                    icon: const Icon(Icons.settings_outlined, size: 21),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _navTile(
    BuildContext context,
    IconData icon,
    String label,
    VoidCallback? onTap,
  ) {
    return ListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      leading: Icon(icon, size: 20),
      title: Text(label, style: const TextStyle(fontSize: 15)),
      onTap: onTap == null
          ? () => Navigator.of(context).pop()
          : () {
              Navigator.of(context).pop();
              onTap();
            },
    );
  }

  Widget _section(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 12, 12, 5),
    child: Text(
      text,
      style: const TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w700,
        color: Color(0xFF8C8C8C),
      ),
    ),
  );

  Widget _sessionRow(
    BuildContext context,
    AppState state,
    Map<String, dynamic> s,
  ) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final id = (s['id'] ?? '').toString();
    final bound = id == state.snap.boundSessionId;
    final running = s['running'] == true;
    return ListTile(
      key: ValueKey('drawer-session-$id'),
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
      selected: bound,
      selectedTileColor: dark
          ? const Color(0xFF232833)
          : const Color(0xFFE9EBF0),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      title: Row(
        children: [
          Expanded(
            child: Text(
              sessionTitle(s),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 14,
                fontWeight: bound ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ),
          if (running)
            const Padding(
              padding: EdgeInsets.only(left: 6),
              child: SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
        ],
      ),
      onTap: () {
        Navigator.of(context).pop();
        widget.onPick(id);
      },
      onLongPress: () => showSessionActions(context, state, s),
    );
  }
}

class _LinkDot extends StatelessWidget {
  final LinkState link;
  const _LinkDot({required this.link});

  @override
  Widget build(BuildContext context) {
    final color = switch (link) {
      LinkState.open => const Color(0xFF22C55E),
      LinkState.connecting || LinkState.reconnecting => const Color(0xFFF59E0B),
      LinkState.error => const Color(0xFFE5484D),
      LinkState.offline => const Color(0xFFB0B0B0),
    };
    return Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }
}
