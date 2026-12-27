import 'package:flutter/material.dart';

import '../main.dart';

/// 资料空间：按工作区浏览本机文件夹。
class LibraryPage extends StatefulWidget {
  const LibraryPage({super.key});

  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends State<LibraryPage> {
  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final workspaces = state.navWorkspaces;
    return Scaffold(
      appBar: AppBar(
        title: const Text('资料空间'),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: state.sessionsLoading
                ? null
                : () => state.loadAllSessions(refresh: true),
            icon: const Icon(Icons.refresh_rounded, size: 20),
          ),
        ],
      ),
      body: workspaces.isEmpty
          ? const Center(
              child: Text(
                '暂无工作区',
                style: TextStyle(fontSize: 13.5, color: Color(0xFF9A9A9A)),
              ),
            )
          : ListView.separated(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
              itemCount: workspaces.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (context, i) {
                final w = workspaces[i];
                final title = (w['title'] ?? '未命名工作区').toString();
                final path = (w['path'] ?? '').toString();
                return ListTile(
                  leading: const Icon(Icons.folder_rounded, size: 20),
                  title: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: path.isEmpty
                      ? null
                      : Text(
                          path,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11.5),
                        ),
                  onTap: path.isEmpty
                      ? null
                      : () => Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => _FolderBrowserPage(
                              rootPath: path,
                              rootTitle: title,
                            ),
                          ),
                        ),
                );
              },
            ),
    );
  }
}

class _FolderBrowserPage extends StatefulWidget {
  final String rootPath;
  final String rootTitle;

  const _FolderBrowserPage({
    required this.rootPath,
    required this.rootTitle,
  });

  @override
  State<_FolderBrowserPage> createState() => _FolderBrowserPageState();
}

class _FolderBrowserPageState extends State<_FolderBrowserPage> {
  String _path = '';
  final List<String> _ancestors = [];
  List<Map<String, dynamic>> _dirs = const [];
  bool _loading = true;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _path = widget.rootPath;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  Future<void> _load() async {
    final api = AppScope.of(context).api;
    if (api == null) {
      setState(() {
        _loading = false;
        _failed = true;
      });
      return;
    }
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final data = await api.browse(_path);
      final dirs = ((data['dirs'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList(growable: false);
      if (!mounted) return;
      setState(() {
        _dirs = dirs;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  void _openChild(String childPath) {
    setState(() {
      _ancestors.add(_path);
      _path = childPath;
    });
    _load();
  }

  void _goUp() {
    if (_ancestors.isEmpty) return;
    setState(() => _path = _ancestors.removeLast());
    _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(
          widget.rootTitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          if (_ancestors.isNotEmpty)
            IconButton(
              tooltip: '上一级',
              onPressed: _goUp,
              icon: const Icon(Icons.arrow_upward_rounded, size: 20),
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : _failed
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('加载失败'),
                  const SizedBox(height: 10),
                  OutlinedButton(
                    onPressed: _load,
                    child: const Text('重试'),
                  ),
                ],
              ),
            )
          : _dirs.isEmpty
          ? const Center(
              child: Text(
                '空文件夹',
                style: TextStyle(fontSize: 13.5, color: Color(0xFF9A9A9A)),
              ),
            )
          : ListView.separated(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
              itemCount: _dirs.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (context, i) {
                final d = _dirs[i];
                final name = (d['name'] ?? '').toString();
                final childPath = (d['path'] ?? '').toString();
                return ListTile(
                  leading: const Icon(Icons.folder_outlined, size: 20),
                  title: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: childPath.isEmpty
                      ? null
                      : () => _openChild(childPath),
                );
              },
            ),
    );
  }
}