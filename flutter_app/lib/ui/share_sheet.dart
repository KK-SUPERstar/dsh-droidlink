import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/api.dart';
import '../core/app_state.dart';
import 'home_shared.dart';

/// 会话分享：生成 DSH 的限时只读链接，复制发给别人；可随时停止分享。
Future<void> showShareSheet(
  BuildContext context,
  AppState state,
  String sessionId,
  String title,
) {
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    showDragHandle: true,
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: 560),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (_) => _ShareSheet(
      api: state.api,
      baseUrl: (state.account?.baseUrl ?? state.api?.baseUrl ?? ''),
      sessionId: sessionId,
      title: title,
    ),
  );
}

class _ShareSheet extends StatefulWidget {
  const _ShareSheet({
    required this.api,
    required this.baseUrl,
    required this.sessionId,
    required this.title,
  });

  final DshApi? api;
  final String baseUrl;
  final String sessionId;
  final String title;

  @override
  State<_ShareSheet> createState() => _ShareSheetState();
}

class _ShareSheetState extends State<_ShareSheet> {
  static const _ttlChoices = [60, 360, 1440];

  int _ttl = 60;
  String? _token;
  int _actualTtl = 60;
  bool _busy = false;
  bool _copied = false;
  String? _err;

  @override
  void initState() {
    super.initState();
    _create();
  }

  String get _link {
    final base = widget.baseUrl.replaceAll(RegExp(r'/+$'), '');
    return '$base/api/v1/share/view/${_token ?? ''}';
  }

  Future<void> _create({int? ttl}) async {
    final api = widget.api;
    if (api == null || _busy) return;
    final want = ttl ?? _ttl;
    setState(() {
      _ttl = want;
      _busy = true;
      _err = null;
      _copied = false;
    });
    final old = _token;
    if (old != null) {
      try {
        await api.shareRevoke(old);
      } catch (_) {
        /* 旧的失效失败不挡新生效 */
      }
    }
    try {
      final r = await api.shareCreate(widget.sessionId, ttlMinutes: want);
      if (!mounted) return;
      final token = (r['token'] ?? '').toString();
      if (token.isEmpty) throw DshException('BAD_RESPONSE', '生成失败');
      setState(() {
        _token = token;
        _actualTtl = (r['ttlMinutes'] as num?)?.toInt() ?? want;
        _busy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _token = null;
        _busy = false;
        _err = e is DshException ? e.message : '$e';
      });
    }
  }

  Future<void> _revoke() async {
    final api = widget.api;
    final token = _token;
    if (api == null || token == null || _busy) return;
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      await api.shareRevoke(token);
      if (!mounted) return;
      setState(() {
        _token = null;
        _busy = false;
        _copied = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _err = e is DshException ? e.message : '$e';
      });
    }
  }

  Future<void> _copy() async {
    if (_token == null) return;
    await Clipboard.setData(ClipboardData(text: _link));
    if (!mounted) return;
    setState(() => _copied = true);
    showToast(context, '链接已复制');
  }

  String _ttlLabel(int m) => m >= 1440 ? '24 小时' : (m >= 360 ? '6 小时' : '1 小时');

  String _expiryLabel() {
    final d = DateTime.now().add(Duration(minutes: _actualTtl));
    final hm =
        '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
    return '${d.month}月${d.day}日 $hm 到期';
  }

  @override
  Widget build(BuildContext context) {
    final secondary = Theme.of(context).brightness == Brightness.dark
        ? const Color(0xFFA7AEBA)
        : const Color(0xFF667085);
    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(
          left: 20,
          right: 20,
          bottom: 20 + MediaQuery.of(context).viewInsets.bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              '分享会话',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 4),
            Text(
              widget.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12.5, color: secondary),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                for (final m in _ttlChoices) ...[
                  Expanded(
                    child: ChoiceChip(
                      key: ValueKey('share-ttl-$m'),
                      label: Center(child: Text(_ttlLabel(m))),
                      selected: _ttl == m,
                      onSelected: _busy || _token == null
                          ? null
                          : (_) => _create(ttl: m),
                    ),
                  ),
                  if (m != _ttlChoices.last) const SizedBox(width: 8),
                ],
              ],
            ),
            const SizedBox(height: 14),
            if (_busy && _token == null)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 20),
                child: Center(child: CircularProgressIndicator()),
              )
            else if (_err != null && _token == null)
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '生成失败',
                    style: const TextStyle(color: Color(0xFFC0392B)),
                  ),
                  const SizedBox(height: 10),
                  FilledButton(
                    key: const ValueKey('share-retry'),
                    onPressed: _busy ? null : () => _create(),
                    child: const Text('重试'),
                  ),
                ],
              )
            else if (_token != null) ...[
              Container(
                padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                decoration: BoxDecoration(
                  color: Theme.of(context).brightness == Brightness.dark
                      ? const Color(0xFF22262E)
                      : const Color(0xFFF5F7FB),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: SelectableText(
                  _link,
                  key: const ValueKey('share-link'),
                  style: const TextStyle(fontSize: 12.5, height: 1.4),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                _expiryLabel(),
                style: TextStyle(fontSize: 11.5, color: secondary),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      key: const ValueKey('share-copy'),
                      onPressed: _busy ? null : _copy,
                      icon: Icon(
                        _copied ? Icons.check_rounded : Icons.copy_rounded,
                        size: 17,
                      ),
                      label: Text(_copied ? '已复制' : '复制链接'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  TextButton(
                    key: const ValueKey('share-revoke'),
                    onPressed: _busy ? null : _revoke,
                    child: const Text('停止分享'),
                  ),
                ],
              ),
              if (_err != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _err!,
                    style: const TextStyle(
                      color: Color(0xFFC0392B),
                      fontSize: 12,
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
