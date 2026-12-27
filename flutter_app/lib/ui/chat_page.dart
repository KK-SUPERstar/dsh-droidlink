import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/api.dart';
import '../core/app_state.dart';
import '../core/labels.dart';
import '../core/model_limits.dart';
import '../main.dart';
import 'feature_grid.dart';
import 'home_drawer.dart';
import 'home_menu.dart';
import 'home_projects.dart';
import 'markdown.dart';
import 'session_stats_bar.dart';
import 'settings_page.dart';
import 'workspace_folder_picker.dart';
import 'app_top_bar.dart';

/// 首页 = 一个对话。左边抽屉是会话列表，底部是输入框，和 chat-demo 那套一样：
/// 没有工具栏、没有常驻侧栏，进来就是「一句话换一段回答」。
class ChatHomePage extends StatefulWidget {
  /// 嵌在 ChatGPT 式外壳里时，抽屉的「首页 / 更多」交回给外壳切换 tab。
  final VoidCallback? onGoHome;
  final VoidCallback? onGoMore;
  final Future<void> Function(FeatureAppSpec app)? onOpenFeature;
  final bool embedded;

  /// 当前 tab 是不是对话页：不是时暂停每秒计时与高频重建（IndexedStack 常驻挂载，
  /// 不然停在首页时对话页还在为流式输出每秒 setState）。
  final bool active;

  const ChatHomePage({
    super.key,
    this.onGoHome,
    this.onGoMore,
    this.onOpenFeature,
    this.embedded = false,
    this.active = true,
  });

  @override
  State<ChatHomePage> createState() => _ChatHomePageState();
}

class _ChatHomePageState extends State<ChatHomePage> {
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final _input = TextEditingController();
  final _inputFocus = FocusNode();
  final _scroll = ScrollController();

  /// 打开抽屉、底部弹层或新路由前先收键盘，避免关闭弹层/返回后焦点回弹把输入法顶出来。
  void _hideKeyboard() {
    FocusManager.instance.primaryFocus?.unfocus();
  }

  /// 待发附件：{name, bytes}。发出去时才上传（电脑那头 uploadId 用完即销）。
  final List<Map<String, dynamic>> _attachments = [];

  /// 附件上传中：这期间禁用发送键，避免连点把同一批附件发两遍。
  bool _uploading = false;

  /// 是否跟着最新消息走：用户在往上翻历史时不抢滚动条；回到底部后恢复跟随。
  bool _following = true;
  bool _showToBottom = false;
  String? _lastSessionId;

  /// 历史消息行的缓存：只有内容真的变了才重新创建那一行，
  /// 流式输出/思考计时每秒刷新时，老消息（尤其长 Markdown）不会跟着重算。
  final Map<String, Widget> _rowCache = {};
  List<Widget> _historyRows = const [];
  String _historyRowsSig = '';

  Widget _keepRow(String key, Widget Function() make) {
    final hit = _rowCache[key];
    if (hit != null) return hit;
    final w = make();
    if (_rowCache.length > 1500) _rowCache.clear();
    _rowCache[key] = w;
    return w;
  }

  /// 运行中耗时：一轮开跑时记起点，每秒刷新一次显示。
  DateTime? _runStart;
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _input.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _tick?.cancel();
    _input.dispose();
    _inputFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// 列表是 reverse 的：列表底 = 滚动位置 0。翻历史是往下拖（pixels 变大）。
  void _handleScroll(ScrollNotification n) {
    if (n.depth != 0) return; // 忽略内层 Scrollable（输入框、代码块）的通知
    final atBottom = n.metrics.pixels <= 60;
    if (atBottom) {
      _following = true;
    } else if (n is ScrollUpdateNotification && n.dragDetails != null) {
      // 只有用户亲手拖动才停止跟随；惯性回弹、内容增长都不算。
      _following = false;
    } else if (n is UserScrollNotification && !atBottom && !_following) {
      // keep false
    }
    final show = !atBottom && !_following;
    if (show != _showToBottom && mounted) {
      setState(() => _showToBottom = show);
    } else {
      _showToBottom = show;
    }
  }

  void _jumpToBottom() {
    _following = true;
    if (mounted) setState(() => _showToBottom = false);
    if (!_scroll.hasClients) return;
    _scroll.animateTo(
      0,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  Future<void> _pickFiles() async {
    try {
      // file_picker 13 起是静态方法，返回 List<PlatformFile>，字节要从文件自己读。
      final picked = await FilePicker.pickFiles();
      for (final f in picked) {
        final size = await f.length();
        if (size != null && size > 20 * 1024 * 1024) {
          if (mounted) {
            ScaffoldMessenger.of(context)
                .showSnackBar(SnackBar(content: Text('${f.name} 超过 20 MB')));
          }
          continue;
        }
        final bytes = await f.readAsBytes();
        if (!mounted) return;
        setState(() => _attachments.add({'name': f.name, 'bytes': bytes}));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: const Text('选文件失败')));
      }
    }
  }

