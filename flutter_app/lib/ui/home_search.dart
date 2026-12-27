import 'dart:async';

import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/history_store.dart';
import 'feature_grid.dart';
import 'home_shared.dart';

/// 全局搜索命中类型：会话 / 功能页 / 项目工作区 / 设置。
enum SearchHitKind { session, feature, workspace, settings }

class SearchHit {
  final SearchHitKind kind;
  final String id;
  const SearchHit._(this.kind, this.id);
  const SearchHit.session(String id) : this._(SearchHitKind.session, id);
  const SearchHit.feature(String id) : this._(SearchHitKind.feature, id);
  const SearchHit.workspace(String id) : this._(SearchHitKind.workspace, id);
  const SearchHit.settings() : this._(SearchHitKind.settings, 'settings');
}

/// 全局搜索：会话标题、聊天记录（本机已缓存部分）、项目、功能入口和设置。
Future<SearchHit?> showSearchSheet(BuildContext context, AppState state) {
  return showModalBottomSheet<SearchHit>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) => _SearchSheet(state: state),
  );
}

const Map<String, String> _featureAliases = {
  'library': '资料 资料空间 文件 文档 知识 空间 library',
  'uploads': '上传 已上传文件 文件 附件 upload uploads',
  'projects': '项目 工作区 文件夹 folder project projects',
  'images': '图片 图像 相册 image images',
  'scheduled': '已安排 定时 计划 任务 日程 schedule',
  'codex': 'code 代码 编程 开发 codex',
  'plugin': '插件 扩展 插件管理 plugin plugins',
  'custom': '自定义 设置 偏好 外观 主题 custom',
};

const String _settingsKeywords = '设置 账号 账号与数据 通用 外观 主题 权限 模型 用量 连接 关于 作者';

class _SearchSheet extends StatefulWidget {
  final AppState state;
  const _SearchSheet({required this.state});

  @override
  State<_SearchSheet> createState() => _SearchSheetState();
}

class _SearchSheetState extends State<_SearchSheet> {
  final _ctl = TextEditingController();
  Timer? _debounce;
  List<Map<String, dynamic>> _messageHits = const [];
  bool _searchingMessages = false;
  int _querySeq = 0;

  AppState get state => widget.state;

