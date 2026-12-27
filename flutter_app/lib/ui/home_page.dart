import 'dart:async';

import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/app_state.dart';
import '../core/native_bridge.dart';
import '../main.dart';
import 'app_top_bar.dart';
import 'chat_page.dart';
import 'feature_grid.dart';
import 'home_drawer.dart';
import 'home_projects.dart';
import 'home_search.dart';
import 'home_shared.dart';
import 'library_page.dart';
import 'more_page.dart';
import 'schedule_page.dart';
import 'settings_page.dart';
import 'uploads_page.dart';

/// ChatGPT 式应用壳：首页（功能宫格）/ 对话 / 更多，加一个置顶、项目、纯聊天
/// 分开的侧边抽屉。纯聊天（默认工作区）和项目（其余工作区）不再混成一个列表。
class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _outerKey = GlobalKey<ScaffoldState>();
  // 默认落在会话模式（对话页）；首页宫格与更多页仍从底栏进入。
  int _tab = 1;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final state = AppScope.of(context);
      state.setChatVisible(_tab == 1);
      NativeBridge.listenShortcut((sid) => _openShortcut(state, sid));
      final sid = await NativeBridge.consumePendingSessionId();
      if (sid != null && sid.isNotEmpty) {
        await _openShortcut(state, sid);
      }
    });
  }

  Future<void> _openShortcut(AppState state, String sid) async {
    if (!mounted) return;
    final ok = await state.selectSession(sid);
    if (!mounted) return;
    if (ok) {
      _goTab(1);
    } else if (state.lastError != null) {
      showToast(context, state.lastError!);
    }
  }

  void _goTab(int i) {
    setState(() => _tab = i);
    AppScope.of(context).setChatVisible(i == 1);
  }

  Future<void> _startPureChat(AppState state) async {
    final d = defaultWorkspaceOf(state);
    final wid = (d?['id'] ?? '').toString();
    if (wid.isEmpty) {
      if (!state.sessionsLoaded) {
        showToast(context, '工作区加载中');
        unawaited(state.loadAllSessions(refresh: true));
        return;
      }
      showToast(context, '请先新建项目');
      return;
    }
    final sid = await state.newSession(wid);
    if (!mounted) return;
    if (sid == null) {
      showToast(context, '新建失败');
      return;
    }
    _goTab(1);
  }

  Future<void> _openProjects(AppState state) async {
    await openProjectsPage(
      context,
      onOpenSession: (sid) async {
        if (!mounted) return;
        if (sid != null && sid.isNotEmpty) {
          await state.selectSession(sid);
        }
        if (mounted) _goTab(1);
      },
    );
  }

  Future<void> _openSearch(AppState state) async {
    final hit = await showSearchSheet(context, state);
    if (!mounted) return;
    await _handleSearchHit(hit, state);
  }

  Future<void> _handleSearchHit(SearchHit? hit, AppState state) async {
    if (hit == null || !mounted) return;
    switch (hit.kind) {
      case SearchHitKind.session:
        if (hit.id.isEmpty) return;
        await state.selectSession(hit.id);
        if (mounted) _goTab(1);
      case SearchHitKind.feature:
        final app = kFeatureApps.where((a) => a.id == hit.id).firstOrNull;
        if (app != null && app.available) await _onApp(app, state);
      case SearchHitKind.workspace:
        await _openProjects(state);
      case SearchHitKind.settings:
        _openSettings();
    }
  }

  void _openSettings() {
    Navigator.of(context)
        .push(MaterialPageRoute(builder: (_) => const SettingsPage()));
  }

  Future<void> _onApp(FeatureAppSpec app, AppState state) async {
    if (app.id == 'library') {
      await Navigator.of(context)
          .push(MaterialPageRoute(builder: (_) => const LibraryPage()));
      return;
    }
    if (app.id == 'uploads') {
      await Navigator.of(context)
          .push(MaterialPageRoute(builder: (_) => const UploadsPage()));
      return;
    }
    if (app.id == 'projects') {
      await _openProjects(state);
      return;
    }
    if (app.id == 'scheduled') {
      await Navigator.of(context)
          .push(MaterialPageRoute(builder: (_) => SchedulePage(state: state)));
      return;
    }
    if (app.id == 'plugin') {
      await Navigator.of(context)
          .push(MaterialPageRoute(builder: (_) => const PluginsPage()));
      return;
    }
    if (app.id == 'custom') {
      _openSettings();
      return;
    }
    if (app.id == 'codex') {
      // DSH 本身就是编程代理：这里接到「在项目里开一条聊天」。
      final projects = projectWorkspacesOf(state);
      if (projects.isEmpty) {
        showToast(context, '请先新建项目');
        await _openProjects(state);
        return;
      }
      final selected = await showModalBottomSheet<Map<String, dynamic>>(
        context: context,
        showDragHandle: true,
        builder: (ctx) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 0, 20, 6),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '选择项目',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                  ),
                ),
              ),
              for (final w in projects)
                ListTile(
                  leading: const Icon(
                    Icons.folder_rounded,
                    size: 20,
                    color: Color(0xFF2F9BEF),
                  ),
                  title: Text(
                    (w['title'] ?? '项目').toString(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () => Navigator.of(ctx).pop(w),
                ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      );
      if (selected == null || !mounted) return;
      final sid = await state.newSession((selected['id'] ?? '').toString());
      if (!mounted) return;
      if (sid == null) {
        showToast(context, '新建失败');
        return;
      }
      _goTab(1);
      return;
    }
    if (app.unavailableReason == null) return;
    showToast(context, app.unavailableReason!);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      key: _outerKey,
      drawer: HomeDrawer(
        onPick: (id) async {
          await AppScope.of(context).selectSession(id);
          if (mounted) _goTab(1);
        },
        onNew: () => _startPureChat(AppScope.of(context)),
        onGoHome: () {
          if (mounted) _goTab(0);
        },
        onGoMore: () {
          if (mounted) _goTab(2);
        },
        onOpenProjects: () => _openProjects(AppScope.of(context)),
        onOpenSettings: _openSettings,
        onOpenFeature: (app) => _onApp(app, AppScope.of(context)),
      ),
      body: IndexedStack(
        index: _tab,
        children: [
          _HomeLanding(
            onMenu: () => _outerKey.currentState?.openDrawer(),
            onSettings: _openSettings,
            onApp: (app) => _onApp(app, AppScope.of(context)),
            onSearch: () => _openSearch(AppScope.of(context)),
          ),
          ChatHomePage(
            embedded: true,
            active: _tab == 1,
            onGoHome: () => _goTab(0),
            onGoMore: () => _goTab(2),
            onOpenFeature: (app) => _onApp(app, AppScope.of(context)),
          ),
          MorePage(
            onMenu: () => _outerKey.currentState?.openDrawer(),
            onSettings: _openSettings,
            onApp: (app) => _onApp(app, AppScope.of(context)),
          ),
        ],
      ),
      // 紧凑底部导航：只有图标，顶线贴近图标区域，选中项带柔和胶囊底。
      bottomNavigationBar: _AppBottomNav(index: _tab, onTap: _goTab),
    );
  }
}