  Future<void> _send({bool forceQueue = false}) async {
    final state = AppScope.of(context);
    final text = _input.text;
    final files = List<Map<String, dynamic>>.from(_attachments);
    if (text.trim().isEmpty && files.isEmpty) return;
    _input.clear();
    _following = true; // 自己发的消息：回到底部跟随
    setState(() {
      _attachments.clear();
      _showToBottom = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
    });

    // 附件先逐个传上去，拿到 uploadId 再随消息发；中途失败就停下来把原因说清。
    final ids = <String>[];
    if (files.isNotEmpty) setState(() => _uploading = true);
    try {
      for (final f in files) {
        final id = await state.upload(
          f['name'] as String,
          f['bytes'] as List<int>,
        );
        if (id == null || id.isEmpty) {
          if (mounted) {
            setState(() => _attachments.addAll(files)); // 没发出去，附件退还给输入框
            _input.text = text;
          }
          return;
        }
        ids.add(id);
      }
      final queued = forceQueue
          ? (() {
              state.enqueueMessage(text, uploadIds: ids);
              return true;
            })()
          : await state.send(text, uploadIds: ids);
      if (queued && mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          const SnackBar(
            content: Text('已加入排队'),
            duration: Duration(milliseconds: 1400),
          ),
        );
      }
    } finally {
      if (mounted && _uploading) setState(() => _uploading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final snap = state.snap;
    final session = snap.boundSession;
    // 旧会话不在 snap.sessions（那是本进程见过的），标题从会话树里补。
    var headerTitle = (session?.title.isNotEmpty ?? false)
        ? session!.title
        : '';
    if (headerTitle.isEmpty && snap.boundSessionId != null) {
      for (final s in state.allSessions) {
        if (s['id'] == snap.boundSessionId &&
            (s['title'] ?? '').toString().isNotEmpty) {
          headerTitle = s['title'].toString();
          break;
        }
      }
    }
    // 运行状态计时：开跑记起点并每秒刷新；停了或当前不在对话页就停表。
    if (snap.running) {
      _runStart ??= DateTime.now();
      if (widget.active && _tick == null) {
        _tick = Timer.periodic(const Duration(seconds: 1), (_) {
          if (mounted) setState(() {});
        });
      } else if (!widget.active) {
        _tick?.cancel();
        _tick = null;
      }
    } else if (_runStart != null) {
      _runStart = null;
      _tick?.cancel();
      _tick = null;
    }
    // 切了会话：列表回到底部、恢复跟随。
    if (snap.boundSessionId != _lastSessionId) {
      _lastSessionId = snap.boundSessionId;
      _rowCache.clear();
      _historyRows = const [];
      _historyRowsSig = '';
      _following = true;
      _showToBottom = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.hasClients) _scroll.jumpTo(0);
      });
    }
    final elapsed = _runStart == null
        ? 0
        : DateTime.now().difference(_runStart!).inSeconds;

    // 首页/更多页盖在对话页上时（IndexedStack 保活），不要每次流式/状态通知都把
    // 整棵聊天列表重建一遍；只保留上面的计时器和会话切换状态，切回对话再全量 build。
    if (!widget.active && widget.embedded) {
      return const SizedBox.shrink();
    }

    return Scaffold(
      key: _scaffoldKey,
      drawer: HomeDrawer(
        showHomeEntries: widget.onGoHome != null || widget.onGoMore != null,
        onPick: (id) async {
          _hideKeyboard();
          await state.selectSession(id);
        },
        onNew: () async {
          _hideKeyboard();
          await _newSessionSheet(state);
        },
        onGoHome: widget.onGoHome,
        onGoMore: widget.onGoMore,
        onOpenFeature: widget.onOpenFeature,
        onOpenProjects: () async {
          _hideKeyboard();
          await openProjectsPage(
            context,
            onOpenSession: (sid) async {
              if (sid != null && sid.isNotEmpty) {
                await state.selectSession(sid);
              }
            },
          );
        },
        onOpenSettings: () {
          _hideKeyboard();
          Navigator.of(context)
              .push(MaterialPageRoute(builder: (_) => const SettingsPage()));
        },
      ),
      appBar: AppBar(
        automaticallyImplyLeading: false,
        toolbarHeight: kAppTopBarHeight,
        titleSpacing: 0,
        centerTitle: false,
        title: AppTopBar(
          menuKey: const ValueKey('chat-top-menu'),
          onMenu: () {
            _hideKeyboard();
            _scaffoldKey.currentState?.openDrawer();
          },
          title: Row(
            children: [
              Tooltip(
                message: switch (state.link) {
                  LinkState.open => '已连接',
                  LinkState.connecting => '连接中',
                  LinkState.reconnecting => '重连中',
                  LinkState.error => '连接出错',
                  LinkState.offline => '离线',
                },
                child: _Dot(link: state.link),
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  headerTitle.isEmpty ? 'DSH' : headerTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          actions: [
            if (state.messageQueue.isNotEmpty)
              AppTopButton(
                key: const ValueKey('message-queue-entry'),
                tooltip: '消息排队',
                onPressed: () => _showMessageQueueSheet(state),
                child: Badge(
                  label: Text('${state.messageQueue.length}'),
                  child: const Icon(
                    Icons.queue_play_next_rounded,
                    size: kAppTopIconSize,
                  ),
                ),
              ),
            AppTopButton(
              tooltip: '子智能体',
              onPressed: () => _showSubagentsSheet(state),
              child: Badge(
                smallSize: 8,
                isLabelVisible: snap.subagentsRunning,
                child: const Icon(Icons.hub_outlined, size: kAppTopIconSize),
              ),
            ),
            AppTopButton(
              key: const ValueKey('chat-menu'),
              tooltip: '聊天菜单',
              icon: Icons.more_vert,
              onPressed: () {
                _hideKeyboard();
                showChatMenu(
                  context,
                  state,
                  snap.boundSessionId ?? '',
                  headerTitle,
                );
              },
            ),
            AppTopButton(
              tooltip: '设置',
              icon: Icons.settings_outlined,
              onPressed: () {
                _hideKeyboard();
                Navigator.of(
                  context,
                ).push(MaterialPageRoute(builder: (_) => const SettingsPage()));
              },
            ),
          ],
        ),
      ),
      body: Column(
        children: [
          if (snap.loading) const LinearProgressIndicator(minHeight: 2),
          if (state.link == LinkState.error || state.link == LinkState.offline)
            Container(
              width: double.infinity,
              color: const Color(0xFFFFF1F1),
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              child: const Text(
                '连接断开，重连中…',
                style: TextStyle(fontSize: 12, color: Color(0xFFB42318)),
              ),
            ),
          Expanded(child: _body(state, elapsed)),
          _queueBar(state),
          _todoBar(state),
          _composer(state),
          // DSH 会话数据行只属于对话页，跟着当前会话走；点开看统计明细。
          SessionStatsBar(safeBottom: !widget.embedded),
        ],
      ),
    );
  }

  /// 独立排队入口：消息多/键盘挡住时也能从顶栏一眼看到排队数量并管理。
  void _showMessageQueueSheet(AppState state) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => AnimatedBuilder(
        animation: state,
        builder: (context, _) {
          final items = state.messageQueue;
          return SafeArea(
            child: Container(
              key: const ValueKey('message-queue-sheet'),
              padding: const EdgeInsets.fromLTRB(16, 0, 12, 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(
                        Icons.queue_play_next_rounded,
                        size: 19,
                        color: Color(0xFF4D6BFE),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '消息排队 ${items.length}',
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (items.isNotEmpty)
                        TextButton(
                          key: const ValueKey('message-queue-sheet-clear'),
                          onPressed: state.clearMessageQueue,
                          child: const Text('全部清空'),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (items.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 18),
                      child: Text(
                        '排队已清空',
                        style: TextStyle(
                          fontSize: 13,
                          color: dark
                              ? Colors.white60
                              : const Color(0xFF7A7A7A),
                        ),
                      ),
                    )
                  else
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 280),
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: items.length,
                        itemBuilder: (context, i) {
                          final item = items[i];
                          final label = item.text.isEmpty
                              ? '附件消息'
                              : item.text.replaceAll('\n', ' ');
                          return ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: CircleAvatar(
                              radius: 11,
                              backgroundColor: const Color(0xFF4D6BFE),
                              child: Text(
                                '${i + 1}',
                                style: const TextStyle(
                                  fontSize: 11,
                                  color: Colors.white,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                            title: Text(
                              label,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 13.5),
                            ),
                            trailing: IconButton(
                              key: ValueKey('queue-sheet-remove-${item.id}'),
                              tooltip: '移出队列',
                              onPressed: () =>
                                  state.removeQueuedMessage(item.id),
                              icon: const Icon(Icons.close_rounded, size: 18),
                            ),
                          );
                        },
                      ),
                    ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  /// 排队中的消息条：电脑正忙时后发的进了队列，可逐条撤掉。
  Widget _queueBar(AppState state) {
    final rows = state.snap.queued.whereType<Map>().toList();
    if (rows.isEmpty) return const SizedBox.shrink();
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 6, 8, 6),
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF1E2128) : const Color(0xFFF6F7FF),
        border: Border(
          top: BorderSide(
            color: dark ? const Color(0xFF2A2E36) : const Color(0xFFE6E8F5),
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '排队中（${rows.length}）',
            style: const TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: Color(0xFF4D6BFE),
            ),
          ),
          for (final r in rows)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Row(
                children: [
                  Icon(
                    (r['placement'] ?? '') == 'next-step'
                        ? Icons.subdirectory_arrow_right
                        : Icons.schedule,
                    size: 14,
                    color: dark ? Colors.white54 : const Color(0xFF7A7A7A),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      (r['text'] ?? '').toString(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12.5),
                    ),
                  ),
                  IconButton(
                    tooltip: '撤掉这条',
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 30,
                      minHeight: 30,
                    ),
                    onPressed: () => state.unqueue((r['id'] ?? '').toString()),
                    icon: const Icon(
                      Icons.close,
                      size: 15,
                      color: Color(0xFF8C8C8C),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// 待办清单条：电脑那边这份会话的 todo。收起只显示进度，点开看每条。
  Widget _todoBar(AppState state) {
    if (state.todoTotal <= 0 && state.todoItems.isEmpty)
      return const SizedBox.shrink();
    return _TodoBar(
      key: const ValueKey('todo-bar'),
      items: state.todoItems,
      total: state.todoTotal,
      done: state.todoDone,
    );
  }

  Widget _body(AppState state, int elapsedSeconds) {
    final snap = state.snap;
    final showLive = snap.live.trim().isNotEmpty;
    final showThought = snap.thought != null && snap.thought!.trim().isNotEmpty;
    final waiting = state.pending.isNotEmpty;
    final showWork = snap.running;
    final showToolLive =
        state.liveToolName.isNotEmpty || state.liveToolArgs.isNotEmpty;
    // 只保留真正的过程条目：user / context / system 不再散落成灰色小字堆在回复后面。
    final processEntries = state.trajectory
        .where(
          (e) => const {
            'think',
            'say',
            'tool',
            'subtool',
          }.contains((e['kind'] ?? '').toString()),
        )
        .toList();

    if (snap.history.isEmpty &&
        !showLive &&
        !showThought &&
        !waiting &&
        !showWork &&
        !showToolLive &&
        processEntries.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '有什么可以帮您？',
              style: TextStyle(
                fontSize: 26,
                fontWeight: FontWeight.w600,
                color: Theme.of(context).brightness == Brightness.dark
                    ? Colors.white
                    : const Color(0xFF1A1A1A),
              ),
            ),
          ],
        ),
      );
    }

    String? stage;
    if (showWork) {
      if (waiting) {
        stage = '等你拍板';
      } else if (showToolLive) {
        final name = state.liveToolName.isEmpty ? '工具' : state.liveToolName;
        stage = '正在调用 $name…';
      } else if (showLive) {
        stage = '正在写回答…';
      } else if (showThought) {
        stage = '正在思考…';
      } else {
        stage = '正在运行…';
      }
    }

    // 视觉从上到下组装：历史（用户气泡 / 官方排版 AI 轮次 / 完整模式指令与通知）
    // → 当前正在跑的一轮（运行条 + 实时过程 + 流式正文）→ 待拍板卡片。
    // 历史行只在真的多了/改了消息时重建；流式 delta 只动最下面的实时区，
    // 不会让几十条长 Markdown 跟着每帧重算。
    final lastEntry = snap.history.isEmpty ? null : snap.history.last;
    final lastGroup = state.turnGroups.isEmpty ? null : state.turnGroups.last;
    final histSig =
        '${snap.boundSessionId}|${snap.history.length}|'
        '${lastEntry?['id'] ?? ''}|${lastEntry?['timestamp'] ?? ''}|'
        '${(lastEntry?['text'] ?? '').toString().hashCode}|${state.pureChat}|'
        '${state.turnGroups.length}|${lastGroup?['endedAt'] ?? ''}|'
        '${processEntries.length}';
    List<Widget> histRows;
    if (histSig == _historyRowsSig) {
      histRows = _historyRows;
    } else {
      histRows = <Widget>[];
      _buildHistoryRows(state, snap, histRows, processEntries);
      _historyRows = histRows;
      _historyRowsSig = histSig;
    }
    final rows = <Widget>[...histRows];

    // 只有服务端明确说“在跑”才显示运行块。收尾后 thought/live 可能残留一两句，
    // 之前把它们也当成运行中，会永远显示转圈和“停止”按钮。
    if (showWork) {
      rows.add(
        _LiveRunningBlock(
          stage: stage ?? '正在运行…',
          elapsedSeconds: elapsedSeconds,
          processEntries: processEntries,
          liveToolName: state.liveToolName,
          liveToolArgs: state.liveToolArgs,
          thought: snap.thought,
          liveText: snap.live,
          onStop: () => state.stop(),
        ),
      );
    }

    for (var i = 0; i < state.pending.length; i++) {
      final item = state.pending[i];
      rows.add(
        _PendingCard(key: ValueKey('pending-${item['id'] ?? i}'), item: item),
      );
    }

    final total = rows.length;

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onTap: _hideKeyboard,
      child: Stack(
        children: [
          NotificationListener<ScrollNotification>(
            onNotification: (n) {
              _handleScroll(n);
              return false;
            },
            child: ListView.builder(
              controller: _scroll,
              reverse: true,
              // 惯性滚动跟手、回弹自然；拖消息时顺手收键盘。
              physics: const BouncingScrollPhysics(
                parent: AlwaysScrollableScrollPhysics(),
              ),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
              cacheExtent: 900,
              itemCount: total,
              itemBuilder: (context, i) => rows[total - 1 - i],
            ),
          ),
          if (_showToBottom)
            Positioned(
              right: 12,
              bottom: 8,
              child: FloatingActionButton.small(
                heroTag: 'to-bottom',
                tooltip: '回到底部',
                backgroundColor: Theme.of(context).brightness == Brightness.dark
                    ? const Color(0xFF2B3140)
                    : Colors.white,
                foregroundColor: const Color(0xFF4D6BFE),
                elevation: 3,
                onPressed: _jumpToBottom,
                child: const Icon(Icons.keyboard_arrow_down),
              ),
            ),
        ],
      ),
    );
  }

  void _buildHistoryRows(
    AppState state,
    Snapshot snap,
    List<Widget> rows,
    List<Map<String, dynamic>> processEntries,
  ) {
    String? lastUserText;
    Object? lastUserTs;
    final lastAssistantIdx = snap.history.lastIndexWhere(
      (e) => (e['role'] ?? '').toString() == 'assistant',
    );
    for (var i = 0; i < snap.history.length; i++) {
      final e = snap.history[i];
      final role = (e['role'] ?? '').toString();
      if (state.pureChat && role != 'user' && role != 'assistant') continue;
      if (role == 'user') {
        lastUserText = (e['text'] ?? '').toString();
        lastUserTs = e['timestamp'];
        final sig =
            'u|${snap.boundSessionId}|$i|${e['id'] ?? ''}|${e['timestamp'] ?? ''}|${(e['text'] ?? '').toString().hashCode}';
        rows.add(
          _keepRow(
            sig,
            () => _UserMessage(
              key: ValueKey('u-${e['id'] ?? e['timestamp'] ?? i}'),
              entry: e,
            ),
          ),
        );
      } else if (role == 'assistant') {
        final isLast = i == lastAssistantIdx;
        final group = _groupFor(state, e, isLast);
        final live = isLast ? processEntries : const <Map<String, dynamic>>[];
        final sig =
            'a|${snap.boundSessionId}|$i|${e['id'] ?? ''}|${e['timestamp'] ?? ''}|'
            '${(e['text'] ?? '').toString().hashCode}|${state.pureChat}|'
            '${group?['endedAt'] ?? ''}:${(group?['entries'] is List) ? (group!['entries'] as List).length : 0}|'
            '${live.length}|${lastUserText ?? ''}|${lastUserTs ?? ''}';
        rows.add(
          _keepRow(
            sig,
            () => _OfficialTurn(
              key: ValueKey('a-${e['id'] ?? e['timestamp'] ?? i}'),
              entry: e,
              group: group,
              liveEntries: live,
              userText: lastUserText,
              previousUserTimestamp: lastUserTs,
            ),
          ),
        );
      } else if (role == 'command') {
        final sig =
            'c|${snap.boundSessionId}|$i|${(e['text'] ?? '').toString().hashCode}';
        rows.add(_keepRow(sig, () => _CommandRow(entry: e)));
      } else if (role == 'notice') {
        final sig =
            'n|${snap.boundSessionId}|$i|${e['timestamp'] ?? ''}|${(e['text'] ?? '').toString().hashCode}';
        rows.add(
          _keepRow(
            sig,
            () => KeyedSubtree(
              key: ValueKey('n-${e['timestamp'] ?? i}'),
              child: _NoticeCard(entry: e),
            ),
          ),
        );
      } else {
        final sig =
            'p|${snap.boundSessionId}|$i|$role|${(e['text'] ?? '').toString().hashCode}';
        rows.add(
          _keepRow(
            sig,
            () => _ProcessRow(role: role, text: (e['text'] ?? '').toString()),
          ),
        );
      }
    }
  }

  Map<String, dynamic>? _groupFor(
    AppState state,
    Map<String, dynamic> entry,
    bool isLast,
  ) {
    final t = (entry['turn'] as num?)?.toInt();
    if (t != null) {
      for (final g in state.turnGroups) {
        if (g['turn'] == t) return g;
      }
    }
    if (isLast && state.turnGroups.isNotEmpty) {
      final ts = (entry['timestamp'] as num?)?.toInt();
      final last = state.turnGroups.last;
      final started = (last['startedAt'] as num?)?.toInt();
      if (ts == null || started == null || started <= ts + 10000) return last;
    }
    return null;
  }

  Widget _composer(AppState state) {
    final dark = Theme.of(context).brightness == Brightness.dark;

    // 输入框里正在敲 /xxx：给出电脑上真实存在的指令候选
    final typed = _input.text;
    final slashOpen =
        typed.startsWith('/') && !typed.contains('\n') && !typed.contains(' ');
    final query = slashOpen ? typed.substring(1).toLowerCase() : '';
    final suggestions = slashOpen
        ? state.commands
              .where(
                (c) => (c['name'] ?? '').toString().toLowerCase().startsWith(
                  query,
                ),
              )
              .toList()
        : const <Map<String, dynamic>>[];

    final running = state.snap.running;

    return SafeArea(
      top: false,
      bottom: !widget.embedded,
      child: Container(
        decoration: BoxDecoration(
          color: dark ? const Color(0xFF14161B) : Colors.white,
        ),
        padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (suggestions.isNotEmpty)
              Container(
                margin: const EdgeInsets.only(top: 6),
                constraints: const BoxConstraints(maxHeight: 168),
                child: Material(
                  color: dark ? const Color(0xFF21242B) : Colors.white,
                  clipBehavior: Clip.antiAlias,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                    side: BorderSide(
                      color: dark
                          ? const Color(0xFF2E323A)
                          : const Color(0xFFE5E7EB),
                    ),
                  ),
                  child: ListView(
                    shrinkWrap: true,
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    children: [
                      for (final c in suggestions)
                        ListTile(
                          dense: true,
                          visualDensity: VisualDensity.compact,
                          leading: const Icon(
                            Icons.terminal,
                            size: 16,
                            color: Color(0xFF4D6BFE),
                          ),
                          title: Text(
                            '/${c['name']}',
                            style: const TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          onTap: () {
                            _input.text = '/${c['name']} ';
                            _input.selection = TextSelection.collapsed(
                              offset: _input.text.length,
                            );
                            setState(() {});
                          },
                        ),
                    ],
                  ),
                ),
              ),
            if (state.lastError != null)
              Padding(
                padding: const EdgeInsets.only(top: 2, bottom: 1),
                child: Text(
                  state.lastError!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11,
                    color: Color(0xFFE5484D),
                  ),
                ),
              ),
            if (state.messageQueue.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Container(
                  key: const ValueKey('message-queue'),
                  padding: const EdgeInsets.fromLTRB(10, 5, 4, 6),
                  decoration: BoxDecoration(
                    color: dark
                        ? const Color(0xFF1E222A)
                        : const Color(0xFFF4F6FA),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: dark
                          ? const Color(0xFF2E323A)
                          : const Color(0xFFE7EAF0),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(
                            Icons.queue_play_next_rounded,
                            size: 15,
                            color: Color(0xFF4D6BFE),
                          ),
                          const SizedBox(width: 5),
                          Expanded(
                            child: Text(
                              '排队中 · ${state.messageQueue.length}',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: dark
                                    ? Colors.white70
                                    : const Color(0xFF5B6475),
                              ),
                            ),
                          ),
                          TextButton(
                            key: const ValueKey('message-queue-clear'),
                            onPressed: state.clearMessageQueue,
                            style: TextButton.styleFrom(
                              minimumSize: const Size(0, 28),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                              ),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              visualDensity: VisualDensity.compact,
                            ),
                            child: const Text(
                              '清空',
                              style: TextStyle(fontSize: 12),
                            ),
                          ),
                        ],
                      ),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 112),
                        child: ListView.builder(
                          shrinkWrap: true,
                          padding: EdgeInsets.zero,
                          itemCount: state.messageQueue.length,
                          itemBuilder: (context, i) {
                            final item = state.messageQueue[i];
                            final label = item.text.isEmpty
                                ? '附件消息'
                                : item.text.replaceAll('\n', ' ');
                            return Row(
                              key: ValueKey('queued-${item.id}'),
                              children: [
                                const Icon(
                                  Icons.schedule_rounded,
                                  size: 13,
                                  color: Color(0xFF8A93A5),
                                ),
                                const SizedBox(width: 5),
                                Expanded(
                                  child: Text(
                                    label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 12.5),
                                  ),
                                ),
                                IconButton(
                                  key: ValueKey('queued-remove-${item.id}'),
                                  tooltip: '移出队列',
                                  onPressed: () =>
                                      state.removeQueuedMessage(item.id),
                                  icon: const Icon(
                                    Icons.close_rounded,
                                    size: 16,
                                  ),
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(
                                    minWidth: 30,
                                    minHeight: 28,
                                  ),
                                  visualDensity: VisualDensity.compact,
                                ),
                              ],
                            );
                          },
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            if (_attachments.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (var i = 0; i < _attachments.length; i++)
                        InputChip(
                          label: Text(
                            _attachments[i]['name'] as String,
                            style: const TextStyle(fontSize: 12),
                          ),
                          visualDensity: VisualDensity.compact,
                          onDeleted: () =>
                              setState(() => _attachments.removeAt(i)),
                        ),
                    ],
                  ),
                ),
              ),
            _composerToolbar(state, dark),
            // 圆角输入条：相机 / 输入 / 模型 / 停止（或发送）
            Container(
              margin: const EdgeInsets.only(top: 4),
              decoration: BoxDecoration(
                color: dark ? const Color(0xFF21242B) : Colors.white,
                borderRadius: BorderRadius.circular(22),
                border: Border.all(
                  color: dark
                      ? const Color(0xFF2E323A)
                      : const Color(0xFFE7E7EA),
                  width: 1.2,
                ),
                boxShadow: [
                  if (!dark)
                    const BoxShadow(
                      color: Color(0x0F000000),
                      blurRadius: 12,
                      offset: Offset(0, 2),
                    ),
                ],
              ),
              padding: const EdgeInsets.fromLTRB(5, 1, 5, 1),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  _RoundIconButton(
                    icon: Icons.photo_camera_outlined,
                    tooltip: '拍照或选文件',
                    onTap: _pickFiles,
                  ),
                  Expanded(
                    child: TextField(
                      controller: _input,
                      focusNode: _inputFocus,
                      autofocus: false,
                      minLines: 1,
                      maxLines: 5,
                      onTapOutside: (_) => _inputFocus.unfocus(),
                      style: const TextStyle(fontSize: 15, height: 1.25),
                      decoration: InputDecoration(
                        hintText: '发消息',
                        hintStyle: TextStyle(
                          fontSize: 15,
                          color: dark
                              ? Colors.white38
                              : const Color(0xFF9B9B9B),
                        ),
                        isDense: true,
                        filled: false,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                      ),
                    ),
                  ),
                  _RoundIconButton(
                    key: const ValueKey('composer-model'),
                    icon: Icons.auto_awesome,
                    tooltip: '选择模型',
                    color: const Color(0xFF4D6BFE),
                    onTap: () {
                      _hideKeyboard();
                      _showModelSheet(context, state);
                    },
                  ),
                  if (running) ...[
                    const SizedBox(width: 2),
                    _RoundIconButton(
                      key: const ValueKey('message-queue-add'),
                      icon: Icons.queue_play_next_rounded,
                      tooltip: '加入排队',
                      outlined: true,
                      onTap: state.sending || _uploading
                          ? null
                          : () => _send(forceQueue: true),
                    ),
                  ],
                  const SizedBox(width: 2),
                  _RoundIconButton(
                    icon: state.sending || _uploading
                        ? Icons.hourglass_top
                        : Icons.arrow_upward,
                    tooltip: running ? '排队发送' : '发送',
                    outlined: true,
                    onTap: state.sending || _uploading ? null : () => _send(),
                  ),
                  if (running) ...[
                    const SizedBox(width: 2),
                    _RoundIconButton(
                      icon: Icons.stop_rounded,
                      tooltip: '停止',
                      outlined: true,
                      onTap: () => state.stop(),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 输入框上方的工具胶囊行：我的电脑 / 选择项目 / 权限 / 深度思考。
  /// 整体水平居中，和输入框之间保持紧凑间距。
  Widget _composerToolbar(AppState state, bool dark) {
    final permName = state.permAvailable
        ? (state.permOptions.firstWhere(
                    (o) => (o['value'] ?? '').toString() == state.permCurrent,
                    orElse: () => const {},
                  )['name'] ??
                  state.permCurrent)
              .toString()
        : '';
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: ConstrainedBox(
          constraints: BoxConstraints(minWidth: constraints.maxWidth),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              _CapsuleButton(
                icon: Icons.laptop_mac,
                label: '我的电脑',
                primary: true,
                onTap: () {
                  _hideKeyboard();
                  _scaffoldKey.currentState?.openDrawer();
                },
              ),
              const SizedBox(width: 3),
              _CapsuleButton(
                icon: Icons.folder_open,
                label: '选择项目',
                onTap: () => _showProjectSheet(context, state),
              ),
              const SizedBox(width: 3),
              _CapsuleButton(
                icon: Icons.shield_outlined,
                label: permName.isEmpty ? '全部允许' : permissionLabel(permName),
                onTap: () => _showPermSheet(context, state),
              ),
              const SizedBox(width: 3),
              Builder(
                builder: (context) {
                  final supported = state.deepThinkingSupported;
                  final thinkingOn = state.deepThinkingOn;
                  final color = !supported
                      ? (dark ? Colors.white24 : const Color(0xFFBDBDBD))
                      : thinkingOn
                      ? const Color(0xFF4D6BFE)
                      : (dark ? Colors.white60 : const Color(0xFF666666));
                  // 不用 IconButton：Material3 的 IconButton 自带 48dp 最小点击区，
                  // 会把整行撑高，导致胶囊上下各多出十几 dp 的空白。这里固定 26×24，
                  // 与 24dp 高的胶囊严格齐平。
                  return Tooltip(
                    message: '深度思考',
                    child: InkResponse(
                      key: const ValueKey('deep-thinking-toggle'),
                      radius: 14,
                      onTap: () async {
                        final messenger = ScaffoldMessenger.maybeOf(context);
                        final err = await state.toggleDeepThinking();
                        if (!mounted) return;
                        if (err != null) {
                          messenger?.showSnackBar(
                            SnackBar(
                              content: Text(err),
                              duration: const Duration(seconds: 2),
                            ),
                          );
                        } else {
                          final nowOn = state.deepThinkingOn;
                          messenger?.showSnackBar(
                            SnackBar(
                              content: Text(nowOn ? '已开启' : '已关闭'),
                              duration: const Duration(milliseconds: 1200),
                            ),
                          );
                        }
                      },
                      child: SizedBox(
                        width: 26,
                        height: 24,
                        child: Icon(
                          thinkingOn ? Icons.diamond : Icons.diamond_outlined,
                          size: 17,
                          color: color,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 选择项目：列出电脑上的工作区及其会话，点一条直接切过去。
  Future<void> _showProjectSheet(BuildContext context, AppState state) async {
    _hideKeyboard();
    if (!state.sessionsLoaded && !state.sessionsLoading) {
      unawaited(state.loadAllSessions(refresh: true));
    }
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => SafeArea(
          child: SizedBox(
            height: MediaQuery.of(ctx).size.height * 0.62,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 12, 8),
                  child: Row(
                    children: [
                      const Expanded(
                        child: Text(
                          '选择项目',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: '刷新',
                        onPressed: () async {
                          await state.loadAllSessions(refresh: true);
                          setSheet(() {});
                        },
                        icon: const Icon(Icons.refresh, size: 20),
                      ),
                    ],
                  ),
                ),
                if (state.sessionsLoading && state.navWorkspaces.isEmpty)
                  const Expanded(
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (state.navWorkspaces.isEmpty)
                  const Expanded(
                    child: Center(
                      child: Text(
                        '暂无项目',
                        style: TextStyle(
                          fontSize: 13,
                          color: Color(0xFF9A9A9A),
                        ),
                      ),
                    ),
                  )
                else
                  Expanded(
                    child: ListView(
                      children: [
                        for (final w in state.navWorkspaces) ...[
                          Padding(
                            padding: const EdgeInsets.fromLTRB(20, 10, 20, 4),
                            child: Row(
                              children: [
                                const Icon(
                                  Icons.folder_outlined,
                                  size: 16,
                                  color: Color(0xFF4D6BFE),
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    (w['title'] ?? w['id'] ?? '').toString(),
                                    style: const TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          for (final sess in state.allSessions.where(
                            (s) =>
                                (s['workspaceId'] ?? '').toString() ==
                                (w['id'] ?? '').toString(),
                          ))
                            ListTile(
                              dense: true,
                              visualDensity: VisualDensity.compact,
                              leading: const Icon(
                                Icons.chat_bubble_outline,
                                size: 15,
                              ),
                              title: Text(
                                (sess['title'] ?? '').toString().isEmpty
                                    ? '未命名会话'
                                    : sess['title'].toString(),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 13.5),
                              ),
                              trailing:
                                  (sess['id'] ?? '') ==
                                      state.snap.boundSessionId
                                  ? const Icon(
                                      Icons.check,
                                      size: 16,
                                      color: Color(0xFF4D6BFE),
                                    )
                                  : null,
                              onTap: () async {
                                Navigator.of(ctx).pop();
                                await state.selectSession(
                                  (sess['id'] ?? '').toString(),
                                );
                              },
                            ),
                        ],
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 权限档位：点一下直接切，作用在当前绑定会话上（和电脑端同一份状态）。
  Future<void> _showPermSheet(BuildContext context, AppState state) async {
    _hideKeyboard();
    if (state.permOptions.isEmpty) {
      await state.loadPermissions();
      if (!context.mounted) return;
    }
    if (state.permOptions.isEmpty) {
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
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '执行权限',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                ),
              ),
            ),
            for (final o in state.permOptions)
              ListTile(
                dense: true,
                enabled: !readOnly,
                leading: Icon(
                  (o['value'] ?? '').toString() == state.permCurrent
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                  size: 18,
                  color: (o['value'] ?? '').toString() == state.permCurrent
                      ? const Color(0xFF4D6BFE)
                      : null,
                ),
                title: Text(
                  permissionLabel((o['name'] ?? o['value'] ?? '').toString()),
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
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
                        final messenger = ScaffoldMessenger.maybeOf(ctx);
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
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  /// 新会话：先挑一个工作区，建完电脑会把手机绑过去。
  /// 已有工作区底下带一条「换个文件夹…」：可以从电脑上挑别的目录，登记成工作区再建会话。
  Future<void> _newSessionSheet(AppState state) async {
    _hideKeyboard();
    final api = state.api;
    if (api == null) return;
    Map<String, dynamic>? workspaces;
    String? err;
    try {
      workspaces = await api.workspaces();
    } catch (e) {
      err = e is DshException ? e.message : '$e';
    }
    if (!mounted) return;
    final list = ((workspaces?['workspaces'] as List?) ?? [])
        .whereType<Map>()
        .toList();
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(ctx).size.height * 0.7,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 0, 20, 4),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '新建会话',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                ),
              ),
              if (err != null)
                Padding(
                  padding: const EdgeInsets.all(20),
                  child: Text('加载失败', style: const TextStyle(fontSize: 13)),
                )
              else if (list.isEmpty)
                const Padding(padding: EdgeInsets.all(20), child: Text('暂无工作区'))
              else
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    padding: EdgeInsets.zero,
                    children: [
                      for (final w in list)
                        ListTile(
                          leading: const Icon(Icons.folder_outlined, size: 20),
                          title: Text(
                            (w['title'] ?? w['name'] ?? w['id'] ?? '')
                                .toString(),
                            style: const TextStyle(fontSize: 14),
                          ),
                          onTap: () async {
                            Navigator.of(ctx).pop();
                            await state.newSession((w['id'] ?? '').toString());
                          },
                        ),
                    ],
                  ),
                ),
              const Divider(height: 1),
              ListTile(
                key: const ValueKey('new-session-pick-folder'),
                dense: true,
                leading: const Icon(Icons.create_new_folder_outlined, size: 20),
                title: const Text('换个文件夹…', style: TextStyle(fontSize: 14)),
                trailing: const Icon(Icons.chevron_right, size: 20),
                onTap: () {
                  Navigator.of(ctx).pop();
                  _pickWorkspaceAndCreate(state);
                },
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
  }

  /// 从电脑上挑一个文件夹当工作区；选完就登记并直接在那个工作区里新建会话。
  Future<void> _pickWorkspaceAndCreate(AppState state) async {
    _hideKeyboard();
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
    final id = (picked['id'] ?? '').toString();
    if (id.isEmpty) return;
    final sid = await state.newSession(id);
    if (!mounted) return;
    final msg = sid != null ? '已新建会话' : '新建失败';
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(msg), duration: const Duration(seconds: 2)),
    );
  }

  /// 子智能体面板：这一轮里电脑派生出来的子任务，在跑的可停掉。
  Future<void> _showSubagentsSheet(AppState state) async {
    _hideKeyboard();
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => _SubagentsSheet(state: state),
    );
  }

  Future<void> _showModelSheet(BuildContext context, AppState state) async {
    _hideKeyboard();
    final dark = Theme.of(context).brightness == Brightness.dark;
    await showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      showDragHandle: true,
      isScrollControlled: true,
      backgroundColor: dark ? const Color(0xFF181B21) : Colors.white,
      constraints: const BoxConstraints(maxWidth: 560),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        if (!state.models.available || state.models.groups.isEmpty) {
          return SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
              child: Text('暂无模型'),
            ),
          );
        }
        return _ModelSheet(state: state);
      },
    );
  }
}

/// 模型弹层：选模型、选思考强度，以及**当前模型**的上下文窗口 / 最大输出 token 数。
///
/// 长度那两项和官方「设置 → 模型 → 模型选项」是同一份配置（模型目录级），
/// 所以这里直接读写电脑上的 settings：拿不到就说拿不到，不给假选项。
class _ModelSheet extends StatefulWidget {
  final AppState state;
  const _ModelSheet({required this.state});

  @override
  State<_ModelSheet> createState() => _ModelSheetState();
}

class _ModelSheetState extends State<_ModelSheet> {
  ModelLimits? _limits;
  bool _loadingLimits = false;
  String? _limitsError;
  int _reqSeq = 0;
  Timer? _loadTimer;
  String? _shownKey;

  @override
  void initState() {
    super.initState();
    // 先用内存里的上一份结果把内容画出来（有缓存就不闪「正在读取」）；
    // 等弹层入场动画走完再去问电脑，别在弹出那一帧抢网络和重建。
    final cur = widget.state.models.current;
    if (cur != null) {
      _shownKey = modelLimitCacheKey(cur.provider, cur.model);
      _limits = widget.state.modelLimitCache[_shownKey!];
    }
    _loadTimer = Timer(const Duration(milliseconds: 220), () {
      if (mounted) _loadLimits();
    });
    widget.state.addListener(_onStateChanged);
  }

  @override
  void dispose() {
    widget.state.removeListener(_onStateChanged);
    _loadTimer?.cancel();
    _reqSeq++;
    super.dispose();
  }

  /// 弹层里直接点别的模型时不关窗：这里跟着切换当前模型，
  /// 把下面的「模型选项」换成新模型那份，选完模型就能顺手设上下文/输出长度。
  void _onStateChanged() {
    if (!mounted) return;
    final cur = widget.state.models.current;
    final key = cur == null
        ? null
        : modelLimitCacheKey(cur.provider, cur.model);
    if (key != _shownKey) {
      _shownKey = key;
      _loadTimer?.cancel();
      _reqSeq++;
      final cached = key == null ? null : widget.state.modelLimitCache[key];
      setState(() {
        _limits = cached;
        _limitsError = null;
        _loadingLimits = false;
      });
      if (cur != null) {
        _loadLimits();
      }
    } else {
      setState(() {});
    }
  }

  Future<void> _loadLimits() async {
    final cur = widget.state.models.current;
    final api = widget.state.api;
    if (cur == null || api == null || cur.provider.isEmpty || cur.model.isEmpty)
      return;
    final seq = ++_reqSeq;
    final hadCache = _limits != null;
    setState(() {
      _loadingLimits = true;
      if (!hadCache) _limitsError = null;
    });
    try {
      final r = await api.modelLimits(provider: cur.provider, model: cur.model);
      if (!mounted || seq != _reqSeq) return;
      final key = modelLimitCacheKey(cur.provider, cur.model);
      widget.state.modelLimitCache[key] = r;
      setState(() {
        _limits = r;
        _loadingLimits = false;
        _limitsError = null;
      });
    } catch (e) {
      if (!mounted || seq != _reqSeq) return;
      final msg = e is DshException ? e.message : '$e';
      setState(() {
        _loadingLimits = false;
        // 有旧缓存就先接着用，不把已经能看到的内容换成一条报错。
        if (_limits == null) _limitsError = msg;
      });
    }
  }

  Future<void> _editLimit(ModelChoice model, {required bool isContext}) async {
    final cur = widget.state.models.current;
    final limits = _limits;
    final api = widget.state.api;
    if (cur == null || limits == null || api == null) return;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final updated = await showModalBottomSheet<ModelLimits>(
      context: context,
      useRootNavigator: true,
      showDragHandle: true,
      isScrollControlled: true,
      backgroundColor: dark ? const Color(0xFF181B21) : Colors.white,
      constraints: const BoxConstraints(maxWidth: 560),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(ctx).viewInsets.bottom,
          ),
          child: SafeArea(
            top: false,
            child: _LimitEditorSheet(
              api: api,
              provider: cur.provider,
              model: cur.model,
              modelName: model.name,
              isContext: isContext,
              current: isContext ? limits.contextWindow : limits.maxTokens,
              defaultValue: isContext
                  ? limits.defaultContextWindow
                  : limits.defaultMaxTokens,
            ),
          ),
        );
      },
    );
    if (!mounted) return;
    if (updated != null) {
      widget.state.modelLimitCache[modelLimitCacheKey(
            cur.provider,
            cur.model,
          )] =
          updated;
      setState(() {
        _limits = updated;
        _limitsError = null;
      });
    }
  }

  String _limitText(int? configured, int? fallback) {
    if (configured != null) return formatTokenCapacity(configured);
    if (fallback != null) return '默认 ${formatTokenCapacity(fallback)}';
    return '默认';
  }

  Widget _buildLimits(ModelChoice model) {
    const grey = TextStyle(fontSize: 12, color: Color(0xFF8C8C8C));
    if (_loadingLimits && _limits == null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 2, 20, 10),
        child: Text('读取中…', style: grey),
      );
    }
    if (_limitsError != null && _limits == null) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 8, 6),
        child: Row(
          children: [
            Expanded(
              child: Text(
                '读取失败',
                style: grey.copyWith(color: const Color(0xFFC0392B)),
              ),
            ),
            TextButton(
              key: const ValueKey('model-limits-retry'),
              onPressed: _loadingLimits ? null : _loadLimits,
              child: const Text('重试'),
            ),
          ],
        ),
      );
    }
    final limits = _limits;
    if (limits == null) return const SizedBox.shrink();
    if (!limits.editable) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
        child: Text('不可设置', style: grey),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('模型选项', style: grey.copyWith(fontWeight: FontWeight.w500)),
            ],
          ),
          const SizedBox(height: 6),
          _LimitRow(
            key: const ValueKey('model-limit-context'),
            icon: Icons.article_outlined,
            label: '上下文窗口',
            value: _limitText(
              limits.contextWindow,
              limits.defaultContextWindow,
            ),
            isDefault: limits.contextWindow == null,
            onTap: () => _editLimit(model, isContext: true),
          ),
          const SizedBox(height: 6),
          _LimitRow(
            key: const ValueKey('model-limit-output'),
            icon: Icons.short_text_rounded,
            label: '最大输出 token 数',
            value: _limitText(limits.maxTokens, limits.defaultMaxTokens),
            isDefault: limits.maxTokens == null,
            onTap: () => _editLimit(model, isContext: false),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final models = widget.state.models;
    final current = models.current;
    final screenH = MediaQuery.of(context).size.height;
    final bottomPad = MediaQuery.of(context).padding.bottom;
    final hasApi = widget.state.api != null;
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: screenH * 0.76),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (models.context != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 2, 20, 6),
                child: Row(
                  children: [
                    const Text(
                      '上下文',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: Color(0xFF8C8C8C),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: LinearProgressIndicator(
                        value: models.context!.percent / 100,
                        minHeight: 4,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      '${models.context!.percent}%',
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: Color(0xFF8C8C8C),
                      ),
                    ),
                  ],
                ),
              ),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: EdgeInsets.only(bottom: 12 + bottomPad),
                children: [
                  for (final group in models.groups) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 10, 20, 4),
                      child: Text(
                        group.name,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: Color(0xFF8C8C8C),
                          letterSpacing: 0.3,
                        ),
                      ),
                    ),
                    for (final model in group.models)
                      Builder(
                        builder: (context) {
                          final isCurrent =
                              current != null &&
                              current.provider == group.id &&
                              current.model == model.id;
                          return Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              ListTile(
                                key: ValueKey(
                                  'model-option-${group.id}/${model.id}',
                                ),
                                dense: true,
                                visualDensity: VisualDensity.compact,
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 20,
                                  vertical: 2,
                                ),
                                title: Text(
                                  model.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 14.5,
                                    fontWeight: isCurrent
                                        ? FontWeight.w700
                                        : FontWeight.w400,
                                  ),
                                ),
                                trailing: isCurrent
                                    ? const Icon(
                                        Icons.check,
                                        size: 18,
                                        color: Color(0xFF4D6BFE),
                                      )
                                    : null,
                                onTap: () async {
                                  // 不关弹层：切完当前模型后，下面的「模型选项」立刻换成新模型的，
                                  // 可以接着设上下文窗口 / 最大输出，不用退出再点进来。
                                  final err = await widget.state.chooseModel(
                                    provider: group.id,
                                    model: model.id,
                                  );
                                  if (err != null && mounted) {
                                    ScaffoldMessenger.maybeOf(
                                      context,
                                    )?.showSnackBar(
                                      SnackBar(
                                        content: const Text('切换失败'),
                                        duration: const Duration(seconds: 3),
                                      ),
                                    );
                                  }
                                },
                              ),
                              if (isCurrent && model.efforts.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    20,
                                    0,
                                    20,
                                    8,
                                  ),
                                  child: Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: [
                                      for (final effort in model.efforts)
                                        ChoiceChip(
                                          label: Text(
                                            effort.name,
                                            style: const TextStyle(
                                              fontSize: 12,
                                            ),
                                          ),
                                          selected:
                                              current.reasoningEffort ==
                                              effort.id,
                                          onSelected: (_) async {
                                            final err = await widget.state
                                                .chooseModel(
                                                  provider: group.id,
                                                  model: model.id,
                                                  reasoningEffort: effort.id,
                                                );
                                            if (err != null && mounted) {
                                              ScaffoldMessenger.maybeOf(
                                                context,
                                              )?.showSnackBar(
                                                SnackBar(
                                                  content: const Text('切换失败'),
                                                  duration: const Duration(
                                                    seconds: 3,
                                                  ),
                                                ),
                                              );
                                            }
                                          },
                                        ),
                                    ],
                                  ),
                                ),
                              if (isCurrent && hasApi) _buildLimits(model),
                            ],
                          );
                        },
                      ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 模型弹层里的一行长度设置：左边名字，右边当前值 + 可点的箭头。