  @override
  void initState() {
    super.initState();
    state.sessionListNotifier.addListener(_onListChanged);
    // 每次打开都向电脑刷新一次全量会话，避免只搜到之前展开过的那几个工作区。
    // 放到首帧之后再触发，别在弹层构建过程中通知全局状态。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (!state.sessionsLoading) {
        unawaited(state.loadAllSessions(refresh: true));
      }
    });
  }

  void _onListChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _debounce?.cancel();
    state.sessionListNotifier.removeListener(_onListChanged);
    _ctl.dispose();
    super.dispose();
  }

  void _onQueryChanged(String raw) {
    final q = raw.trim();
    _debounce?.cancel();
    final seq = ++_querySeq;
    if (q.isEmpty) {
      if (_searchingMessages || _messageHits.isNotEmpty) {
        setState(() {
          _messageHits = const [];
          _searchingMessages = false;
        });
      } else {
        setState(() {});
      }
      return;
    }
    setState(() => _searchingMessages = true);
    _debounce = Timer(const Duration(milliseconds: 160), () async {
      final hits = await HistoryStore.instance.searchMessages(q, limit: 60);
      if (!mounted || seq != _querySeq) return;
      // 同一个会话最多展示 2 条消息命中，避免刷屏；按最近时间优先。
      final perSession = <String, int>{};
      final picked = <Map<String, dynamic>>[];
      for (final h in hits) {
        final sid = (h['sessionId'] ?? '').toString();
        final n = perSession[sid] ?? 0;
        if (n >= 2) continue;
        perSession[sid] = n + 1;
        picked.add(h);
        if (picked.length >= 16) break;
      }
      setState(() {
        _messageHits = picked;
        _searchingMessages = false;
      });
    });
  }

  Map<String, dynamic>? _sessionById(String id) {
    for (final s in state.allSessions) {
      if ((s['id'] ?? '').toString() == id) return s;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final q = _ctl.text.trim().toLowerCase();
    final sessions = q.isEmpty
        ? const <Map<String, dynamic>>[]
        : state.allSessions.where((s) {
            return sessionTitle(s).toLowerCase().contains(q) ||
                (s['workspaceTitle'] ?? '').toString().toLowerCase().contains(
                  q,
                );
          }).toList();
    final projects = q.isEmpty
        ? const <Map<String, dynamic>>[]
        : state.navWorkspaces.where((w) {
            return (w['title'] ?? '').toString().toLowerCase().contains(q) ||
                (w['path'] ?? '').toString().toLowerCase().contains(q);
          }).toList();
    final features = q.isEmpty
        ? kFeatureApps
        : kFeatureApps.where((a) {
            final hay = '${a.title} ${_featureAliases[a.id] ?? ''}'.toLowerCase();
            return hay.contains(q);
          }).toList();
    final settingsHit =
        q.isEmpty || _settingsKeywords.toLowerCase().contains(q);
    final recent = q.isEmpty
        ? state.allSessions
              .where((s) => s['archived'] != true)
              .take(8)
              .toList()
        : const <Map<String, dynamic>>[];
    final noResult =
        q.isNotEmpty &&
        sessions.isEmpty &&
        projects.isEmpty &&
        features.isEmpty &&
        !settingsHit &&
        _messageHits.isEmpty &&
        !_searchingMessages;

    final height = MediaQuery.of(context).size.height * 0.82;
    return SafeArea(
      top: false,
      child: SizedBox(
        height: height,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 14, 8),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const ValueKey('gpt-search-field'),
                      controller: _ctl,
                      autofocus: true,
                      textInputAction: TextInputAction.search,
                      onChanged: _onQueryChanged,
                      decoration: InputDecoration(
                        isDense: true,
                        prefixIcon: const Icon(Icons.search, size: 19),
                        hintText: '搜索会话、消息、项目、功能',
                        suffixIcon: _ctl.text.isEmpty
                            ? null
                            : IconButton(
                                icon: const Icon(Icons.close, size: 17),
                                onPressed: () {
                                  _ctl.clear();
                                  _onQueryChanged('');
                                },
                              ),
                      ),
                    ),
                  ),
                  if (state.sessionsLoading)
                    const Padding(
                      padding: EdgeInsets.only(left: 8),
                      child: SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.only(bottom: 16),
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                children: [
                  if (q.isEmpty) ...[
                    if (features.isNotEmpty) ...[
                      const _SectionLabel('功能'),
                      for (final a in features)
                        _FeatureHitRow(
                          app: a,
                          onTap: a.available
                              ? () => _pick(SearchHit.feature(a.id))
                              : null,
                        ),
                      if (settingsHit)
                        _HitRow(
                          key: const ValueKey('gpt-search-settings'),
                          icon: Icons.settings_outlined,
                          iconColor: dark
                              ? Colors.white70
                              : const Color(0xFF5B6475),
                          title: '设置',
                          onTap: () => _pick(const SearchHit.settings()),
                        ),
                    ],
                    if (recent.isNotEmpty) ...[
                      const _SectionLabel('最近'),
                      for (final s in recent)
                        _SessionHitRow(
                          session: s,
                          onTap: () => _pick(
                            SearchHit.session((s['id'] ?? '').toString()),
                          ),
                        ),
                    ],
                  ] else ...[
                    if (noResult)
                      const Padding(
                        padding: EdgeInsets.fromLTRB(18, 28, 18, 0),
                        child: Text(
                          '没有找到结果',
                          style: TextStyle(
                            fontSize: 13,
                            color: Color(0xFF8C8C8C),
                          ),
                        ),
                      ),
                    if (features.isNotEmpty || settingsHit) ...[
                      const _SectionLabel('功能'),
                      for (final a in features)
                        _FeatureHitRow(
                          app: a,
                          onTap: a.available
                              ? () => _pick(SearchHit.feature(a.id))
                              : null,
                        ),
                      if (settingsHit)
                        _HitRow(
                          key: const ValueKey('gpt-search-settings'),
                          icon: Icons.settings_outlined,
                          iconColor: dark
                              ? Colors.white70
                              : const Color(0xFF5B6475),
                          title: '设置',
                          onTap: () => _pick(const SearchHit.settings()),
                        ),
                    ],
                    if (projects.isNotEmpty) ...[
                      const _SectionLabel('项目'),
                      for (final w in projects)
                        _HitRow(
                          key: ValueKey('gpt-search-project-${w['id']}'),
                          icon: Icons.folder_rounded,
                          iconColor: const Color(0xFF2F9BEF),
                          title: (w['title'] ?? '项目').toString(),
                          subtitle: (w['path'] ?? '').toString(),
                          highlight: q,
                          onTap: () => _pick(
                            SearchHit.workspace((w['id'] ?? '').toString()),
                          ),
                        ),
                    ],
                    if (sessions.isNotEmpty) ...[
                      const _SectionLabel('聊天'),
                      for (final s in sessions)
                        _SessionHitRow(
                          session: s,
                          highlight: q,
                          onTap: () => _pick(
                            SearchHit.session((s['id'] ?? '').toString()),
                          ),
                        ),
                    ],
                    if (_searchingMessages || _messageHits.isNotEmpty) ...[
                      const _SectionLabel('消息'),
                      if (_searchingMessages && _messageHits.isEmpty)
                        const Padding(
                          padding: EdgeInsets.fromLTRB(18, 6, 18, 6),
                          child: SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        )
                      else
                        for (final h in _messageHits)
                          _MessageHitRow(
                            message: h,
                            session: _sessionById(
                              (h['sessionId'] ?? '').toString(),
                            ),
                            query: q,
                            onTap: () => _pick(
                              SearchHit.session(
                                (h['sessionId'] ?? '').toString(),
                              ),
                            ),
                          ),
                    ],
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _pick(SearchHit hit) {
    Navigator.of(context).pop(hit);
  }
}

class _SectionLabel extends StatelessWidget {
  final String text;
  const _SectionLabel(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 10, 18, 4),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: Color(0xFF8C8C8C),
        ),
      ),
    );
  }
}

