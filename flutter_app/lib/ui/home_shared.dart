import 'package:flutter/material.dart';

import '../core/app_state.dart';

/// 电脑上只有一个工作区时，它就是默认的「纯聊天」空间；
/// 有多个时，名字/路径带 default 的那个算纯聊天，其余都算项目。
bool isDefaultWorkspace(
  Map<String, dynamic> w, {
  required List<Map<String, dynamic>> all,
}) {
  final title = (w['title'] ?? '').toString().toLowerCase();
  final path = (w['path'] ?? '').toString().toLowerCase();
  if (title.contains('default-workspace') ||
      title.contains('默认') ||
      path.contains('deepseek-harness-default-workspace')) {
    return true;
  }
  return all.length == 1;
}

Map<String, dynamic>? defaultWorkspaceOf(AppState state) {
  for (final w in state.navWorkspaces) {
    if (isDefaultWorkspace(w, all: state.navWorkspaces)) return w;
  }
  return null;
}

List<Map<String, dynamic>> projectWorkspacesOf(AppState state) => state
    .navWorkspaces
    .where((w) => !isDefaultWorkspace(w, all: state.navWorkspaces))
    .toList();

List<Map<String, dynamic>> sessionsOfWorkspace(
  AppState state,
  String workspaceId,
) => state.allSessions
    .where((s) => (s['workspaceId'] ?? '').toString() == workspaceId)
    .toList();

/// 纯聊天 = 默认工作区里的会话（不含已归档）；项目会话不进这里。
List<Map<String, dynamic>> pureChatSessionsOf(AppState state) {
  final d = defaultWorkspaceOf(state);
  if (d == null) return const [];
  final id = (d['id'] ?? '').toString();
  if (id.isEmpty) return const [];
  return sessionsOfWorkspace(
    state,
    id,
  ).where((s) => s['archived'] != true && s['pinned'] != true).toList();
}

List<Map<String, dynamic>> pinnedSessionsOf(AppState state) => state.allSessions
    .where((s) => s['pinned'] == true && s['archived'] != true)
    .toList();

String sessionTitle(Map<String, dynamic> s) {
  final t = (s['title'] ?? '').toString().trim();
  return t.isEmpty ? '未命名会话' : t;
}

String formatWhen(int ms) {
  if (ms <= 0) return '';
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  final now = DateTime.now();
  final hm =
      '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  bool same(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;
  if (same(d, now)) return '今天 $hm';
  final y = DateTime(
    now.year,
    now.month,
    now.day,
  ).subtract(const Duration(days: 1));
  if (same(d, y)) return '昨天';
  if (d.year == now.year) return '${d.month}月${d.day}日';
  return '${d.year}年${d.month}月${d.day}日';
}

void showToast(BuildContext context, String text) {
  ScaffoldMessenger.maybeOf(context)?.showSnackBar(
    SnackBar(content: Text(text), duration: const Duration(seconds: 2)),
  );
}
