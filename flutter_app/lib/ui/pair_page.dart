import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/api.dart';
import '../main.dart';
import 'qr_scan_page.dart';

class PairPage extends StatefulWidget {
  const PairPage({super.key});

  @override
  State<PairPage> createState() => _PairPageState();
}

class _PairPageState extends State<PairPage> {
  final _linkCtrl = TextEditingController();
  final _baseCtrl = TextEditingController();
  final _nameCtrl = TextEditingController(text: '我的手机');
  bool _busy = false;
  String? _error;
  @override
  void initState() {
    super.initState();
    // 上一次连过的地址：重配时不用再抄一遍
    SharedPreferences.getInstance().then((prefs) {
      final last = prefs.getString('dsh.lastBase');
      if (last != null &&
          last.isNotEmpty &&
          mounted &&
          _baseCtrl.text.isEmpty) {
        setState(() => _baseCtrl.text = last);
      }
    });
  }

  @override
  void dispose() {
    _linkCtrl.dispose();
    _baseCtrl.dispose();
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (text.isEmpty) return;
    _linkCtrl.text = text;
    final base = extractBaseUrl(text);
    if (base != null && _baseCtrl.text.trim().isEmpty) _baseCtrl.text = base;
  }

  bool _isPrivateOrigin(String? base) {
    if (base == null) return true;
    final u = Uri.tryParse(base);
    final h = u?.host ?? '';
    return h.startsWith('192.168.') ||
        h.startsWith('10.') ||
        h.startsWith('172.') ||
        h == '127.0.0.1' ||
        h == 'localhost';
  }

  Future<void> _scan() async {
    final result = await Navigator.of(context).push<ScannedPairResult>(
      MaterialPageRoute(builder: (_) => const QrScanPage()),
    );
    if (result == null || !mounted) return;
    setState(() {
      _linkCtrl.text = result.raw;
      // 如果当前已经有公网地址，而二维码里是局域网地址，不强行覆盖公网地址；
      // 只有地址框为空、或二维码里本身也是公网地址时才自动带出。
      if (result.baseUrl != null &&
          (_baseCtrl.text.trim().isEmpty ||
              !_isPrivateOrigin(result.baseUrl))) {
        _baseCtrl.text = result.baseUrl!;
      }
      _error = null;
    });
    await _submit();
  }

  Future<void> _submit() async {
    final state = AppScope.of(context);
    final raw = _linkCtrl.text.trim();
    final base = _baseCtrl.text.trim().isNotEmpty
        ? _baseCtrl.text.trim()
        : extractBaseUrl(raw);

    // 先分清「粘错了一段」和「码真的过期了」——两种情况给的话不一样，
    // 否则用户会拿着一条还能用的码反复重扫。
    if (looksLikeE2eeFragment(raw)) {
      setState(() => _error = '无效链接');
      return;
    }
    final grant = extractGrant(raw);
    if (grant == null) {
      setState(() => _error = '无效链接');
      return;
    }
    if (base == null) {
      setState(() => _error = '缺少电脑地址');
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await state.pair(
        baseUrl: base,
        grant: grant,
        name: _nameCtrl.text.trim(),
      );
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('dsh.lastBase', base);
    } catch (_) {
      setState(() => _error = '无效链接');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 40, 20, 24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '连一台电脑',
                style: theme.textTheme.headlineMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 28),
              TextField(
                controller: _linkCtrl,
                minLines: 1,
                maxLines: 3,
                decoration: const InputDecoration(labelText: '配对链接或配对码'),
                onChanged: (v) {
                  final base = extractBaseUrl(v);
                  if (base != null && _baseCtrl.text.trim().isEmpty) {
                    _baseCtrl.text = base;
                  }
                },
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.tonalIcon(
                      onPressed: _busy ? null : _scan,
                      icon: const Icon(Icons.qr_code_scanner, size: 20),
                      label: const Text('扫码配对'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _paste,
                      icon: const Icon(Icons.content_paste, size: 18),
                      label: const Text('粘贴链接'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              TextField(
                controller: _baseCtrl,
                decoration: const InputDecoration(labelText: '电脑地址'),
                keyboardType: TextInputType.url,
              ),
              const SizedBox(height: 20),
              TextField(
                controller: _nameCtrl,
                decoration: const InputDecoration(labelText: '设备名称'),
              ),
              if (_error != null) ...[
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFDECEC),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    _error!,
                    style: const TextStyle(color: Color(0xFFC0392B)),
                  ),
                ),
              ],
              const SizedBox(height: 28),
              SizedBox(
                width: double.infinity,
                height: 52,
                child: FilledButton(
                  onPressed: _busy ? null : _submit,
                  child: _busy
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('配对'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