class _LimitRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String value;
  final bool isDefault;
  final VoidCallback onTap;

  const _LimitRow({
    super.key,
    required this.icon,
    required this.label,
    required this.value,
    required this.isDefault,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    const accent = Color(0xFF4D6BFE);
    const muted = Color(0xFF8C8C8C);
    return Material(
      color: dark ? const Color(0xFF1B1E25) : const Color(0xFFF5F7FB),
      borderRadius: BorderRadius.circular(10),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          child: Row(
            children: [
              Icon(icon, size: 16, color: muted),
              const SizedBox(width: 8),
              Expanded(
                child: Text(label, style: const TextStyle(fontSize: 13.5)),
              ),
              Text(
                value,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: isDefault ? muted : accent,
                ),
              ),
              const SizedBox(width: 2),
              const Icon(
                Icons.chevron_right,
                size: 18,
                color: Color(0xFFB0B3BA),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 改一项长度的小弹层：快捷档位 + 自定义（支持 128K / 1M 写法）+ 恢复默认。
class _LimitEditorSheet extends StatefulWidget {
  final DshApi api;
  final String provider;
  final String model;
  final String modelName;
  final bool isContext;
  final int? current;
  final int? defaultValue;

  const _LimitEditorSheet({
    required this.api,
    required this.provider,
    required this.model,
    required this.modelName,
    required this.isContext,
    required this.current,
    required this.defaultValue,
  });

  @override
  State<_LimitEditorSheet> createState() => _LimitEditorSheetState();
}

class _LimitEditorSheetState extends State<_LimitEditorSheet> {
  late final TextEditingController _ctrl;
  bool _saving = false;
  String? _err;

  @override
  void initState() {
    super.initState();
    _ctrl = TextEditingController(
      text: widget.current != null ? formatTokenCapacity(widget.current) : '',
    );
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  String get _label => widget.isContext ? '上下文窗口' : '最大输出 token 数';
  List<int> get _presets =>
      widget.isContext ? kContextWindowPresets : kMaxTokensPresets;

  Future<void> _save(int? value) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _err = null;
    });
    try {
      final updated = await widget.api.setModelLimits(
        widget.provider,
        widget.model,
        {widget.isContext ? 'contextWindow' : 'maxTokens': value},
      );
      if (mounted) Navigator.of(context).pop(updated);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _err = e is DshException ? e.message : '$e';
      });
    }
  }

  void _saveFromInput() {
    final text = _ctrl.text.trim();
    if (text.isEmpty) {
      setState(() => _err = '请输入长度');
      return;
    }
    final value = parseTokenCapacity(text);
    if (value == null) {
      setState(() => _err = '格式无效');
      return;
    }
    _save(value);
  }

  @override
  Widget build(BuildContext context) {
    const muted = Color(0xFF8C8C8C);
    final typed = parseTokenCapacity(_ctrl.text);
    final screenH = MediaQuery.of(context).size.height;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: screenH * 0.86),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 2, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _label,
              style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 14),
            const Text('快捷选择', style: TextStyle(fontSize: 12, color: muted)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final v in _presets)
                  ChoiceChip(
                    key: ValueKey('limit-preset-$v'),
                    label: Text(formatTokenCapacity(v)),
                    selected: typed == v,
                    onSelected: _saving
                        ? null
                        : (_) {
                            setState(() {
                              _ctrl.text = formatTokenCapacity(v);
                              _err = null;
                            });
                          },
                  ),
              ],
            ),
            const SizedBox(height: 14),
            TextField(
              key: const ValueKey('limit-input'),
              controller: _ctrl,
              enabled: !_saving,
              keyboardType: TextInputType.text,
              textInputAction: TextInputAction.done,
              onChanged: (_) => setState(() => _err = null),
              onSubmitted: (_) => _saveFromInput(),
              decoration: const InputDecoration(
                labelText: '自定义',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            if (_err != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  _err!,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: Color(0xFFC0392B),
                  ),
                ),
              ),
            const SizedBox(height: 14),
            Row(
              children: [
                if (widget.current != null) ...[
                  OutlinedButton(
                    key: const ValueKey('limit-reset'),
                    onPressed: _saving ? null : () => _save(null),
                    child: const Text('恢复默认'),
                  ),
                  const SizedBox(width: 10),
                ],
                Expanded(
                  child: FilledButton(
                    key: const ValueKey('limit-save'),
                    onPressed: _saving ? null : _saveFromInput,
                    child: Text(_saving ? '保存中…' : '保存'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 顶部胶囊按钮（我的电脑 / 选择项目 / 权限 / 模型）。
class _CapsuleButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool primary;
  const _CapsuleButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.primary = false,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fg = primary
        ? const Color(0xFF3F6BFF)
        : (dark ? Colors.white : const Color(0xFF1A1A1A));
    final border = primary
        ? const Color(0xFFA9BDFF)
        : (dark ? const Color(0xFF343945) : const Color(0xFFDADCE2));
    final bg = primary
        ? (dark ? const Color(0xFF1B2547) : const Color(0xFFF7F9FF))
        : (dark ? const Color(0xFF1B1E25) : Colors.white);
    return Material(
      color: bg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: border, width: 1.2),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Container(
          height: 24,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 13, color: fg),
              const SizedBox(width: 3),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 104),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: fg,
                  ),
                ),
              ),
              const SizedBox(width: 1),
              Icon(Icons.chevron_right, size: 13, color: fg.withOpacity(0.6)),
            ],
          ),
        ),
      ),
    );
  }
}

