import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/app_state.dart';
import 'home_shared.dart';

const String _scheduleTimeZone = 'Asia/Shanghai';

String _two(int n) => n.toString().padLeft(2, '0');

String _fmtWhen(String raw) {
  final d = DateTime.tryParse(raw)?.toLocal();
  if (d == null) return raw;
  final now = DateTime.now();
  final hm = '${_two(d.hour)}:${_two(d.minute)}';
  if (d.year == now.year && d.month == now.month && d.day == now.day) {
    return '今天 $hm';
  }
  return '${d.month}月${d.day}日 $hm';
}

String _fmtSpan(int seconds) {
  if (seconds % 86400 == 0) return '${seconds ~/ 86400} 天';
  if (seconds % 3600 == 0) return '${seconds ~/ 3600} 小时';
  return '${(seconds / 60).round()} 分钟';
}

String _scheduleSummary(Map<String, dynamic> item) {
  final kind = (item['kind'] ?? '').toString();
  final status = (item['status'] ?? '').toString();
  if (status == 'ended') return '已结束';
  final next = _fmtWhen((item['scheduledAt'] ?? '').toString());
  final suffix = status == 'paused' ? ' · 已暂停' : ' · 下次 $next';
  switch (kind) {
    case 'after':
      return '一次性提醒$suffix';
    case 'every':
      final s = (item['everySeconds'] as num?)?.toInt() ?? 0;
      return (s > 0 ? '每 ${_fmtSpan(s)}' : '循环提醒') + suffix;
    case 'daily':
      return '每天$suffix';
    case 'weekly':
      return '每周$suffix';
    case 'cron':
      return 'Cron 计划$suffix';
    case 'rrule':
      return '重复计划$suffix';
    default:
      return (status == 'active' ? '进行中' : '已暂停') +
          (status == 'active' ? ' · 下次 $next' : '');
  }
}

String? _scheduleError(Map<String, dynamic>? r) {
  if (r == null) return null;
  if (r['ok'] == false) {
    return (r['reason'] ?? r['error'] ?? '电脑没执行').toString();
  }
  final code = (r['code'] ?? '').toString();
  if (code.isEmpty) return null;
  switch (code) {
    case 'schedule_not_found':
      return '安排不存在';
    case 'schedule_conflict':
      return '安排已变更';
    default:
      return code;
  }
}

/// 「已安排」页：列出电脑上 DSH 的定时任务，支持新建、立即运行、暂停/恢复和删除。
class SchedulePage extends StatefulWidget {
  final AppState state;
  const SchedulePage({super.key, required this.state});

  @override
  State<SchedulePage> createState() => _SchedulePageState();
}