class _FeatureHitRow extends StatelessWidget {
  final FeatureAppSpec app;
  final VoidCallback? onTap;
  const _FeatureHitRow({required this.app, this.onTap});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return ListTile(
      key: ValueKey('gpt-search-feature-${app.id}'),
      dense: true,
      visualDensity: VisualDensity.compact,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
      leading: Container(
        width: 30,
        height: 30,
        decoration: BoxDecoration(
          color: app.color.withOpacity(dark ? 0.22 : 0.14),
          borderRadius: BorderRadius.circular(9),
        ),
        child: Icon(
          app.icon,
          size: 17,
          color: app.color,
        ),
      ),
      title: Text(
        app.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 14,
          color: app.available ? null : const Color(0xFF9A9A9A),
        ),
      ),
      trailing: app.available
          ? const Icon(Icons.chevron_right, size: 18, color: Color(0xFFB0B4BC))
          : null,
      onTap: onTap,
    );
  }
}

class _HitRow extends StatelessWidget {
  final IconData icon;
  final Color iconColor;
  final String title;
  final String? subtitle;
  final String highlight;
  final VoidCallback? onTap;
  const _HitRow({
    super.key,
    required this.icon,
    required this.iconColor,
    required this.title,
    this.subtitle,
    this.highlight = '',
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return ListTile(
      dense: true,
      visualDensity: VisualDensity.compact,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
      leading: Icon(icon, size: 20, color: iconColor),
      title: HighlightText(
        text: title,
        query: highlight,
        maxLines: 1,
        style: const TextStyle(fontSize: 14),
      ),
      subtitle: subtitle == null || subtitle!.isEmpty
          ? null
          : HighlightText(
              text: subtitle!,
              query: highlight,
              maxLines: 1,
              style: const TextStyle(fontSize: 11.5, color: Color(0xFF8C8C8C)),
            ),
      onTap: onTap,
    );
  }
}

class _SessionHitRow extends StatelessWidget {
  final Map<String, dynamic> session;
  final String highlight;
  final VoidCallback onTap;
  const _SessionHitRow({
    required this.session,
    this.highlight = '',
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final ws = (session['workspaceTitle'] ?? '').toString();
    final archived = session['archived'] == true;
    return ListTile(
      key: ValueKey('gpt-search-hit-${session['id']}'),
      dense: true,
      visualDensity: VisualDensity.compact,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
      leading: Icon(
        archived ? Icons.archive_outlined : Icons.chat_bubble_outline_rounded,
        size: 19,
        color: dark ? Colors.white60 : const Color(0xFF5B6475),
      ),
      title: HighlightText(
        text: sessionTitle(session),
        query: highlight,
        maxLines: 1,
        style: const TextStyle(fontSize: 14),
      ),
      subtitle: ws.isEmpty
          ? null
          : Text(
              archived ? '$ws · 已归档' : ws,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 11.5, color: Color(0xFF8C8C8C)),
            ),
      onTap: onTap,
    );
  }
}

class _MessageHitRow extends StatelessWidget {
  final Map<String, dynamic> message;
  final Map<String, dynamic>? session;
  final String query;
  final VoidCallback onTap;
  const _MessageHitRow({
    required this.message,
    required this.session,
    required this.query,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final raw = (message['text'] ?? '').toString().replaceAll(RegExp(r'\s+'), ' ');
    final snippet = _snippet(raw, query);
    final title = session == null ? '会话' : sessionTitle(session!);
    return InkWell(
      key: ValueKey('gpt-search-message-${message['sessionId']}-${message['seq']}'),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 7, 16, 7),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(
                (message['role'] ?? '') == 'user'
                    ? Icons.person_outline_rounded
                    : Icons.auto_awesome_outlined,
                size: 18,
                color: dark ? Colors.white60 : const Color(0xFF5B6475),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  HighlightText(
                    text: snippet,
                    query: query,
                    maxLines: 2,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.3,
                      color: dark
                          ? Colors.white70
                          : const Color(0xFF5B6475),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class HighlightText extends StatelessWidget {
  final String text;
  final String query;
  final int maxLines;
  final TextStyle style;
  const HighlightText({
    super.key,
    required this.text,
    required this.query,
    required this.style,
    this.maxLines = 1,
  });

  @override
  Widget build(BuildContext context) {
    final q = query.trim().toLowerCase();
    if (q.isEmpty) {
      return Text(
        text,
        maxLines: maxLines,
        overflow: TextOverflow.ellipsis,
        style: style,
      );
    }
    final lower = text.toLowerCase();
    final spans = <TextSpan>[];
    var start = 0;
    while (true) {
      final idx = lower.indexOf(q, start);
      if (idx < 0) {
        spans.add(TextSpan(text: text.substring(start)));
        break;
      }
      if (idx > start) spans.add(TextSpan(text: text.substring(start, idx)));
      spans.add(
        TextSpan(
          text: text.substring(idx, idx + q.length),
          style: const TextStyle(
            color: Color(0xFF4D6BFE),
            fontWeight: FontWeight.w700,
          ),
        ),
      );
      start = idx + q.length;
    }
    return Text.rich(
      TextSpan(style: style, children: spans),
      maxLines: maxLines,
      overflow: TextOverflow.ellipsis,
    );
  }
}

String _snippet(String text, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) {
    return text.length > 90 ? '${text.substring(0, 90)}…' : text;
  }
  final idx = text.toLowerCase().indexOf(q);
  if (idx < 0) {
    return text.length > 90 ? '${text.substring(0, 90)}…' : text;
  }
  final start = (idx - 24).clamp(0, text.length);
  final end = (idx + q.length + 56).clamp(0, text.length);
  return '${start > 0 ? '…' : ''}${text.substring(start, end)}${end < text.length ? '…' : ''}';
}