/// 圆角输入条里的圆形图标按钮（相机 / 语音 / 发送 / 停止）。
class _RoundIconButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final bool outlined;
  final Color? color;
  const _RoundIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.outlined = false,
    this.color,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fg = onTap == null
        ? (dark ? Colors.white24 : const Color(0xFFC4C4C8))
        : (color ?? (dark ? Colors.white : const Color(0xFF1A1A1A)));
    final shape = outlined
        ? CircleBorder(
            side: BorderSide(
              color: onTap == null
                  ? (dark ? const Color(0xFF333741) : const Color(0xFFE5E5E9))
                  : (dark ? Colors.white70 : const Color(0xFF1A1A1A)),
              width: 1.6,
            ),
          )
        : const CircleBorder();
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.transparent,
        shape: shape,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          customBorder: shape,
          child: SizedBox(
            width: 28,
            height: 28,
            child: Icon(icon, size: 16, color: fg),
          ),
        ),
      ),
    );
  }
}

/// 分层轨迹条目：思考 / 旁白 / 工具调用 / 系统提示。
class _TrajectoryEntry extends StatefulWidget {
  final Map<String, dynamic> entry;
  const _TrajectoryEntry({super.key, required this.entry});

  @override
  State<_TrajectoryEntry> createState() => _TrajectoryEntryState();
}