class _SchedulePageState extends State<SchedulePage> {
  List<Map<String, dynamic>> _items = const [];
  bool _loading = true;
  String? _err;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final api = widget.state.api;
    if (api == null) {
      setState(() {
        _loading = false;
        _err = '未连接';
      });
      return;
    }
    if (mounted) {
      setState(() {
        _loading = true;
        _err = null;
      });
    }
    try {
      final r = await api.scheduleList();
      final bad = _scheduleError(r);
      if (bad != null) throw DshException('SCHEDULE', bad);
      final raw = (r['items'] as List?) ?? const [];
      final items = raw
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
      if (!mounted) return;
      setState(() {
        _items = items;
        _loading = false;
        _err = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _err = e is DshException ? e.message : '$e';
      });
    }
  }

  Future<void> _add() async {
    final api = widget.state.api;
    if (api == null) return;
    final ok = await showModalBottomSheet<bool>(
      context: context,
      useRootNavigator: true,
      showDragHandle: true,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: 560),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => _ScheduleEditor(api: api),
    );
    if (ok == true && mounted) {
      showToast(context, '已新建安排');
      await _load();
    }
  }

  Future<void> _run(Map<String, dynamic> item) async {
    final api = widget.state.api;
    final id = (item['id'] ?? '').toString();
    if (api == null || id.isEmpty) return;
    try {
      final r = await api.scheduleRun(id);
      final bad = _scheduleError(r);
      if (bad != null) throw DshException('SCHEDULE', bad);
      if (mounted) showToast(context, '已触发');
      await _load();
    } catch (e) {
      if (mounted) {
        showToast(context, '运行失败');
      }
    }
  }

  Future<void> _togglePaused(Map<String, dynamic> item) async {
    final api = widget.state.api;
    final id = (item['id'] ?? '').toString();
    if (api == null || id.isEmpty) return;
    final active = item['status'] == 'active';
    try {
      final r = await api.scheduleEdit({
        'id': id,
        'action': 'update',
        'patch': {'active': !active},
      });
      final bad = _scheduleError(r);
      if (bad != null) throw DshException('SCHEDULE', bad);
      if (mounted) showToast(context, active ? '已暂停' : '已恢复');
      await _load();
    } catch (e) {
      if (mounted) {
        showToast(context, '修改失败');
      }
    }
  }

  Future<void> _delete(Map<String, dynamic> item) async {
    final api = widget.state.api;
    final id = (item['id'] ?? '').toString();
    if (api == null || id.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除这个安排？'),
        content: Text((item['title'] ?? '').toString()),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const ValueKey('schedule-delete-confirm'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      final r = await api.scheduleEdit({'id': id, 'action': 'delete'});
      final bad = _scheduleError(r);
      if (bad != null) throw DshException('SCHEDULE', bad);
      if (mounted) showToast(context, '已删除');
      await _load();
    } catch (e) {
      if (mounted) {
        showToast(context, '删除失败');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final secondary = dark ? const Color(0xFFA7AEBA) : const Color(0xFF667085);
    return Scaffold(
      appBar: AppBar(
        title: const Text('已安排'),
        actions: [
          IconButton(
            key: const ValueKey('schedule-add'),
            tooltip: '新建安排',
            onPressed: _add,
            icon: const Icon(Icons.add_rounded),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _load,
        child: _loading && _items.isEmpty
            ? const Center(child: CircularProgressIndicator())
            : _err != null && _items.isEmpty
            ? ListView(
                padding: const EdgeInsets.fromLTRB(24, 90, 24, 24),
                children: [
                  Icon(Icons.cloud_off_rounded, size: 42, color: secondary),
                  const SizedBox(height: 12),
                  Text(
                    '加载失败',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 13.5, color: secondary),
                  ),
                  const SizedBox(height: 14),
                  Center(
                    child: FilledButton(
                      key: const ValueKey('schedule-retry'),
                      onPressed: _load,
                      child: const Text('重试'),
                    ),
                  ),
                ],
              )
            : _items.isEmpty
            ? ListView(
                padding: const EdgeInsets.fromLTRB(24, 100, 24, 24),
                children: [
                  Icon(
                    Icons.event_available_outlined,
                    size: 42,
                    color: secondary,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    '暂无已安排',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 14, color: secondary),
                  ),
                  const SizedBox(height: 16),
                  Center(
                    child: FilledButton.icon(
                      key: const ValueKey('schedule-empty-add'),
                      onPressed: _add,
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: const Text('新建安排'),
                    ),
                  ),
                ],
              )
            : ListView.separated(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
                itemCount: _items.length,
                separatorBuilder: (_, _) => const SizedBox(height: 4),
                itemBuilder: (context, i) {
                  final item = _items[i];
                  final id = (item['id'] ?? '').toString();
                  final title = (item['title'] ?? '未命名安排').toString();
                  final prompt = (item['prompt'] ?? '').toString();
                  final status = (item['status'] ?? '').toString();
                  final active = status == 'active';
                  return Card(
                    key: ValueKey('schedule-item-$id'),
                    elevation: 0,
                    color: dark
                        ? const Color(0xFF1B1E25)
                        : const Color(0xFFF7F8FA),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Icon(
                              active
                                  ? Icons.schedule_rounded
                                  : Icons.pause_circle_outline_rounded,
                              size: 20,
                              color: active
                                  ? const Color(0xFF4D6BFE)
                                  : secondary,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 14.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  _scheduleSummary(item),
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: active
                                        ? const Color(0xFF4D6BFE)
                                        : secondary,
                                  ),
                                ),
                                if (prompt.trim().isNotEmpty) ...[
                                  const SizedBox(height: 4),
                                  Text(
                                    prompt.trim().replaceAll('\n', ' '),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      height: 1.35,
                                      color: secondary,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          PopupMenuButton<String>(
                            key: ValueKey('schedule-menu-$id'),
                            tooltip: '更多操作',
                            onSelected: (v) {
                              if (v == 'run') _run(item);
                              if (v == 'toggle') _togglePaused(item);
                              if (v == 'delete') _delete(item);
                            },
                            itemBuilder: (_) => [
                              const PopupMenuItem(
                                value: 'run',
                                child: Text('立即运行'),
                              ),
                              if (status != 'ended')
                                PopupMenuItem(
                                  value: 'toggle',
                                  child: Text(active ? '暂停' : '恢复'),
                                ),
                              const PopupMenuItem(
                                value: 'delete',
                                child: Text('删除'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
      ),
    );
  }
}

class _ScheduleEditor extends StatefulWidget {
  final DshApi api;
  const _ScheduleEditor({required this.api});

  @override
  State<_ScheduleEditor> createState() => _ScheduleEditorState();
}

class _ScheduleEditorState extends State<_ScheduleEditor> {
  final _title = TextEditingController();
  final _prompt = TextEditingController();
  final _minutes = TextEditingController(text: '10');
  String _kind = 'after';
  TimeOfDay _time = const TimeOfDay(hour: 9, minute: 0);
  bool _saving = false;
  String? _err;

  @override
  void dispose() {
    _title.dispose();
    _prompt.dispose();
    _minutes.dispose();
    super.dispose();
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(context: context, initialTime: _time);
    if (picked != null && mounted) setState(() => _time = picked);
  }

  Map<String, dynamic>? _timing() {
    if (_kind == 'daily') {
      return {
        'kind': 'daily',
        'daily': {
          'time': '${_two(_time.hour)}:${_two(_time.minute)}:00',
          'time_zone': _scheduleTimeZone,
        },
      };
    }
    final n = int.tryParse(_minutes.text.trim());
    if (n == null || n <= 0) {
      setState(() => _err = '请输入分钟数');
      return null;
    }
    if (_kind == 'after') {
      return {'kind': 'after', 'after_seconds': n * 60};
    }
    return {'kind': 'every', 'every_seconds': n * 60};
  }

  Future<void> _submit() async {
    if (_saving) return;
    final title = _title.text.trim();
    final prompt = _prompt.text.trim();
    if (title.isEmpty) {
      setState(() => _err = '请输入任务名称');
      return;
    }
    if (prompt.isEmpty) {
      setState(() => _err = '请输入要做的事');
      return;
    }
    final timing = _timing();
    if (timing == null) return;
    setState(() {
      _saving = true;
      _err = null;
    });
    try {
      final r = await widget.api.scheduleCreate({
        'title': title,
        'prompt': prompt,
        'timing': timing,
      });
      final bad = _scheduleError(r);
      if (bad != null) throw DshException('SCHEDULE', bad);
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _err = e is DshException ? e.message : '$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          20,
          2,
          20,
          20 + MediaQuery.of(context).viewInsets.bottom,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                '新建安排',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('schedule-title'),
                controller: _title,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(labelText: '任务名称'),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const ValueKey('schedule-prompt'),
                controller: _prompt,
                minLines: 2,
                maxLines: 4,
                decoration: const InputDecoration(labelText: '要做的事'),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 8,
                children: [
                  ChoiceChip(
                    key: const ValueKey('schedule-kind-after'),
                    label: const Text('稍后一次'),
                    selected: _kind == 'after',
                    onSelected: (_) => setState(() => _kind = 'after'),
                  ),
                  ChoiceChip(
                    key: const ValueKey('schedule-kind-every'),
                    label: const Text('每隔一会'),
                    selected: _kind == 'every',
                    onSelected: (_) => setState(() => _kind = 'every'),
                  ),
                  ChoiceChip(
                    key: const ValueKey('schedule-kind-daily'),
                    label: const Text('每天'),
                    selected: _kind == 'daily',
                    onSelected: (_) => setState(() => _kind = 'daily'),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (_kind == 'daily')
                Row(
                  children: [
                    const Text('每天触发时间', style: TextStyle(fontSize: 13.5)),
                    const Spacer(),
                    OutlinedButton.icon(
                      key: const ValueKey('schedule-pick-time'),
                      onPressed: _pickTime,
                      icon: const Icon(Icons.access_time_rounded, size: 17),
                      label: Text('${_two(_time.hour)}:${_two(_time.minute)}'),
                    ),
                  ],
                )
              else
                TextField(
                  key: const ValueKey('schedule-minutes'),
                  controller: _minutes,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: _kind == 'after' ? '多少分钟后' : '每隔多少分钟',
                    suffixText: '分钟',
                  ),
                ),
              if (_err != null) ...[
                const SizedBox(height: 10),
                Text(
                  _err!,
                  style: const TextStyle(
                    color: Color(0xFFC0392B),
                    fontSize: 12.5,
                  ),
                ),
              ],
              const SizedBox(height: 14),
              FilledButton(
                key: const ValueKey('schedule-submit'),
                onPressed: _saving ? null : _submit,
                child: _saving
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('创建'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