/// 紧凑底部导航条：无文字、顶线贴边、选中项用柔和的品牌色胶囊托底。
class _AppBottomNav extends StatelessWidget {
  final int index;
  final ValueChanged<int> onTap;
  const _AppBottomNav({required this.index, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final bg = dark ? const Color(0xFF14161B) : Colors.white;
    final idle = dark ? const Color(0xFF8B92A1) : const Color(0xFF8C919B);
    const items = [
      _NavSpec(
        key: ValueKey('nav-home'),
        label: '首页',
        icon: Icons.space_dashboard_outlined,
        selectedIcon: Icons.space_dashboard_rounded,
      ),
      _NavSpec(
        key: ValueKey('nav-chat'),
        label: '对话',
        icon: Icons.forum_outlined,
        selectedIcon: Icons.forum_rounded,
      ),
      _NavSpec(
        key: ValueKey('nav-more'),
        label: '更多',
        icon: Icons.more_horiz_rounded,
        selectedIcon: Icons.more_horiz_rounded,
      ),
    ];
    return Material(
      color: bg,
      child: SafeArea(
        top: false,
        child: SizedBox(
          key: const ValueKey('main-nav'),
          height: 38,
          child: Row(
            children: [
              for (var i = 0; i < items.length; i++)
                Expanded(
                  child: _NavButton(
                    spec: items[i],
                    selected: index == i,
                    idleColor: idle,
                    onTap: () => onTap(i),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NavSpec {
  final Key key;
  final String label;
  final IconData icon;
  final IconData selectedIcon;
  const _NavSpec({
    required this.key,
    required this.label,
    required this.icon,
    required this.selectedIcon,
  });
}

class _NavButton extends StatelessWidget {
  final _NavSpec spec;
  final bool selected;
  final Color idleColor;
  final VoidCallback onTap;
  const _NavButton({
    required this.spec,
    required this.selected,
    required this.idleColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final active = const Color(0xFF4D6BFE);
    final pill = dark ? const Color(0xFF1C2646) : const Color(0xFFEEF2FF);
    return Semantics(
      key: spec.key,
      button: true,
      selected: selected,
      label: spec.label,
      child: InkResponse(
        onTap: onTap,
        radius: 36,
        containedInkWell: true,
        highlightShape: BoxShape.rectangle,
        child: SizedBox(
          height: 38,
          child: Center(
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOut,
              width: 46,
              height: 28,
              decoration: BoxDecoration(
                color: selected ? pill : Colors.transparent,
                borderRadius: BorderRadius.circular(14),
              ),
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 160),
                switchInCurve: Curves.easeOut,
                switchOutCurve: Curves.easeIn,
                transitionBuilder: (child, anim) => ScaleTransition(
                  scale: Tween<double>(begin: 0.86, end: 1).animate(anim),
                  child: child,
                ),
                child: Icon(
                  selected ? spec.selectedIcon : spec.icon,
                  key: ValueKey(selected),
                  size: 21,
                  color: selected ? active : idleColor,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _HomeLanding extends StatelessWidget {
  final VoidCallback onMenu;
  final VoidCallback onSettings;
  final void Function(FeatureAppSpec app) onApp;
  final VoidCallback onSearch;

  const _HomeLanding({
    required this.onMenu,
    required this.onSettings,
    required this.onApp,
    required this.onSearch,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return SafeArea(
      child: Column(
        children: [
          AppTopBar(
            menuKey: const ValueKey('gpt-home-menu'),
            onMenu: onMenu,
            actions: [
              AppTopButton(
                key: const ValueKey('gpt-home-settings'),
                icon: Icons.settings_outlined,
                tooltip: '设置',
                onPressed: onSettings,
              ),
            ],
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Column(
                children: [
                  FeatureGrid(onApp: onApp),
                  const SizedBox(height: 6),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
            child: Material(
              color: dark ? const Color(0xFF21242B) : Colors.white,
              elevation: 2,
              shadowColor: dark ? Colors.black45 : const Color(0x22000000),
              borderRadius: BorderRadius.circular(28),
              child: InkWell(
                key: const ValueKey('gpt-search'),
                borderRadius: BorderRadius.circular(28),
                onTap: onSearch,
                child: Container(
                  height: 52,
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(28),
                    border: Border.all(
                      color: dark
                          ? const Color(0xFF2E323B)
                          : const Color(0xFFEDEDED),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.search,
                        size: 22,
                        color: dark ? Colors.white70 : const Color(0xFF1A1A1A),
                      ),
                      const Expanded(
                        child: Center(
                          child: Text(
                            '搜索',
                            style: TextStyle(
                              fontSize: 16,
                              color: Color(0xFF8C8C8C),
                            ),
                          ),
                        ),
                      ),
                      Icon(
                        Icons.mic_none_rounded,
                        size: 22,
                        color: dark ? Colors.white70 : const Color(0xFF1A1A1A),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 插件清单：走 DSH 原来的插件接口，只读展示；启停/安装仍然在电脑端做。
class PluginsPage extends StatefulWidget {
  const PluginsPage({super.key});

  @override
  State<PluginsPage> createState() => _PluginsPageState();
}

class _PluginsPageState extends State<PluginsPage> {
  bool _loading = true;
  String? _error;
  Map<String, dynamic>? _data;

  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      _load();
    }
  }

  Future<void> _load() async {
    final state = AppScope.of(context);
    final api = state.api;
    if (api == null) {
      setState(() {
        _loading = false;
        _error = '未连接';
      });
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final data = await api.plugins();
      if (!mounted) return;
      setState(() {
        _data = data;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e is DshException ? e.message : '$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final bundles = ((_data?['bundles'] as List?) ?? const [])
        .whereType<Map>()
        .toList();
    final entries = ((_data?['entries'] as List?) ?? const [])
        .whereType<Map>()
        .toList();
    final official = ((_data?['official'] as List?) ?? const [])
        .whereType<Map>()
        .toList();
    final bundleErr = (_data?['bundlesError'] ?? '').toString();
    final entryErr = (_data?['builtinError'] ?? '').toString();
    final officialErr = (_data?['officialError'] ?? '').toString();
    return Scaffold(
      appBar: AppBar(
        title: const Text('插件'),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh, size: 20),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : _error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('加载失败', textAlign: TextAlign.center),
                    const SizedBox(height: 10),
                    OutlinedButton(onPressed: _load, child: const Text('重试')),
                  ],
                ),
              ),
            )
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(14, 8, 14, 24),
                children: [
                  if (bundles.isEmpty &&
                      entries.isEmpty &&
                      official.isEmpty &&
                      bundleErr.isEmpty &&
                      entryErr.isEmpty &&
                      officialErr.isEmpty)
                    const Padding(
                      padding: EdgeInsets.only(top: 40),
                      child: Center(
                        child: Text(
                          '暂无插件',
                          style: TextStyle(color: Color(0xFF8C8C8C)),
                        ),
                      ),
                    ),
                  if (bundles.isNotEmpty) ...[
                    const _PluginsSection('已装插件'),
                    for (final b in bundles)
                      ListTile(
                        dense: true,
                        leading: Icon(
                          b['enabled'] == false
                              ? Icons.extension_outlined
                              : Icons.extension_rounded,
                          size: 19,
                          color: b['enabled'] == false
                              ? const Color(0xFF9A9A9A)
                              : const Color(0xFF27C7B8),
                        ),
                        title: Text(
                          (b['name'] ?? '未命名插件').toString(),
                          style: const TextStyle(fontSize: 14),
                        ),
                        subtitle: Text(
                          '${b['version'] != null ? 'v${b['version']} · ' : ''}${b['enabled'] == false ? '已停用' : '已启用'}'
                          '${b['installed'] == false ? ' · 未安装' : ''}',
                          style: const TextStyle(fontSize: 11.5),
                        ),
                      ),
                  ],
                  if (official.isNotEmpty) ...[
                    const _PluginsSection('官方插件'),
                    for (final o in official)
                      ListTile(
                        dense: true,
                        leading: const Icon(
                          Icons.verified_outlined,
                          size: 19,
                          color: Color(0xFF4D6BFE),
                        ),
                        title: Text(
                          (o['title'] ?? o['name'] ?? o['id'] ?? '').toString(),
                          style: const TextStyle(fontSize: 14),
                        ),
                      ),
                  ],
                  if (entries.isNotEmpty) ...[
                    const _PluginsSection('内置条目'),
                    for (final e in entries)
                      ListTile(
                        dense: true,
                        leading: const Icon(Icons.widgets_outlined, size: 19),
                        title: Text(
                          (e['title'] ?? e['id'] ?? e['name'] ?? '').toString(),
                          style: const TextStyle(fontSize: 14),
                        ),
                      ),
                  ],
                  if ([
                    bundleErr,
                    entryErr,
                    officialErr,
                  ].any((e) => e.isNotEmpty))
                    Padding(
                      padding: const EdgeInsets.fromLTRB(4, 12, 4, 0),
                      child: const Text(
                        '部分加载失败',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: Color(0xFF9A9A9A),
                        ),
                      ),
                    ),
                ],
              ),
            ),
    );
  }
}

class _PluginsSection extends StatelessWidget {
  final String text;
  const _PluginsSection(this.text);

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
    child: Text(
      text,
      style: const TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w700,
        color: Color(0xFF8C8C8C),
      ),
    ),
  );
}