class _TrajectoryEntryState extends State<_TrajectoryEntry> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final e = widget.entry;
    final kind = (e['kind'] ?? '').toString();
    final output = (e['output'] ?? '').toString();
    final args = (e['args'] ?? '').toString();
    final error = (e['error'] ?? '').toString();
    final summary = (e['summary'] ?? '').toString();
    final state = (e['state'] ?? '').toString();

    if (kind == 'say') {
      final t = output.trim();
      if (t.isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(t, style: const TextStyle(fontSize: 13.5, height: 1.45)),
      );
    }
    if (kind == 'think') {
      final t = output.trim();
      if (t.isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => setState(() => _open = !_open),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.bubble_chart_outlined,
                      size: 14,
                      color: Color(0xFF9A9A9A),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      _open ? '收起思考过程' : '思考过程',
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: Color(0xFF8C8C8C),
                      ),
                    ),
                    Icon(
                      _open
                          ? Icons.keyboard_arrow_up
                          : Icons.keyboard_arrow_down,
                      size: 16,
                      color: const Color(0xFF9A9A9A),
                    ),
                  ],
                ),
              ),
            ),
            if (_open)
              Padding(
                padding: const EdgeInsets.only(left: 20, top: 2),
                child: Text(
                  t,
                  style: const TextStyle(
                    fontSize: 12.5,
                    color: Color(0xFF9A9A9A),
                    height: 1.45,
                  ),
                ),
              ),
          ],
        ),
      );
    }

    if (kind == 'tool' || kind == 'subtool') {
      final name = (e['name'] ?? '工具').toString();
      final running = state == 'running';
      final failed = state == 'error';
      final body = [
        args,
        output,
        error,
      ].where((x) => x.trim().isNotEmpty).join('\n');
      final subtitle = summary.isNotEmpty
          ? summary
          : args.replaceAll('\n', ' ');
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Container(
          decoration: BoxDecoration(
            color: dark ? const Color(0xFF1B1E25) : const Color(0xFFF8F8FA),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: failed
                  ? const Color(0xFFFFD5D5)
                  : (dark ? const Color(0xFF2C3038) : const Color(0xFFEBEBEF)),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              InkWell(
                borderRadius: BorderRadius.circular(10),
                onTap: body.isEmpty
                    ? null
                    : () => setState(() => _open = !_open),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
                  child: Row(
                    children: [
                      if (running)
                        const SizedBox(
                          width: 13,
                          height: 13,
                          child: CircularProgressIndicator(strokeWidth: 1.8),
                        )
                      else
                        Icon(
                          failed ? Icons.error_outline : Icons.build_outlined,
                          size: 14,
                          color: failed
                              ? const Color(0xFFE5484D)
                              : const Color(0xFF7A7A7A),
                        ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          subtitle.isEmpty ? name : '$name · $subtitle',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: dark
                                ? Colors.white70
                                : const Color(0xFF555555),
                          ),
                        ),
                      ),
                      if (body.isNotEmpty)
                        Icon(
                          _open
                              ? Icons.keyboard_arrow_up
                              : Icons.keyboard_arrow_down,
                          size: 16,
                          color: const Color(0xFF9A9A9A),
                        ),
                    ],
                  ),
                ),
              ),
              if (_open && body.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                  child: SelectableText(
                    body,
                    style: const TextStyle(
                      fontSize: 11.5,
                      height: 1.4,
                      fontFamily: 'monospace',
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    }

    final text = [summary, output].where((x) => x.trim().isNotEmpty).join('\n');
    if (text.trim().isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text(
        text,
        style: const TextStyle(
          fontSize: 11.5,
          color: Color(0xFF9A9A9A),
          height: 1.4,
        ),
      ),
    );
  }
}

/// 正在流式生成的工具调用参数卡片。
class _LiveToolCard extends StatelessWidget {
  final String name;
  final String args;
  const _LiveToolCard({required this.name, required this.args});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF1B1E25) : const Color(0xFFF8F8FA),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: dark ? const Color(0xFF2C3038) : const Color(0xFFEBEBEF),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const SizedBox(
                width: 13,
                height: 13,
                child: CircularProgressIndicator(strokeWidth: 1.8),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Text(
                  name.isEmpty ? '正在准备工具调用…' : '正在调用 $name…',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: dark ? Colors.white70 : const Color(0xFF555555),
                  ),
                ),
              ),
            ],
          ),
          if (args.trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                args,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 11.5,
                  height: 1.35,
                  fontFamily: 'monospace',
                ),
              ),
            ),
        ],
      ),
    );
  }
}

String _fmtClock(dynamic ts) {
  DateTime? d;
  if (ts is num) {
    d = DateTime.fromMillisecondsSinceEpoch(ts.toInt());
  } else if (ts is String && ts.isNotEmpty) {
    d = DateTime.tryParse(ts);
  }
  if (d == null) return '';
  final local = d.toLocal();
  final now = DateTime.now();
  String two(int v) => v.toString().padLeft(2, '0');
  final hm = '${two(local.hour)}:${two(local.minute)}';
  if (local.year == now.year &&
      local.month == now.month &&
      local.day == now.day)
    return hm;
  if (local.year == now.year) return '${local.month}月${local.day}日 $hm';
  return '${local.year}年${local.month}月${local.day}日 $hm';
}

void _copyText(BuildContext context, String text) {
  if (text.isEmpty) return;
  Clipboard.setData(ClipboardData(text: text));
  ScaffoldMessenger.maybeOf(context)?.showSnackBar(
    const SnackBar(
      content: Text('已复制'),
      duration: Duration(milliseconds: 1200),
    ),
  );
}

class _CopyButton extends StatelessWidget {
  final String text;
  const _CopyButton({required this.text});

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: '复制',
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _copyText(context, text),
        child: const Padding(
          padding: EdgeInsets.symmetric(horizontal: 5, vertical: 3),
          child: Icon(
            Icons.copy_outlined,
            size: 13.5,
            color: Color(0xFFA0A0A0),
          ),
        ),
      ),
    );
  }
}

/// 思考过程：默认收起，点开看全文。
class _Thought extends StatefulWidget {
  final String text;
  final bool initiallyOpen;
  const _Thought({required this.text, this.initiallyOpen = false});

  @override
  State<_Thought> createState() => _ThoughtState();
}

class _ThoughtState extends State<_Thought> {
  late bool _open = widget.initiallyOpen;

