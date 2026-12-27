import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/app_state.dart';
import '../core/labels.dart';
import '../core/model_usage.dart';
import '../main.dart';

/// 设置。「通用」放对话与外观；「账号与数据」补齐电脑、会话、模型上下文、权限、
/// 手机用量、版本与连接诊断，所有数字和状态都来自当前连接的真实状态。
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  Future<Map<String, dynamic>>? _versionFuture;
  bool _refreshing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _versionFuture = AppScope.of(context).api?.version();
      _refreshAll(silentToast: true, initial: true);
    });
  }

  Future<void> _refreshAll({
    bool silentToast = true,
    bool initial = false,
  }) async {
    if (_refreshing) return;
    final state = AppScope.of(context);
    setState(() {
      _refreshing = true;
      _versionFuture = state.api?.version();
    });
    try {
      await state.refresh(silent: true);
      await Future.wait([
        state.loadTurns(force: true),
        state.loadPermissions(),
        if (state.navWorkspaces.isEmpty) state.loadAllSessions(),
        state.loadModelUsage(force: !initial),
        state.measureLatency(notify: false),
      ]);
    } catch (_) {
      // refresh 内部已经把错误写进 lastError，这里只负责收尾按钮状态。
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
    if (!silentToast && mounted) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(state.lastError ?? '已刷新'),
          duration: const Duration(seconds: 2),
        ),
      );
    }
    if (initial && !state.sessionsLoaded) {
      // 首次进入且本地缓存也为空时才拉一次完整会话列表（审计 P1：原来每次进设置页都重复拉）。
      await state.loadAllSessions();
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('设置'),
          bottom: const TabBar(
            tabs: [
              Tab(text: '通用'),
              Tab(text: '账号与数据'),
            ],
            labelStyle: TextStyle(fontSize: 13.5),
          ),
        ),
        body: TabBarView(
          children: [
            ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
              children: [
                _Card(
                  children: [
                    _SectionTitle('对话'),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      value: state.pureChat,
                      onChanged: (v) => state.setPureChat(v),
                      title: const Text(
                        '纯 Chat 模式',
                        style: TextStyle(fontSize: 14.5),
                      ),
                    ),
                    SwitchListTile(
                      key: const ValueKey('notify-done-switch'),
                      contentPadding: EdgeInsets.zero,
                      value: state.notifyOnDone,
                      onChanged: (v) => state.setNotifyOnDone(v),
                      title: const Text(
                        '任务输出完成推送',
                        style: TextStyle(fontSize: 14.5),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                _Card(
                  children: [
                    _SectionTitle('外观'),
                    RadioListTile<ThemeMode>(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      value: ThemeMode.system,
                      groupValue: state.themeMode,
                      onChanged: (v) => state.setThemeMode(v!),
                      title: const Text(
                        '跟随系统',
                        style: TextStyle(fontSize: 14.5),
                      ),
                    ),
                    RadioListTile<ThemeMode>(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      value: ThemeMode.light,
                      groupValue: state.themeMode,
                      onChanged: (v) => state.setThemeMode(v!),
                      title: const Text('浅色', style: TextStyle(fontSize: 14.5)),
                    ),
                    RadioListTile<ThemeMode>(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      value: ThemeMode.dark,
                      groupValue: state.themeMode,
                      onChanged: (v) => state.setThemeMode(v!),
                      title: const Text('深色', style: TextStyle(fontSize: 14.5)),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                _buildModelUsageCard(state),
                const SizedBox(height: 18),
                const Center(
                  child: Text(
                    'DSH 遥控 · v$kAppVersion ($kAppBuild)',
                    style: TextStyle(fontSize: 11.5, color: Color(0xFFAFAFAF)),
                  ),
                ),
              ],
            ),
            RefreshIndicator(
              onRefresh: () => _refreshAll(silentToast: true),
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
                children: [
                  _buildComputerCard(context, state),
                  const SizedBox(height: 12),
                  _buildSessionCard(context, state),
                  const SizedBox(height: 12),
                  _buildModelCard(state),
                  const SizedBox(height: 12),
                  _buildPermCard(context, state),
                  const SizedBox(height: 12),
                  _buildUsageCard(state),
                  const SizedBox(height: 12),
                  _buildVersionCard(context, state),
                  const SizedBox(height: 12),
                  _buildDataCard(context, state),
                  const SizedBox(height: 16),
                  Center(
                    child: Text(
                      'DSH 遥控 · Flutter 客户端 v$kAppVersion',
                      style: const TextStyle(
                        fontSize: 11.5,
                        color: Color(0xFFAFAFAF),
                      ),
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

  Widget _buildComputerCard(BuildContext context, AppState state) {
    final linkColor = switch (state.link) {
      LinkState.open => const Color(0xFF22C55E),
      LinkState.connecting || LinkState.reconnecting => const Color(0xFFF59E0B),
      LinkState.error || LinkState.offline => const Color(0xFFE5484D),
    };
    final last = state.lastEventAt;
    final lastText = last == null ? null : _clock(last);
    return _Card(
      children: [
        _SectionTitle('这台电脑'),
        _KV('名称', state.account?.machine ?? '未命名'),
        _KV(
          '地址',
          state.account?.baseUrl ?? '-',
          onTap: () => _copy(context, state.account?.baseUrl ?? '', '已复制电脑地址'),
        ),
        _KV(
          '设备',
          _shortId(state.account?.deviceId),
          onTap: () =>
              _copy(context, state.account?.deviceId ?? '', '已复制完整设备号'),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: Row(
            children: [
              const SizedBox(
                width: 84,
                child: Text(
                  '连接',
                  style: TextStyle(fontSize: 13, color: Color(0xFF8C8C8C)),
                ),
              ),
              Expanded(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: linkColor,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      _linkLabel(state.link),
                      style: const TextStyle(fontSize: 13.5),
                    ),
                    if (lastText != null)
                      Text(
                        ' · $lastText',
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: Color(0xFF9A9A9A),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        _KV(
          '端到端延迟',
          state.latencyMs == null
              ? '测量中…'
              : '${state.latencyMs} ms · ${_latencyLabel(state.latencyMs!)}',
          onTap: () {
            state.measureLatency();
            _copy(
              context,
              state.latencyMs == null ? '' : '${state.latencyMs} ms',
              '已重新测量',
            );
          },
        ),
        if (state.account?.keyFp != null && state.account!.keyFp!.isNotEmpty)
          _KV(
            '密钥指纹',
            state.account!.keyFp!,
            onTap: () => _copy(context, state.account!.keyFp!, '已复制密钥指纹'),
          ),
      ],
    );
  }

  Widget _buildSessionCard(BuildContext context, AppState state) {
    final snap = state.snap;
    final sid = snap.boundSessionId;
    String title = snap.boundSession?.title ?? '';
    String? wsName;
    for (final s in state.allSessions) {
      if (s['id']?.toString() == sid) {
        if ((s['title'] ?? '').toString().isNotEmpty)
          title = s['title'].toString();
        final wid = (s['workspaceId'] ?? '').toString();
        for (final w in state.navWorkspaces) {
          if ((w['id'] ?? '').toString() == wid) {
            wsName = (w['title'] ?? w['name'])?.toString();
          }
        }
        if ((wsName == null || wsName.isEmpty) && s['workspace'] != null) {
          wsName = s['workspace'].toString();
        }
        break;
      }
    }
    final runningText = snap.running ? '正在运行' : '空闲';
    final permName = _permName(state);
    return _Card(
      children: [
        _SectionTitle('当前会话'),
        _KV('会话', title.isEmpty ? (sid == null ? '无' : '未命名会话') : title),
        _KV('工作区', wsName == null || wsName.isEmpty ? '-' : wsName),
        _KV(
          '运行状态',
          '$runningText${snap.queued.isNotEmpty ? ' · 排队 ${snap.queued.length}' : ''}',
        ),
        if (state.todoTotal > 0)
          _KV('待办清单', '${state.todoDone}/${state.todoTotal}'),
        if (state.pending.isNotEmpty)
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => Navigator.of(context).pop(),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      '等待处理',
                      style: TextStyle(fontSize: 13, color: Color(0xFF4D6BFE)),
                    ),
                  ),
                  Text(
                    '${state.pending.length} 项 ›',
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: Color(0xFF4D6BFE),
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (permName.isNotEmpty) _KV('权限档位', permName),
      ],
    );
  }

  Widget _buildModelCard(AppState state) {
    final cur = state.models.current;
    return _Card(
      children: [
        Row(
          children: [
            const Expanded(child: _SectionTitle('模型与上下文')),
            IconButton(
              tooltip: '刷新模型与上下文',
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              onPressed: _refreshing
                  ? null
                  : () => _refreshAll(silentToast: false),
              icon: Icon(
                Icons.refresh,
                size: 18,
                color: _refreshing
                    ? const Color(0xFF4D6BFE)
                    : const Color(0xFF8C8C8C),
              ),
            ),
          ],
        ),
        _KV(
          '当前模型',
          cur == null
              ? (_refreshing ? '正在读取…' : '未获取到')
              : '${state.models.groupNameOf(cur.provider)} · ${cur.model}',
        ),
        if (cur?.reasoningEffort != null) _KV('思考强度', cur!.reasoningEffort!),
        if (state.models.context != null) ...[
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                '上下文用量',
                style: TextStyle(fontSize: 13, color: Color(0xFF8C8C8C)),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  '${state.models.context!.used} / ${state.models.context!.window} tokens（${state.models.context!.percent}%）',
                  textAlign: TextAlign.right,
                  style: const TextStyle(fontSize: 12.5),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: state.models.context!.percent / 100,
              minHeight: 6,
            ),
          ),
        ] else
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text(
              '暂无数据',
              style: TextStyle(fontSize: 12, color: Color(0xFF9A9A9A)),
            ),
          ),
      ],
    );
  }

  Widget _buildPermCard(BuildContext context, AppState state) {
    final name = _permName(state);
    return _Card(
      children: [
        _SectionTitle('会话权限'),
        ListTile(
          key: const ValueKey('settings-perm-tile'),
          contentPadding: EdgeInsets.zero,
          dense: true,
          visualDensity: VisualDensity.compact,
          leading: Icon(
            permIsDanger(state) ? Icons.shield : Icons.shield_outlined,
            size: 20,
            color: permIsDanger(state)
                ? const Color(0xFFE5484D)
                : const Color(0xFF4D6BFE),
          ),
          title: Text(
            name.isEmpty ? '权限档位未获取' : name,
            style: const TextStyle(fontSize: 14),
          ),
          subtitle: state.permReadOnly
              ? const Text(
                  '只读',
                  style: TextStyle(fontSize: 11.5, color: Color(0xFF9C7A28)),
                )
              : null,
          trailing: Icon(
            state.permReadOnly ? Icons.lock_outline : Icons.chevron_right,
            size: state.permReadOnly ? 16 : 18,
            color: const Color(0xFF9A9A9A),
          ),
          onTap: () => _showPermPicker(context, state),
        ),
      ],
    );
  }

  static bool permIsDanger(AppState state) =>
      state.permCurrent == 'danger-full-access' ||
      state.permCurrent.contains('full');

  String _permName(AppState state) {
    if (!state.permAvailable) return '';
    for (final o in state.permOptions) {
      if ((o['value'] ?? '').toString() == state.permCurrent) {
        return permissionLabel((o['name'] ?? o['value'] ?? '').toString());
      }
    }
    return permissionLabel(state.permCurrent);
  }

  Future<void> _showPermPicker(BuildContext context, AppState state) async {
    if (state.permOptions.isEmpty) {
      await state.loadPermissions();
      if (!context.mounted) return;
    }
    final opts = state.permOptions;
    if (opts.isEmpty) {
      // 没有档位就不弹一个空框把页面压暗（用户报过「这个页面打不开」）。
      const msg = '无法读取权限档位';
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(msg), duration: const Duration(seconds: 3)),
      );
      return;
    }
    final readOnly = state.permReadOnly;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(ctx).size.height * 0.65,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 6),
                child: Row(
                  children: [
                    const Expanded(
                      child: Text(
                        '执行权限',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (readOnly)
                      const Row(
                        children: [
                          Icon(
                            Icons.lock_outline,
                            size: 13,
                            color: Color(0xFF9C7A28),
                          ),
                          SizedBox(width: 3),
                          Text(
                            '只读',
                            style: TextStyle(
                              fontSize: 11.5,
                              color: Color(0xFF9C7A28),
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final o in opts)
                      ListTile(
                        enabled: !readOnly,
                        key: ValueKey('perm-option-${o['value']}'),
                        leading: Icon(
                          (o['value'] ?? '').toString() == state.permCurrent
                              ? Icons.radio_button_checked
                              : Icons.radio_button_unchecked,
                          size: 20,
                          color:
                              (o['value'] ?? '').toString() == state.permCurrent
                              ? const Color(0xFF4D6BFE)
                              : null,
                        ),
                        title: Text(
                          permissionLabel(
                            (o['name'] ?? o['value'] ?? '').toString(),
                          ),
                          style: const TextStyle(fontSize: 14),
                        ),
                        subtitle: o['dangerous'] == true
                            ? const Text(
                                '慎用',
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: Color(0xFFE5484D),
                                ),
                              )
                            : null,
                        onTap: readOnly
                            ? null
                            : () async {
                                final messenger = ScaffoldMessenger.maybeOf(
                                  ctx,
                                );
                                Navigator.of(ctx).pop();
                                final err = await state.setPermission(
                                  (o['value'] ?? '').toString(),
                                );
                                if (err != null) {
                                  messenger?.showSnackBar(
                                    SnackBar(
                                      content: Text('切换失败'),
                                      duration: const Duration(seconds: 3),
                                    ),
                                  );
                                }
                              },
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  List<ModelUsageRow> _usageDisplayRows(
    AppState state,
    ModelUsageReport report,
  ) {
    final rows = [...report.models];
    final seen = rows.map((r) => '${r.provider}\u0000${r.model}').toSet();
    for (final g in state.models.groups) {
      for (final m in g.models) {
        final k = '${g.id}\u0000${m.id}';
        if (!seen.contains(k)) {
          rows.add(ModelUsageRow.zero(g.id, m.id));
          seen.add(k);
        }
      }
    }
    return rows;
  }

  Widget _buildModelUsageCard(AppState state) {
    final report = state.modelUsage;
    final rows = report == null
        ? const <ModelUsageRow>[]
        : _usageDisplayRows(state, report);
    final cur = state.models.current;
    return _Card(
      children: [
        Row(
          children: [
            const Expanded(child: _SectionTitle('各模型用量')),
            IconButton(
              key: const ValueKey('model-usage-refresh'),
              tooltip: '刷新模型用量',
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              onPressed: state.modelUsageLoading
                  ? null
                  : () => state.loadModelUsage(force: true),
              icon: Icon(
                Icons.refresh,
                size: 18,
                color: state.modelUsageLoading
                    ? const Color(0xFF4D6BFE)
                    : const Color(0xFF8C8C8C),
              ),
            ),
          ],
        ),
        if (report == null && state.modelUsageError != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '加载失败',
                    style: const TextStyle(
                      fontSize: 12,
                      color: Color(0xFFC0392B),
                    ),
                  ),
                ),
                TextButton(
                  key: const ValueKey('model-usage-retry'),
                  onPressed: state.modelUsageLoading
                      ? null
                      : () => state.loadModelUsage(force: true),
                  child: const Text('重试'),
                ),
              ],
            ),
          )
        else if (report == null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text(
              state.modelUsageLoading ? '统计中…' : '暂无数据',
              style: const TextStyle(fontSize: 12, color: Color(0xFF8C8C8C)),
            ),
          )
        else ...[
          _KV(
            '合计',
            '${formatUsageTokens(report.totalTokens)} tok · ${report.totalCalls} 次调用',
          ),
          _KV(
            '统计范围',
            '${report.scannedSessions} 个会话'
                '${report.failedSessions > 0 ? ' · ${report.failedSessions} 个读取失败' : ''}',
          ),
          if (state.modelUsageError != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                '刷新失败',
                style: const TextStyle(
                  fontSize: 11.5,
                  color: Color(0xFFC0392B),
                ),
              ),
            ),
          const SizedBox(height: 4),
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) const Divider(height: 14, thickness: 0.6),
            _ModelUsageRowView(
              row: rows[i],
              totalTokens: report.totalTokens,
              title:
                  state.models.modelOf(rows[i].provider, rows[i].model)?.name ??
                  rows[i].model,
              providerName: state.models.groupNameOf(rows[i].provider),
              isCurrent:
                  cur != null &&
                  cur.provider == rows[i].provider &&
                  cur.model == rows[i].model,
            ),
          ],
          if (rows.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 4),
              child: Text(
                '暂无数据',
                style: TextStyle(fontSize: 12, color: Color(0xFF9A9A9A)),
              ),
            ),
        ],
      ],
    );
  }

  Widget _buildUsageCard(AppState state) {
    return _Card(
      children: [
        _SectionTitle('这台手机用掉的量'),
        _KV(
          '今天',
          '${state.usage.todayMessages} 条 · ${state.usage.todayChars} 字',
        ),
        _KV(
          '累计',
          '${state.usage.totalMessages} 条 · ${state.usage.totalChars} 字',
        ),
        if (state.usage.firstSeen != null)
          _KV('从', _date(state.usage.firstSeen!)),
        const SizedBox(height: 4),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            onPressed: () => state.clearUsage(),
            child: const Text('清零统计', style: TextStyle(fontSize: 12.5)),
          ),
        ),
      ],
    );
  }

  Widget _buildVersionCard(BuildContext context, AppState state) {
    final last = state.lastEventAt;
    return _Card(
      children: [
        _SectionTitle('版本与连接'),
        const _KV('手机客户端', 'v$kAppVersion（构建 $kAppBuild）'),
        FutureBuilder<Map<String, dynamic>>(
          future: _versionFuture,
          builder: (context, snap) {
            if (snap.hasData) {
              final v = (snap.data!['dshVersion'] ?? 'unknown').toString();
              final b = (snap.data!['build'] ?? '').toString();
              final shortB = b.isNotEmpty && b != 'unknown'
                  ? (b.length > 10 ? b.substring(0, 10) : b)
                  : null;
              return _KV('电脑端 DSH', 'v$v${shortB != null ? ' · $shortB' : ''}');
            }
            return const _KV('电脑端 DSH', '查询中…');
          },
        ),
        if (last != null) _KV('最近事件', _clock(last)),
        _KV(
          '端到端延迟',
          state.latencyMs == null
              ? '测量中…'
              : '${state.latencyMs} ms · ${_latencyLabel(state.latencyMs!)}',
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: _refreshing
                  ? null
                  : () => _refreshAll(silentToast: false),
              icon: const Icon(Icons.sync, size: 16),
              label: Text(
                _refreshing ? '同步中…' : '刷新全部数据',
                style: const TextStyle(fontSize: 12.5),
              ),
            ),
            OutlinedButton.icon(
              onPressed: () async {
                final messenger = ScaffoldMessenger.maybeOf(context);
                await state.onAppResumed();
                await state.loadTurns(force: true);
                messenger?.showSnackBar(
                  SnackBar(
                    content: Text(_linkLabel(state.link)),
                    duration: const Duration(seconds: 2),
                  ),
                );
              },
              icon: const Icon(Icons.wifi_tethering, size: 16),
              label: const Text('重连与诊断', style: TextStyle(fontSize: 12.5)),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildDataCard(BuildContext context, AppState state) {
    return _Card(
      children: [
        _SectionTitle('数据'),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(
            Icons.link_off,
            size: 18,
            color: Color(0xFFE5484D),
          ),
          title: const Text('断开这台电脑', style: TextStyle(fontSize: 14.5)),
          onTap: () async {
            final ok = await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: const Text('断开这台电脑？'),
                content: const Text('本机凭据会被删除'),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('取消'),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('断开'),
                  ),
                ],
              ),
            );
            if (ok == true) {
              await state.unpair();
              if (context.mounted)
                Navigator.of(context).popUntil((r) => r.isFirst);
            }
          },
        ),
      ],
    );
  }

  void _copy(BuildContext context, String text, String tip) {
    if (text.isEmpty) return;
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(tip),
        duration: const Duration(milliseconds: 1200),
      ),
    );
  }

  static String _shortId(String? id) {
    if (id == null || id.isEmpty) return '-';
    return id.length <= 8 ? id : '${id.substring(0, 8)}…';
  }

  static String _clock(DateTime d) {
    String two(int v) => v.toString().padLeft(2, '0');
    final l = d.toLocal();
    return '${two(l.hour)}:${two(l.minute)}:${two(l.second)}';
  }

  static String _latencyLabel(int ms) {
    if (ms <= 60) return '很流畅';
    if (ms <= 150) return '流畅';
    if (ms <= 400) return '一般';
    if (ms <= 1000) return '偏慢';
    return '很慢';
  }

  static String _linkLabel(LinkState link) => switch (link) {
    LinkState.open => '已连接',
    LinkState.connecting => '连接中',
    LinkState.reconnecting => '重连中',
    LinkState.error => '连接出错',
    LinkState.offline => '离线',
  };

  static String _date(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

class _ModelUsageRowView extends StatelessWidget {
  final ModelUsageRow row;
  final int totalTokens;
  final String title;
  final String providerName;
  final bool isCurrent;

  const _ModelUsageRowView({
    required this.row,
    required this.totalTokens,
    required this.title,
    required this.providerName,
    required this.isCurrent,
  });

  @override
  Widget build(BuildContext context) {
    const grey = TextStyle(fontSize: 11.5, color: Color(0xFF8C8C8C));
    final share = totalTokens > 0
        ? (row.totalTokens / totalTokens).clamp(0.0, 1.0)
        : 0.0;
    return Padding(
      key: ValueKey('model-usage-row-${row.provider}/${row.model}'),
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (isCurrent)
                      Container(
                        margin: const EdgeInsets.only(left: 6),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0x1F4D6BFE),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: const Text(
                          '当前',
                          style: TextStyle(
                            fontSize: 10,
                            color: Color(0xFF4D6BFE),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Text(
                '${formatUsageTokens(row.totalTokens)} tok',
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Row(
            children: [
              Expanded(
                child: Text(
                  '$providerName · ${row.model}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: grey,
                ),
              ),
              Text(row.calls > 0 ? '${row.calls} 次调用' : '未使用', style: grey),
            ],
          ),
          if (row.totalTokens > 0) ...[
            const SizedBox(height: 4),
            ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(value: share, minHeight: 4),
            ),
            const SizedBox(height: 4),
            Text(
              '未缓存输入 ${formatUsageTokens(row.inputTokens)} · 缓存读 ${formatUsageTokens(row.cacheReadTokens)}'
              ' · 缓存写 ${formatUsageTokens(row.cacheWriteTokens)} · 输出 ${formatUsageTokens(row.outputTokens)}',
              style: const TextStyle(fontSize: 11, color: Color(0xFF9A9A9A)),
            ),
          ],
        ],
      ),
    );
  }
}

class _Card extends StatelessWidget {
  final List<Widget> children;
  const _Card({required this.children});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Material(
      color: dark ? const Color(0xFF1D2027) : const Color(0xFFF7F7F8),
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: children,
        ),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  final String text;
  const _SectionTitle(this.text);

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(0, 8, 0, 6),
    child: Text(
      text,
      style: const TextStyle(
        fontSize: 12,
        color: Color(0xFF8C8C8C),
        letterSpacing: 0.5,
      ),
    ),
  );
}

class _KV extends StatelessWidget {
  final String k;
  final String v;
  final VoidCallback? onTap;
  const _KV(this.k, this.v, {this.onTap});

  @override
  Widget build(BuildContext context) {
    final child = Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 84,
            child: Text(
              k,
              style: const TextStyle(fontSize: 13, color: Color(0xFF8C8C8C)),
            ),
          ),
          Expanded(
            child: Text(
              v,
              style: const TextStyle(fontSize: 13.5, height: 1.4),
              textAlign: TextAlign.right,
            ),
          ),
        ],
      ),
    );
    if (onTap == null) return child;
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: onTap,
      child: child,
    );
  }
}
