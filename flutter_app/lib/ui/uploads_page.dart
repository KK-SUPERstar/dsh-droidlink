import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../main.dart';

/// 已上传文件：汇总当前会话历史里的附件条目。
class UploadsPage extends StatefulWidget {
  const UploadsPage({super.key});

  @override
  State<UploadsPage> createState() => _UploadsPageState();
}

class _UploadsPageState extends State<UploadsPage> {
  List<_Upload> _items = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  void _load() {
    final state = AppScope.of(context);
    final out = <_Upload>[];
    final seen = <String>{};
    for (final e in state.snap.history) {
      final atts = e['attachments'];
      if (atts is! List) continue;
      for (final a in atts) {
        if (a is! Map) continue;
        final name = (a['name'] ?? '').toString();
        if (name.isEmpty) continue;
        final id = (a['id'] ?? '').toString();
        if (!seen.add('$id|$name')) continue;
        final mediaType = (a['mediaType'] ?? a['mimeType'] ?? a['mime'] ?? '')
            .toString();
        final ext = name.contains('.') ? name.split('.').last : '';
        final type = mediaType.isNotEmpty
            ? (mediaType.split('/').last)
            : ext;
        final bytes = (a['bytes'] ?? a['size']) as num?;
        out.add(
          _Upload(
            name: name,
            kind: (a['kind'] ?? '').toString(),
            type: type,
            size: bytes?.toInt(),
          ),
        );
      }
    }
    if (!mounted) return;
    setState(() {
      _items = out.reversed.toList(growable: false);
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Scaffold(
      appBar: AppBar(
        title: const Text('已上传文件'),
        actions: [
          IconButton(
            tooltip: '刷新',
            onPressed: _load,
            icon: const Icon(Icons.refresh_rounded, size: 20),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
          : _items.isEmpty
          ? const Center(
              child: Text(
                '暂无文件',
                style: TextStyle(fontSize: 13.5, color: Color(0xFF9A9A9A)),
              ),
            )
          : ListView.separated(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
              itemCount: _items.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (context, i) {
                final u = _items[i];
                final meta = [
                  if (u.type.isNotEmpty) u.type,
                  if (u.size != null && u.size! > 0) _humanSize(u.size!),
                ].join(' · ');
                return ListTile(
                  leading: Icon(
                    _iconFor(u),
                    size: 20,
                    color: dark ? Colors.white70 : const Color(0xFF4B5563),
                  ),
                  title: Text(
                    u.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: meta.isEmpty
                      ? null
                      : Text(
                          meta,
                          style: const TextStyle(fontSize: 11.5),
                        ),
                  onTap: () => _copy(context, u),
                );
              },
            ),
    );
  }

  IconData _iconFor(_Upload u) {
    final t = u.type.toLowerCase();
    if (u.kind == 'image' ||
        t == 'png' ||
        t == 'jpg' ||
        t == 'jpeg' ||
        t == 'gif' ||
        t == 'webp' ||
        t == 'svg') {
      return Icons.image_rounded;
    }
    if (t == 'pdf') return Icons.picture_as_pdf_rounded;
    if ([
      'txt',
      'md',
      'json',
      'log',
      'csv',
      'yaml',
      'yml',
      'js',
      'ts',
      'py',
      'java',
      'c',
      'cpp',
      'go',
      'rs',
      'sh',
    ].contains(t)) {
      return Icons.description_rounded;
    }
    if (t == 'doc' ||
        t == 'docx' ||
        t == 'xls' ||
        t == 'xlsx' ||
        t == 'ppt' ||
        t == 'pptx' ||
        t == 'word' ||
        t == 'excel' ||
        t == 'powerpoint') {
      return Icons.table_chart_rounded;
    }
    if (t == 'zip' ||
        t == 'rar' ||
        t == '7z' ||
        t == 'tar' ||
        t == 'gz') {
      return Icons.folder_zip_rounded;
    }
    return Icons.insert_drive_file_rounded;
  }

  String _humanSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }

  Future<void> _copy(BuildContext context, _Upload u) async {
    await Clipboard.setData(ClipboardData(text: u.name));
    if (!context.mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text('已复制 ${u.name}'),
        duration: const Duration(milliseconds: 900),
      ),
    );
  }
}

class _Upload {
  final String name;
  final String kind;
  final String type;
  final int? size;

  const _Upload({
    required this.name,
    required this.kind,
    required this.type,
    this.size,
  });
}