  @override
  Widget build(BuildContext context) {
    final t = widget.text.trim();
    if (t.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => setState(() => _open = !_open),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(
                    Icons.bubble_chart_outlined,
                    size: 14,
                    color: Color(0xFF9A9A9A),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    _open ? '收起思考过程' : '思考过程',
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: Color(0xFF8C8C8C),
                    ),
                  ),
                  Icon(
                    _open ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
                    size: 16,
                    color: const Color(0xFF9A9A9A),
                  ),
                ],
              ),
            ),
          ),
          if (_open)
            Padding(
              padding: const EdgeInsets.only(left: 20, top: 2),
              child: Text(
                t,
                style: const TextStyle(
                  fontSize: 12.5,
                  color: Color(0xFF9A9A9A),
                  height: 1.45,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 一条消息：按 role 分派——user / assistant / command / notice 各自一种画法。
class _Message extends StatelessWidget {
  final Map<String, dynamic> entry;
  final bool streaming;
  const _Message({required this.entry, this.streaming = false});

  @override
  Widget build(BuildContext context) {
    final role = (entry['role'] ?? '').toString();
    switch (role) {
      case 'user':
        return _UserMessage(entry: entry);
      case 'assistant':
        return _AssistantMessage(entry: entry, streaming: streaming);
      case 'command':
        return _CommandRow(entry: entry);
      case 'notice':
        return _NoticeCard(entry: entry);
      default:
        return _ProcessRow(role: role, text: (entry['text'] ?? '').toString());
    }
  }
}

/// 用户气泡：右侧浅蓝，带附件名、长文折叠、时间、复制。
class _UserMessage extends StatefulWidget {
  final Map<String, dynamic> entry;
  const _UserMessage({super.key, required this.entry});

  @override
  State<_UserMessage> createState() => _UserMessageState();
}

class _UserMessageState extends State<_UserMessage> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final entry = widget.entry;
    final text = (entry['text'] ?? '').toString().trim();
    final attachments = ((entry['attachments'] as List?) ?? const [])
        .whereType<Map>()
        .toList();
    if (text.isEmpty && attachments.isEmpty) return const SizedBox.shrink();
    final isLong = text.length > 500;
    final shown = isLong && !_expanded ? text.substring(0, 500) : text;
    final ts = _fmtClock(entry['timestamp']);
    final interrupted = entry['interrupted'] == true;

    return Padding(
      padding: const EdgeInsets.only(bottom: 10, left: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: dark ? const Color(0xFF2B3350) : const Color(0xFFEFF2FF),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (attachments.isNotEmpty)
                  Padding(
                    padding: EdgeInsets.only(bottom: text.isEmpty ? 0 : 6),
                    child: Wrap(
                      alignment: WrapAlignment.end,
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final a in attachments)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: dark
                                  ? const Color(0xFF3A4260)
                                  : Colors.white,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  (a['kind'] ?? '').toString() == 'image' ||
                                          (a['mediaType'] ?? '')
                                              .toString()
                                              .startsWith('image')
                                      ? Icons.image_outlined
                                      : Icons.attach_file,
                                  size: 13,
                                  color: dark
                                      ? Colors.white70
                                      : const Color(0xFF4B5563),
                                ),
                                const SizedBox(width: 4),
                                ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    maxWidth: 150,
                                  ),
                                  child: Text(
                                    (a['name'] ?? '附件').toString(),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(fontSize: 11.5),
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                if (text.isNotEmpty)
                  SelectableText(
                    shown,
                    style: const TextStyle(fontSize: 15, height: 1.45),
                  ),
                if (isLong)
                  GestureDetector(
                    onTap: () => setState(() => _expanded = !_expanded),
                    child: Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        _expanded ? '收起' : '展开全文',
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: Color(0xFF4D6BFE),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 3),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (interrupted)
                const Padding(
                  padding: EdgeInsets.only(right: 6),
                  child: Text(
                    '已中断',
                    style: TextStyle(
                      fontSize: 11,
                      color: Color(0xFFB7791F),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              if (ts.isNotEmpty)
                Text(
                  ts,
                  style: const TextStyle(
                    fontSize: 11,
                    color: Color(0xFFA0A0A0),
                  ),
                ),
              if (text.isNotEmpty) _CopyButton(text: text),
            ],
          ),
        ],
      ),
    );
  }
}

/// AI 回答：正文 markdown + 复制/时间脚注；被停掉时标「已中断」。
class _AssistantMessage extends StatelessWidget {
  final Map<String, dynamic> entry;
  final bool streaming;
  const _AssistantMessage({required this.entry, this.streaming = false});

  @override
  Widget build(BuildContext context) {
    final text = (entry['text'] ?? '').toString().trim();
    if (text.isEmpty && !streaming) return const SizedBox.shrink();
    final interrupted = entry['interrupted'] == true;
    final ts = _fmtClock(entry['timestamp']);
    return Padding(
      padding: const EdgeInsets.only(bottom: 16, right: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (text.isNotEmpty)
            MarkdownView(text, fontSize: 15.5, streaming: streaming),
          if (streaming)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: SizedBox(
                width: 44,
                child: LinearProgressIndicator(minHeight: 2),
              ),
            ),
          if (!streaming)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                children: [
                  if (interrupted)
                    const Padding(
                      padding: EdgeInsets.only(right: 6),
                      child: Text(
                        '已中断',
                        style: TextStyle(
                          fontSize: 11,
                          color: Color(0xFFB7791F),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  if (text.isNotEmpty) _CopyButton(text: text),
                  if (ts.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(left: 2),
                      child: Text(
                        ts,
                        style: const TextStyle(
                          fontSize: 11,
                          color: Color(0xFFA0A0A0),
                        ),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// 官方风格的一轮 AI 回复：
/// 顶部「已完成，用时 X 秒 ⌄」折叠状态条（展开看思考/工具过程）→ 干净正文 → 底部工具栏
/// （复制 / 赞 / 踩 / 分支分享 / token 用量 / 时间）。过程不再散落在回复后面。
class _OfficialTurn extends StatefulWidget {
  final Map<String, dynamic> entry;
  final Map<String, dynamic>? group;
  final List<Map<String, dynamic>> liveEntries;
  final String? userText;
  final Object? previousUserTimestamp;

  const _OfficialTurn({
    super.key,
    required this.entry,
    this.group,
    this.liveEntries = const [],
    this.userText,
    this.previousUserTimestamp,
  });

  @override
  State<_OfficialTurn> createState() => _OfficialTurnState();
}

class _OfficialTurnState extends State<_OfficialTurn> {
  bool _open = false;
  bool _loading = false;
  List<Map<String, dynamic>>? _fetched;
  int _vote = 0; // 0 未选，1 赞，2 踩（本机视觉反馈）

  List<Map<String, dynamic>> _allEntries() {
    final gEntries = widget.group?['entries'];
    if (gEntries is List && gEntries.isNotEmpty) {
      return gEntries
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList();
    }
    if (widget.liveEntries.isNotEmpty) return widget.liveEntries;
    return _fetched ?? const [];
  }

  int? _durationSeconds() {
    final started = (widget.group?['startedAt'] as num?)?.toInt();
    final ended = (widget.group?['endedAt'] as num?)?.toInt();
    int? ms;
    if (started != null && ended != null && ended >= started) {
      ms = ended - started;
    } else {
      final u = (widget.previousUserTimestamp as num?)?.toInt();
      final a = (widget.entry['timestamp'] as num?)?.toInt();
      if (u != null && a != null && a >= u && a - u < 1800000) ms = a - u;
    }
    if (ms == null || ms <= 0) return null;
    final sec = (ms / 1000).round();
    return sec < 1 ? 1 : sec;
  }

  String? _tokenText() {
    final all = _allEntries();
    var sum = 0;
    var foundUsage = false;
    final tokensByStep = <String, int>{};
    var fallbackMax = 0;
    for (final e in all) {
      final u = e['usage'];
      if (u is Map) {
        final total = (u['total'] as num?)?.toInt();
        final inp = (u['input'] as num?)?.toInt() ?? 0;
        final outp = (u['output'] as num?)?.toInt() ?? 0;
        if (total != null || inp > 0 || outp > 0) {
          foundUsage = true;
          sum += total ?? (inp + outp);
        }
      }
      final tok = (e['tokens'] as num?)?.toInt();
      if (tok != null && tok > 0) {
        final stepKey =
            '${e['turn'] ?? ''}:${e['step'] ?? e['id'] ?? fallbackMax}';
        tokensByStep[stepKey] = tok;
      }
    }
    if (foundUsage && sum > 0) return _fmtTokenNum(sum);
    if (tokensByStep.isNotEmpty) {
      final t = tokensByStep.values.fold<int>(0, (a, b) => a + b);
      if (t > 0) return _fmtTokenNum(t);
    }
    if (fallbackMax > 0) return _fmtTokenNum(fallbackMax);
    return null;
  }

  static String _fmtTokenNum(int n) {
    if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(1)}M';
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(n >= 10000 ? 0 : 1)}K';
    return '$n';
  }

  Future<void> _toggle() async {
    final next = !_open;
    setState(() => _open = next);
    if (!next ||
        widget.group != null ||
        _fetched != null ||
        widget.liveEntries.isNotEmpty)
      return;
    final turn = (widget.entry['turn'] as num?)?.toInt();
    if (turn == null) return;
    final state = AppScope.of(context);
    setState(() => _loading = true);
    final list = await state.loadTurnEntries(turn);
    if (!mounted) return;
    setState(() {
      _loading = false;
      _fetched = list;
    });
  }

  Future<void> _showShareBranchSheet() async {
    FocusManager.instance.primaryFocus?.unfocus();
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.content_copy_outlined, size: 20),
              title: const Text('复制问答内容', style: TextStyle(fontSize: 14.5)),
              onTap: () => Navigator.of(ctx).pop('copy'),
            ),
            ListTile(
              leading: const Icon(Icons.call_split, size: 20),
              title: const Text('分叉出新会话', style: TextStyle(fontSize: 14.5)),
              onTap: () => Navigator.of(ctx).pop('fork'),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'copy') {
      final u = widget.userText?.trim() ?? '';
      final body = (widget.entry['text'] ?? '').toString().trim();
      final md = u.isEmpty ? body : '$u\n\n---\n\n$body';
      _copyText(context, md);
      return;
    }
    final state = AppScope.of(context);
    final sid = state.snap.boundSessionId;
    final api = state.api;
    if (sid == null || sid.isEmpty || api == null) return;
    try {
      await api.forkSession(sid);
      await state.refresh(silent: true);
      await state.loadAllSessions();
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(const SnackBar(content: Text('已分叉')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(const SnackBar(content: Text('分叉失败')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final text = (widget.entry['text'] ?? '').toString().trim();
    final interrupted =
        widget.entry['interrupted'] == true ||
        (widget.group?['state'] ?? '').toString() == 'stopped';
    final secs = _durationSeconds();
    final ts = _fmtClock(widget.entry['timestamp']);
    final tokStr = _tokenText();
    final muted = dark ? Colors.white54 : const Color(0xFF8C8C8C);
    final labelStyle = TextStyle(fontSize: 12.5, color: muted);

    final all = _allEntries();
    final proc = all
        .where(
          (e) => const {
            'think',
            'say',
            'tool',
            'subtool',
          }.contains((e['kind'] ?? '').toString()),
        )
        .toList();

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(6),
            onTap: _toggle,
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.only(bottom: 8, top: 2),
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(
                    color: dark
                        ? const Color(0xFF272A32)
                        : const Color(0xFFEFEFEF),
                  ),
                ),
              ),
              child: Row(
                children: [
                  if (interrupted)
                    const Text(
                      '已中断',
                      style: TextStyle(
                        fontSize: 12.5,
                        color: Color(0xFFB7791F),
                        fontWeight: FontWeight.w600,
                      ),
                    )
                  else
                    Flexible(
                      child: Text(
                        secs != null ? '已完成，用时 $secs 秒' : '已完成',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: labelStyle,
                      ),
                    ),
                  if (interrupted && secs != null)
                    Text('，用时 $secs 秒', style: labelStyle),
                  const SizedBox(width: 2),
                  Icon(
                    _open ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
                    size: 17,
                    color: muted,
                  ),
                ],
              ),
            ),
          ),
          if (_open)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: _loading
                  ? Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Text(
                        '正在读取过程…',
                        style: TextStyle(fontSize: 11.5, color: muted),
                      ),
                    )
                  : proc.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        '无过程记录',
                        style: TextStyle(fontSize: 11.5, color: muted),
                      ),
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (var i = 0; i < proc.length; i++)
                          _TrajectoryEntry(
                            key: ValueKey('pe-${proc[i]['id'] ?? i}'),
                            entry: proc[i],
                          ),
                      ],
                    ),
            ),
          if (text.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: MarkdownView(text, fontSize: 15.5),
            ),
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              children: [
                _TurnActionButton(
                  icon: Icons.copy_outlined,
                  tooltip: '复制',
                  onTap: text.isEmpty ? null : () => _copyText(context, text),
                ),
                _TurnActionButton(
                  icon: _vote == 1
                      ? Icons.thumb_up_alt_rounded
                      : Icons.thumb_up_alt_outlined,
                  active: _vote == 1,
                  tooltip: '赞',
                  onTap: () => setState(() => _vote = _vote == 1 ? 0 : 1),
                ),
                _TurnActionButton(
                  icon: _vote == 2
                      ? Icons.thumb_down_alt_rounded
                      : Icons.thumb_down_alt_outlined,
                  active: _vote == 2,
                  tooltip: '踩',
                  onTap: () => setState(() => _vote = _vote == 2 ? 0 : 2),
                ),
                _TurnActionButton(
                  icon: Icons.call_split,
                  tooltip: '分享或分支',
                  onTap: _showShareBranchSheet,
                ),
                const Spacer(),
                if (tokStr != null)
                  Flexible(
                    child: Text(
                      '用量 $tokStr tok',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.right,
                      style: TextStyle(fontSize: 11, color: muted),
                    ),
                  ),
                if (ts.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(left: 10),
                    child: Text(
                      ts,
                      style: TextStyle(fontSize: 11, color: muted),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _TurnActionButton extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final bool active;

  const _TurnActionButton({
    required this.icon,
    required this.tooltip,
    this.onTap,
    this.active = false,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final color = active
        ? const Color(0xFF4D6BFE)
        : (dark ? Colors.white60 : const Color(0xFF8C8C8C));
    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: SizedBox(
          width: 30,
          height: 30,
          child: Icon(
            icon,
            size: 17,
            color: onTap == null ? color.withOpacity(0.4) : color,
          ),
        ),
      ),
    );
  }
}

/// 正在运行的一轮：官方内联运行状态条（转圈 + 阶段 + mm:ss 计时 + 停止）+ 实时过程 + 流式正文。
class _LiveRunningBlock extends StatefulWidget {
  final String stage;
  final int elapsedSeconds;
  final List<Map<String, dynamic>> processEntries;
  final String liveToolName;
  final String liveToolArgs;
  final String? thought;
  final String liveText;
  final VoidCallback onStop;

  const _LiveRunningBlock({
    required this.stage,
    required this.elapsedSeconds,
    required this.processEntries,
    required this.liveToolName,
    required this.liveToolArgs,
    required this.thought,
    required this.liveText,
    required this.onStop,
  });

  @override
  State<_LiveRunningBlock> createState() => _LiveRunningBlockState();
}

class _LiveRunningBlockState extends State<_LiveRunningBlock> {
  /// 思考/工具过程默认折叠：过程每来一条都展开会把下面的正文顶得上下乱跳。
  bool _expanded = false;

  String _mmss(int s) {
    final m = (s ~/ 60).toString().padLeft(2, '0');
    final ss = (s % 60).toString().padLeft(2, '0');
    return '$m:$ss';
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final muted = dark ? Colors.white60 : const Color(0xFF7A7A7A);
    final processEntries = widget.processEntries;
    final liveToolName = widget.liveToolName;
    final liveToolArgs = widget.liveToolArgs;
    final thought = widget.thought;
    final liveText = widget.liveText;
    final stage = widget.stage;
    final elapsedSeconds = widget.elapsedSeconds;
    final onStop = widget.onStop;
    final hasProcess =
        processEntries.isNotEmpty ||
        (thought != null && thought.trim().isNotEmpty) ||
        liveToolName.isNotEmpty ||
        liveToolArgs.isNotEmpty;
    // 已有同名工具的轨迹卡时不再重复画实时参数卡，避免同一个工具名出现两遍。
    final showLiveToolCard =
        (liveToolName.isNotEmpty || liveToolArgs.isNotEmpty) &&
        !processEntries.any(
          (e) =>
              (e['name'] ?? '').toString() == liveToolName &&
              (e['kind'] ?? '') == 'tool',
        );

    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.only(bottom: 6, top: 2),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: dark
                      ? const Color(0xFF272A32)
                      : const Color(0xFFEFEFEF),
                ),
              ),
            ),
            child: Row(
              children: [
                const SizedBox(
                  width: 13,
                  height: 13,
                  child: CircularProgressIndicator(strokeWidth: 1.8),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${stage.isEmpty ? '正在运行…' : stage}  ${_mmss(elapsedSeconds)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12.5, color: muted),
                  ),
                ),
                TextButton(
                  onPressed: onStop,
                  style: TextButton.styleFrom(
                    foregroundColor: const Color(0xFFE5484D),
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(44, 28),
                  ),
                  child: const Text('停止', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
          ),
          if (hasProcess)
            InkWell(
              key: const ValueKey('live-process-toggle'),
              borderRadius: BorderRadius.circular(8),
              onTap: () => setState(() => _expanded = !_expanded),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      _expanded
                          ? Icons.keyboard_arrow_up
                          : Icons.keyboard_arrow_down,
                      size: 16,
                      color: muted,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      _expanded
                          ? '收起思考过程'
                          : '思考过程${processEntries.isNotEmpty ? ' · ${processEntries.length} 步' : ''}',
                      style: TextStyle(fontSize: 12.5, color: muted),
                    ),
                  ],
                ),
              ),
            ),
          if (_expanded) ...[
            const SizedBox(height: 4),
            for (final e in processEntries)
              _TrajectoryEntry(
                key: ValueKey('live-traj-${e['id'] ?? e.hashCode}'),
                entry: e,
              ),
            if (showLiveToolCard)
              _LiveToolCard(name: liveToolName, args: liveToolArgs),
            if (thought != null && thought.trim().isNotEmpty)
              _Thought(text: thought, initiallyOpen: true),
          ],
          if (liveText.trim().isNotEmpty)
            _Message(
              entry: {'role': 'assistant', 'text': liveText},
              streaming: true,
            ),
        ],
      ),
    );
  }
}

