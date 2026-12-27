import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/app_state.dart';

class WorkspaceFolderPicker extends StatefulWidget {
  final AppState state;
  const WorkspaceFolderPicker({required this.state});

  @override
  State<WorkspaceFolderPicker> createState() => WorkspaceFolderPickerState();
}

class WorkspaceFolderPickerState extends State<WorkspaceFolderPicker> {
  Map<String, dynamic>? _roots;
  String? _rootsErr;
  bool _rootsLoading = true;

  String? _path; // null = 常用位置第一屏
  Map<String, dynamic>? _dir;
  String? _dirErr;
  bool _dirLoading = false;

  bool _busy = false; // 登记工作区进行中
  String? _pickErr;
  bool _mkdirOpen = false;
  bool _mkdirBusy = false;
  String? _mkdirErr;
  final _mkdirCtl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadRoots();
  }

  @override
  void dispose() {
    _mkdirCtl.dispose();
    super.dispose();
  }

  DshApi? get _api => widget.state.api;

  String _errText(Object e) => e is DshException ? e.message : '$e';

  Future<void> _loadRoots() async {
    final api = _api;
    if (api == null) return;
    setState(() {
      _rootsLoading = true;
      _rootsErr = null;
    });
    try {
      final d = await api.browseRoots();
      if (!mounted) return;
      setState(() {
        _roots = d;
        _rootsLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _rootsErr = _errText(e);
        _rootsLoading = false;
      });
    }
  }

  Future<void> _openDir(String path) async {
    final api = _api;
    if (api == null) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _path = path;
      _dir = null;
      _dirErr = null;
      _dirLoading = true;
      _mkdirOpen = false;
      _mkdirErr = null;
      _pickErr = null;
    });
    try {
      final d = await api.browse(path);
      if (!mounted || _path != path) return;
      setState(() {
        _dir = d;
        _dirLoading = false;
      });
    } catch (e) {
      if (!mounted || _path != path) return;
      setState(() {
        _dirErr = _errText(e);
        _dirLoading = false;
      });
    }
  }

  void _back() {
    FocusScope.of(context).unfocus();
    final chain = (_dir?['ancestors'] as List?) ?? const [];
    if (chain.length >= 2) {
      final parent = (chain[chain.length - 2] as Map)['path'];
      if (parent != null && parent.toString().isNotEmpty) {
        _openDir(parent.toString());
        return;
      }
    }
    setState(() {
      _path = null;
      _dir = null;
      _dirErr = null;
      _dirLoading = false;
      _mkdirOpen = false;
      _mkdirErr = null;
      _pickErr = null;
    });
    if (_roots == null && _rootsErr == null) _loadRoots();
  }

  Future<void> _chooseHere() async {
    if (_busy) return;
    final here = (_dir?['path'] ?? _path ?? '').toString();
    if (here.isEmpty) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _pickErr = null;
    });
    final ws = await widget.state.registerWorkspace(here);
    if (!mounted) return;
    if (ws == null) {
      setState(() {
        _busy = false;
        _pickErr = widget.state.lastError ?? '登记失败';
      });
      return;
    }
    Navigator.of(context).pop(ws);
  }

  Future<void> _makeFolder() async {
    if (_mkdirBusy || _busy) return;
    final api = _api;
    final here = (_dir?['path'] ?? _path ?? '').toString();
    final name = _mkdirCtl.text.trim();
    if (api == null || here.isEmpty) return;
    if (name.isEmpty) {
      setState(() => _mkdirErr = '请输入名称');
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      _mkdirBusy = true;
      _mkdirErr = null;
    });
    try {
      final made = await api.makeDirectory(here, name);
      if (!mounted) return;
      final created = (made['path'] ?? '').toString();
      _mkdirCtl.clear();
      setState(() {
        _mkdirBusy = false;
        _mkdirOpen = false;
      });
      await _openDir(created.isNotEmpty ? created : here);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _mkdirBusy = false;
        _mkdirErr = _errText(e);
      });
    }
  }

  static String _dirName(String p) {
    final parts = p.split(RegExp(r'[\\/]')).where((e) => e.isNotEmpty).toList();
    return parts.isEmpty ? p : parts.last;
  }

  @override
  Widget build(BuildContext context) {
    final sub = Theme.of(context).colorScheme.onSurfaceVariant;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 14, 4),
          child: Row(
            children: [
              if (_path != null)
                IconButton(
                  key: const ValueKey('folder-picker-back'),
                  tooltip: '返回上一级',
                  icon: const Icon(Icons.arrow_back, size: 20),
                  onPressed: _busy || _mkdirBusy ? null : _back,
                )
              else
                const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      '选择工作区文件夹',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _path ?? '',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11.5, color: sub),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        Flexible(child: _body(context)),
      ],
    );
  }

  Widget _body(BuildContext context) {
    final sub = Theme.of(context).colorScheme.onSurfaceVariant;
    final danger = Theme.of(context).colorScheme.error;
    if (_path == null) {
      if (_rootsLoading) {
        return const Padding(
          padding: EdgeInsets.all(24),
          child: Text('正在读取…', style: TextStyle(fontSize: 13)),
        );
      }
      if (_rootsErr != null) {
        return Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('加载失败', style: TextStyle(fontSize: 13)),
              const SizedBox(height: 8),
              TextButton(
                key: const ValueKey('folder-picker-retry'),
                onPressed: _loadRoots,
                child: const Text('重试'),
              ),
            ],
          ),
        );
      }
      final roots = _roots ?? const <String, dynamic>{};
      final home = (roots['home'] ?? '').toString();
      final recent = ((roots['recent'] as List?) ?? const [])
          .map((e) => e.toString())
          .where((e) => e.isNotEmpty)
          .toList();
      final drives = ((roots['drives'] as List?) ?? const [])
          .map((e) => e.toString())
          .where((e) => e.isNotEmpty)
          .toList();
      return ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.only(bottom: 12),
        children: [
          if (home.isNotEmpty)
            ListTile(
              key: const ValueKey('folder-root-home'),
              dense: true,
              leading: const Icon(Icons.home_outlined, size: 20),
              title: const Text('主目录', style: TextStyle(fontSize: 14)),
              subtitle: Text(
                home,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11),
              ),
              trailing: Text('常用', style: TextStyle(fontSize: 11, color: sub)),
              onTap: () => _openDir(home),
            ),
          for (final p in recent)
            ListTile(
              dense: true,
              leading: const Icon(Icons.history, size: 20),
              title: Text(
                _dirName(p),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 14),
              ),
              subtitle: Text(
                p,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11),
              ),
              trailing: Text(
                '最近用过',
                style: TextStyle(fontSize: 11, color: sub),
              ),
              onTap: () => _openDir(p),
            ),
          for (final p in drives)
            ListTile(
              dense: true,
              leading: const Icon(Icons.sd_storage_outlined, size: 20),
              title: Text(p, style: const TextStyle(fontSize: 14)),
              trailing: Text('磁盘', style: TextStyle(fontSize: 11, color: sub)),
              onTap: () => _openDir(p),
            ),
        ],
      );
    }
    if (_dirLoading) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Text('正在读取…', style: TextStyle(fontSize: 13)),
      );
    }
    if (_dirErr != null) {
      return Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('加载失败', style: TextStyle(fontSize: 13)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                TextButton(
                  key: const ValueKey('folder-picker-retry'),
                  onPressed: () => _openDir(_path!),
                  child: const Text('重试'),
                ),
                TextButton(
                  onPressed: _busy ? null : _back,
                  child: const Text('返回上一级'),
                ),
              ],
            ),
          ],
        ),
      );
    }
    final dirs = ((_dir?['dirs'] as List?) ?? const [])
        .whereType<Map>()
        .toList();
    final here = (_dir?['path'] ?? _path ?? '').toString();
    final truncated = _dir?['truncated'] == true;
    final total = (_dir?['total'] as num?)?.toInt() ?? dirs.length;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
          child: Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  key: const ValueKey('folder-picker-choose'),
                  onPressed: _busy || _mkdirBusy || here.isEmpty
                      ? null
                      : _chooseHere,
                  icon: Icon(
                    _busy ? Icons.hourglass_top : Icons.check_circle_outline,
                    size: 18,
                  ),
                  label: Text(
                    _busy ? '正在登记…' : '就选这个文件夹',
                    style: const TextStyle(fontSize: 13.5),
                  ),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(38),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                key: const ValueKey('folder-picker-mkdir'),
                onPressed: _busy || _mkdirBusy
                    ? null
                    : () => setState(() {
                        _mkdirOpen = !_mkdirOpen;
                        _mkdirErr = null;
                      }),
                icon: const Icon(Icons.create_new_folder_outlined, size: 18),
                label: const Text('新建', style: TextStyle(fontSize: 13.5)),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 38),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
              ),
            ],
          ),
        ),
        if (_pickErr != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                _pickErr!,
                style: TextStyle(fontSize: 12, color: danger),
              ),
            ),
          ),
        if (_mkdirOpen)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        key: const ValueKey('folder-picker-mkdir-name'),
                        controller: _mkdirCtl,
                        autofocus: true,
                        enabled: !_mkdirBusy,
                        textInputAction: TextInputAction.done,
                        onSubmitted: (_) => _makeFolder(),
                        style: const TextStyle(fontSize: 14),
                        decoration: const InputDecoration(
                          isDense: true,
                          hintText: '文件夹名',
                          border: OutlineInputBorder(),
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 10,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton(
                      key: const ValueKey('folder-picker-mkdir-ok'),
                      onPressed: _mkdirBusy ? null : _makeFolder,
                      child: Text(
                        _mkdirBusy ? '创建中…' : '创建',
                        style: const TextStyle(fontSize: 13),
                      ),
                    ),
                  ],
                ),
                if (_mkdirErr != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      _mkdirErr!,
                      style: TextStyle(fontSize: 12, color: danger),
                    ),
                  ),
              ],
            ),
          ),
        Flexible(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.only(bottom: 12),
            children: [
              if (dirs.isEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
                  child: Text(
                    '空文件夹',
                    style: TextStyle(fontSize: 12.5, color: sub),
                  ),
                ),
              for (final d in dirs)
                ListTile(
                  dense: true,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                  leading: const Icon(Icons.folder_outlined, size: 20),
                  title: Text(
                    (d['name'] ?? '').toString(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 14),
                  ),
                  trailing: const Icon(Icons.chevron_right, size: 18),
                  onTap: _busy || _mkdirBusy
                      ? null
                      : () => _openDir((d['path'] ?? '').toString()),
                ),
              if (truncated)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
                  child: Text(
                    '共 $total 项',
                    style: TextStyle(fontSize: 11.5, color: sub),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