/// 系统动作行：斜杠指令（/compact 之类）不是谁说的话，单独一行灰底。
class _CommandRow extends StatelessWidget {
  final Map<String, dynamic> entry;
  const _CommandRow({required this.entry});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final name = (entry['name'] ?? '').toString().trim();
    final args = (entry['args'] ?? '').toString().trim();
    final kind = (entry['kind'] ?? '').toString();
    final text = (entry['text'] ?? '').toString().trim();
    final running = kind == 'running' || kind == 'pending';
    final failed =
        kind == 'error' ||
        kind == 'failed' ||
        kind == 'aborted' ||
        kind == 'cancelled';
    final label = name.isEmpty ? '指令' : '/$name${args.isEmpty ? '' : ' $args'}';
    final ts = _fmtClock(entry['timestamp']);
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF1B1D22) : const Color(0xFFF4F5F7),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: running
                ? const SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(strokeWidth: 1.6),
                  )
                : Icon(
                    failed ? Icons.error_outline : Icons.terminal,
                    size: 15,
                    color: failed
                        ? const Color(0xFFE5484D)
                        : const Color(0xFF9A9A9A),
                  ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 12.5,
                    color: dark ? Colors.white70 : const Color(0xFF3C3C3C),
                  ),
                ),
                if (text.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: SelectableText(
                      text,
                      style: TextStyle(
                        fontSize: 11.5,
                        height: 1.4,
                        color: failed
                            ? const Color(0xFFE5484D)
                            : (dark ? Colors.white54 : const Color(0xFF7A7A7A)),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (ts.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 6),
              child: Text(
                ts,
                style: const TextStyle(
                  fontSize: 10.5,
                  color: Color(0xFFA8A8A8),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 子智能体完工通知卡：收起只显示标题，点开看正文。
class _NoticeCard extends StatefulWidget {
  final Map<String, dynamic> entry;
  const _NoticeCard({required this.entry});

  @override
  State<_NoticeCard> createState() => _NoticeCardState();
}

class _NoticeCardState extends State<_NoticeCard> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final entry = widget.entry;
    final sid = (entry['senderSessionId'] ?? '').toString();
    final who = sid.length > 14 ? '${sid.substring(0, 14)}…' : sid;
    final ts = _fmtClock(entry['timestamp']);
    final summary = (entry['summary'] ?? '').toString().trim();
    final text = (entry['text'] ?? '').toString().trim();
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF1B1D22) : const Color(0xFFF7F8FA),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: dark ? const Color(0xFF2E323A) : const Color(0xFFE8E9EE),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => setState(() => _open = !_open),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
              child: Row(
                children: [
                  const Icon(
                    Icons.hub_outlined,
                    size: 15,
                    color: Color(0xFF4D6BFE),
                  ),
                  const SizedBox(width: 6),
                  const Text(
                    '子智能体完工',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (who.isNotEmpty) ...[
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        who,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11,
                          color: Color(0xFF8C8C8C),
                        ),
                      ),
                    ),
                  ],
                  if (ts.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: Text(
                        ts,
                        style: const TextStyle(
                          fontSize: 10.5,
                          color: Color(0xFFA8A8A8),
                        ),
                      ),
                    ),
                  const Spacer(),
                  Icon(
                    _open ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
                    size: 16,
                    color: const Color(0xFF9A9A9A),
                  ),
                ],
              ),
            ),
          ),
          if (_open && (summary.isNotEmpty || text.isNotEmpty))
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
              child: SelectableText(
                text.isNotEmpty ? text : summary,
                style: TextStyle(
                  fontSize: 12.5,
                  height: 1.45,
                  color: dark ? Colors.white70 : const Color(0xFF555555),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 其它未知 role 的过程文本兜底。
class _ProcessRow extends StatelessWidget {
  final String role;
  final String text;
  const _ProcessRow({required this.role, required this.text});

  @override
  Widget build(BuildContext context) {
    final t = text.trim();
    if (t.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            role,
            style: const TextStyle(fontSize: 11, color: Color(0xFFB0B0B0)),
          ),
          const SizedBox(height: 2),
          SelectableText(
            t,
            style: const TextStyle(
              fontSize: 12.5,
              height: 1.45,
              color: Color(0xFF8C8C8C),
            ),
          ),
        ],
      ),
    );
  }
}

/// 待办条：收起显示 进度 + 当前在做的那条；点开列出全部。
class _TodoBar extends StatefulWidget {
  final List<Map<String, dynamic>> items;
  final int total;
  final int done;
  const _TodoBar({
    super.key,
    required this.items,
    required this.total,
    required this.done,
  });

  @override
  State<_TodoBar> createState() => _TodoBarState();
}

class _TodoBarState extends State<_TodoBar> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final total = widget.total > widget.items.length
        ? widget.total
        : widget.items.length;
    final current = widget.items
        .where((e) => (e['status'] ?? '').toString() == 'in_progress')
        .map((e) => (e['text'] ?? '').toString().trim())
        .firstWhere((t) => t.isNotEmpty, orElse: () => '');
    return Material(
      color: dark ? const Color(0xFF1A1D23) : const Color(0xFFF6F9F6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            onTap: () => setState(() => _open = !_open),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
              child: Row(
                children: [
                  const Icon(
                    Icons.checklist,
                    size: 15,
                    color: Color(0xFF22A06B),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    '待办 ${widget.done}/$total',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF22A06B),
                    ),
                  ),
                  if (current.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        current,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: dark
                              ? Colors.white70
                              : const Color(0xFF4B4B4B),
                        ),
                      ),
                    ),
                  ] else
                    const Spacer(),
                  Icon(
                    _open ? Icons.keyboard_arrow_up : Icons.keyboard_arrow_down,
                    size: 16,
                    color: const Color(0xFF9A9A9A),
                  ),
                ],
              ),
            ),
          ),
          if (_open)
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 170),
              child: widget.items.isEmpty
                  ? const Padding(
                      padding: EdgeInsets.fromLTRB(14, 0, 14, 8),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          '暂无待办',
                          style: TextStyle(
                            fontSize: 12,
                            color: Color(0xFF9A9A9A),
                          ),
                        ),
                      ),
                    )
                  : ListView(
                      shrinkWrap: true,
                      padding: const EdgeInsets.only(bottom: 8),
                      children: [
                        for (final it in widget.items)
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 3,
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(
                                  switch ((it['status'] ?? '').toString()) {
                                    'completed' => Icons.check_circle,
                                    'in_progress' =>
                                      Icons.radio_button_unchecked,
                                    _ => Icons.circle_outlined,
                                  },
                                  size: 14,
                                  color: switch ((it['status'] ?? '')
                                      .toString()) {
                                    'completed' => const Color(0xFF22A06B),
                                    'in_progress' => const Color(0xFF4D6BFE),
                                    _ => const Color(0xFFB0B0B0),
                                  },
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    (it['text'] ?? '').toString(),
                                    style: TextStyle(
                                      fontSize: 12,
                                      height: 1.35,
                                      color:
                                          (it['status'] ?? '').toString() ==
                                              'completed'
                                          ? const Color(0xFF9A9A9A)
                                          : (dark
                                                ? Colors.white70
                                                : const Color(0xFF333333)),
                                      decoration:
                                          (it['status'] ?? '').toString() ==
                                              'completed'
                                          ? TextDecoration.lineThrough
                                          : null,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
            ),
        ],
      ),
    );
  }
}

/// 子智能体面板：这一轮电脑派生出来的子任务，在跑的可以停。
class _SubagentsSheet extends StatefulWidget {
  final AppState state;
  const _SubagentsSheet({required this.state});

  @override
  State<_SubagentsSheet> createState() => _SubagentsSheetState();
}

class _SubagentsSheetState extends State<_SubagentsSheet> {
  List<Map<String, dynamic>> _rows = [];
  bool _loading = true;
  String? _err;
  final Set<String> _stopping = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final api = widget.state.api;
    if (api == null) return;
    setState(() {
      _loading = true;
      _err = null;
    });
    try {
      final d = await api.subagents();
      final list = ((d['subagents'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList();
      if (mounted) {
        setState(() {
          _rows = list;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _err = e is DshException ? e.message : '$e';
          _loading = false;
        });
      }
    }
  }

  Future<void> _stop(String id, String mode) async {
    final api = widget.state.api;
    if (api == null || id.isEmpty) return;
    setState(() => _stopping.add(id));
    try {
      final r = await api.stopSubagent(id, mode: mode);
      final ok = r['ok'];
      if (ok == false && mounted) {
        ScaffoldMessenger.maybeOf(context)
            ?.showSnackBar(const SnackBar(content: Text('停止失败')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)
            ?.showSnackBar(const SnackBar(content: Text('停止失败')));
      }
    } finally {
      if (mounted) setState(() => _stopping.remove(id));
      await _load();
    }
  }

  String _fmtTokens(dynamic t) {
    if (t is! num) return '—';
    if (t >= 1000000) return '${(t / 1000000).toStringAsFixed(1)}M';
    if (t >= 1000) return '${(t / 1000).toStringAsFixed(1)}k';
    return '${t.toInt()}';
  }

  String _fmtDur(dynamic ms) {
    if (ms is! num) return '—';
    final s = (ms / 1000).round();
    if (s < 60) return '$s秒';
    final m = s ~/ 60;
    final ss = s % 60;
    if (m < 60) return '$m分${ss.toString().padLeft(2, '0')}秒';
    final h = m ~/ 60;
    final mm = m % 60;
    return '$h时${mm.toString().padLeft(2, '0')}分';
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return SafeArea(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 480),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 8, 4),
              child: Row(
                children: [
                  const Expanded(
                    child: Text(
                      '子智能体',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '刷新',
                    onPressed: _loading ? null : _load,
                    icon: const Icon(Icons.refresh, size: 20),
                  ),
                ],
              ),
            ),
            if (_loading)
              const Padding(
                padding: EdgeInsets.all(24),
                child: SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            else if (_err != null)
              Padding(
                padding: const EdgeInsets.all(20),
                child: Text('加载失败', style: const TextStyle(fontSize: 13)),
              )
            else if (_rows.isEmpty)
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 8, 20, 28),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    '暂无子智能体',
                    style: TextStyle(fontSize: 13, color: Color(0xFF8C8C8C)),
                  ),
                ),
              )
            else
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  padding: const EdgeInsets.only(bottom: 16),
                  children: [
                    for (final r in _rows)
                      Builder(
                        builder: (_) {
                          final id = (r['id'] ?? '').toString();
                          final label = (r['label'] ?? id).toString();
                          final mode = (r['mode'] ?? '').toString();
                          final running = r['running'] == true;
                          final done = r['lastTurnCompleted'] == true;
                          final diag = (r['diagnostic'] ?? '').toString();
                          final routing = r['routing'];
                          final routingText = routing is Map
                              ? routing.values
                                    .where((v) => v != null && '$v'.isNotEmpty)
                                    .join(' · ')
                              : (routing ?? '').toString();
                          final statusText = running
                              ? '在跑'
                              : (done ? '已结束' : '空闲');
                          final sub = [
                            mode == 'continuable'
                                ? '可续接'
                                : (mode.isEmpty ? '' : '一次性'),
                            statusText,
                            if (routingText.isNotEmpty) routingText,
                            if (diag.isNotEmpty) diag,
                          ].where((e) => e.isNotEmpty).join(' · ');
                          final dotColor = running
                              ? const Color(0xFF4D6BFE)
                              : (done
                                    ? const Color(0xFF22A06B)
                                    : const Color(0xFFB0B0B0));
                          final busy = _stopping.contains(id);
                          return Padding(
                            padding: const EdgeInsets.fromLTRB(20, 6, 12, 6),
                            child: Row(
                              children: [
                                Container(
                                  width: 8,
                                  height: 8,
                                  decoration: BoxDecoration(
                                    color: dotColor,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        label,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        sub,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: dark
                                              ? Colors.white60
                                              : const Color(0xFF8C8C8C),
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        '${_fmtTokens(r['tokens'])} tokens · ${_fmtDur(r['durationMs'])}',
                                        style: const TextStyle(
                                          fontSize: 11,
                                          color: Color(0xFFA0A0A0),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (running &&
                                    mode == 'continuable' &&
                                    id.isNotEmpty)
                                  TextButton(
                                    onPressed: busy
                                        ? null
                                        : () => _stop(id, mode),
                                    style: TextButton.styleFrom(
                                      foregroundColor: const Color(0xFFE5484D),
                                      visualDensity: VisualDensity.compact,
                                      minimumSize: const Size(44, 32),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                      ),
                                    ),
                                    child: busy
                                        ? const SizedBox(
                                            width: 12,
                                            height: 12,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 1.6,
                                            ),
                                          )
                                        : const Text(
                                            '停',
                                            style: TextStyle(fontSize: 12.5),
                                          ),
                                  ),
                              ],
                            ),
                          );
                        },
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

/// 电脑那头发来的「等你拍板」：工具审批给允许/拒绝，提问按题给选项/自己写。
/// 正文优先用 SSE question / approval 事件带下来的明细（`state.pendingDetail`），
/// `/pending` 清单只作兜底（它只有编号、工具名，没有题目正文和命令原文）。
class _PendingCard extends StatefulWidget {
  final Map<String, dynamic> item;
  const _PendingCard({super.key, required this.item});

  @override
  State<_PendingCard> createState() => _PendingCardState();
}

class _PendingCardState extends State<_PendingCard> {
  bool _busy = false;
  // 每道题：选中的选项文案、自己写的那句话
  final Map<int, Set<String>> _picked = {};
  final Map<int, TextEditingController> _custom = {};

  @override
  void dispose() {
    for (final c in _custom.values) {
      c.dispose();
    }
    super.dispose();
  }

  TextEditingController _customOf(int i) =>
      _custom.putIfAbsent(i, TextEditingController.new);

  @override
  Widget build(BuildContext context) {
    final state = AppScope.of(context);
    final item = widget.item;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final id = (item['id'] ?? '').toString();
    final detail = state.pendingDetail[id];
    final isApproval =
        (item['kind'] ?? '').toString() == 'approval' ||
        detail?.containsKey('toolName') == true;

    final card = Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF23262E) : const Color(0xFFFFF8E8),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: dark ? const Color(0xFF3A3F4A) : const Color(0xFFF5DDB0),
        ),
      ),
      child: isApproval
          ? _approval(context, state, item, detail, id)
          : _question(context, state, item, detail, id),
    );
    return card;
  }

  Widget _hint(String text) => Padding(
    padding: const EdgeInsets.only(top: 6),
    child: Text(
      text,
      style: const TextStyle(
        fontSize: 12,
        color: Color(0xFF8A8A8A),
        height: 1.45,
      ),
    ),
  );

  Widget _approval(
    BuildContext context,
    AppState state,
    Map<String, dynamic> item,
    Map<String, dynamic>? detail,
    String id,
  ) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final toolName = (detail?['toolName'] ?? item['toolName'] ?? '某个工具')
        .toString();
    final reason = (detail?['reason'] ?? item['reason'] ?? '').toString();
    final command = (detail?['command'] ?? '').toString();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(
              Icons.pan_tool_alt_outlined,
              size: 15,
              color: Color(0xFFB7791F),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                '「$toolName」请求权限',
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        if (reason.isNotEmpty) _hint(reason),
        if (command.isNotEmpty) ...[
          const SizedBox(height: 8),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: dark ? const Color(0xFF1B1D22) : const Color(0xFFF4F5F7),
              borderRadius: BorderRadius.circular(8),
            ),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SelectableText(
                command,
                style: const TextStyle(
                  fontFamily: 'monospace',
                  fontSize: 12,
                  height: 1.45,
                ),
              ),
            ),
          ),
        ],
        const SizedBox(height: 10),
        Row(
          children: [
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF4D6BFE),
              ),
              onPressed: _busy || id.isEmpty
                  ? null
                  : () async {
                      setState(() => _busy = true);
                      await state.decidePending(id, allow: true);
                      if (mounted) setState(() => _busy = false);
                    },
              child: const Text('允许一次'),
            ),
            const SizedBox(width: 8),
            OutlinedButton(
              onPressed: _busy || id.isEmpty
                  ? null
                  : () async {
                      setState(() => _busy = true);
                      await state.decidePending(id, allow: false);
                      if (mounted) setState(() => _busy = false);
                    },
              child: const Text('拒绝'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _question(
    BuildContext context,
    AppState state,
    Map<String, dynamic> item,
    Map<String, dynamic>? detail,
    String id,
  ) {
    final qs = ((detail?['questions'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => e.cast<String, dynamic>())
        .toList();
    if (qs.isEmpty) return _questionFallback(context, state, item, id);

    final answers = <Map<String, dynamic>>[];
    var canSend = true;
    for (var i = 0; i < qs.length; i++) {
      final picked = (_picked[i] ?? const <String>{}).toList();
      final custom = (_custom[i]?.text ?? '').trim();
      if (picked.isEmpty && custom.isEmpty) canSend = false;
      final one = <String, dynamic>{
        'id': (qs[i]['id'] ?? '').toString(),
        'selected': picked,
      };
      if (custom.isNotEmpty) one['custom'] = custom;
      answers.add(one);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            const Icon(Icons.help_outline, size: 15, color: Color(0xFFB7791F)),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                qs.length == 1 ? '等待回答' : '等待回答（${qs.length} 题）',
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        for (var i = 0; i < qs.length; i++) _questionBlock(context, i, qs[i]),
        const SizedBox(height: 10),
        Row(
          children: [
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF4D6BFE),
              ),
              onPressed: _busy || id.isEmpty || !canSend
                  ? null
                  : () async {
                      setState(() => _busy = true);
                      await state.answerPending(id, answers);
                      if (mounted) setState(() => _busy = false);
                    },
              child: const Text('发回电脑'),
            ),
            const SizedBox(width: 8),
            TextButton(
              onPressed: _busy || id.isEmpty
                  ? null
                  : () async {
                      setState(() => _busy = true);
                      await state.cancelPending(id);
                      if (mounted) setState(() => _busy = false);
                    },
              child: const Text('让电脑自己处理'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _questionFallback(
    BuildContext context,
    AppState state,
    Map<String, dynamic> item,
    String id,
  ) {
    // 断线期间错过了 question 事件：只剩 /pending 清单。单题带选项时清单里
    // 有 questionId + 选项文案，还能答；否则不装作能答，明说。
    final qid = (item['questionId'] ?? '').toString();
    final opts = ((item['options'] as List?) ?? const [])
        .map((e) => e.toString())
        .toList();
    if (qid.isNotEmpty && opts.isNotEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.help_outline, size: 15, color: Color(0xFFB7791F)),
              SizedBox(width: 6),
              Expanded(
                child: Text(
                  '等待选择',
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final label in opts)
                OutlinedButton(
                  onPressed: _busy || id.isEmpty
                      ? null
                      : () async {
                          setState(() => _busy = true);
                          await state.answerPending(id, [
                            {
                              'id': qid,
                              'selected': [label],
                            },
                          ]);
                          if (mounted) setState(() => _busy = false);
                        },
                  child: Text(label, style: const TextStyle(fontSize: 13)),
                ),
            ],
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Row(
          children: [
            Icon(Icons.help_outline, size: 15, color: Color(0xFFB7791F)),
            SizedBox(width: 6),
            Expanded(
              child: Text(
                '等待回答',
                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        TextButton(
          onPressed: _busy || id.isEmpty
              ? null
              : () async {
                  setState(() => _busy = true);
                  await state.cancelPending(id);
                  if (mounted) setState(() => _busy = false);
                },
          child: const Text('让电脑自己处理'),
        ),
      ],
    );
  }

  Widget _questionBlock(
    BuildContext context,
    int index,
    Map<String, dynamic> q,
  ) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final text =
        (q['question'] ??
                q['prompt'] ??
                q['text'] ??
                q['title'] ??
                '问题 ${index + 1}')
            .toString();
    final multi = q['multiSelect'] == true;
    final opts = ((q['options'] as List?) ?? [])
        .whereType<Map>()
        .map((e) => e.cast<String, dynamic>())
        .toList();
    final picked = _picked[index] ??= <String>{};

    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(text, style: const TextStyle(fontSize: 13.5, height: 1.5)),
          if (opts.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final o in opts)
                  _OptionChip(
                    label: (o['label'] ?? '').toString(),
                    description: (o['description'] ?? '').toString(),
                    selected: picked.contains((o['label'] ?? '').toString()),
                    dark: dark,
                    onTap: () {
                      final label = (o['label'] ?? '').toString();
                      setState(() {
                        if (multi) {
                          if (!picked.remove(label)) picked.add(label);
                        } else {
                          if (picked.contains(label)) {
                            picked.clear();
                          } else {
                            picked
                              ..clear()
                              ..add(label);
                          }
                        }
                        // 选了选项就清掉「自己写」——两个只留一个，不交含糊的答案
                        _customOf(index).clear();
                      });
                    },
                  ),
              ],
            ),
          ],
          const SizedBox(height: 8),
          TextField(
            controller: _customOf(index),
            style: const TextStyle(fontSize: 13),
            decoration: InputDecoration(
              isDense: true,
              hintText: '回答',
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 10,
                vertical: 9,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            onChanged: (v) => setState(() {
              if (v.trim().isNotEmpty) picked.clear();
            }),
          ),
        ],
      ),
    );
  }
}

class _OptionChip extends StatelessWidget {
  final String label;
  final String description;
  final bool selected;
  final bool dark;
  final VoidCallback onTap;
  const _OptionChip({
    required this.label,
    required this.description,
    required this.selected,
    required this.dark,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: selected
              ? const Color(0xFF4D6BFE)
              : (dark ? const Color(0xFF2B2F38) : Colors.white),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected
                ? const Color(0xFF4D6BFE)
                : (dark ? const Color(0xFF3A3F4A) : const Color(0xFFDFE3EA)),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: selected ? Colors.white : null,
              ),
            ),
            if (description.isNotEmpty)
              Text(
                description,
                style: TextStyle(
                  fontSize: 11.5,
                  color: selected ? Colors.white70 : const Color(0xFF8A8A8A),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 左侧抽屉：电脑上的全部会话。
///
/// 数据来自电脑的会话库（工作区 → 会话），不是插件进程在事件流里见过的几条；
/// 所以电脑重启过、几个月前的老会话、别的工作区的会话，这里都能翻到并点进去接着聊。
class _Dot extends StatelessWidget {
  final LinkState link;
  const _Dot({required this.link});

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

/// 重命名弹窗：controller 归弹窗自己持有，随弹窗销毁而销毁。
