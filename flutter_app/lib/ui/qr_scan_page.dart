import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../core/api.dart';

class ScannedPairResult {
  final String raw;
  final String? baseUrl;
  ScannedPairResult({required this.raw, this.baseUrl});
}

class QrScanPage extends StatefulWidget {
  const QrScanPage({super.key});

  @override
  State<QrScanPage> createState() => _QrScanPageState();
}

class _QrScanPageState extends State<QrScanPage> {
  final MobileScannerController _controller = MobileScannerController(
    formats: const [BarcodeFormat.qrCode],
    autoStart: true,
  );
  StreamSubscription<BarcodeCapture>? _sub;
  bool _handled = false;
  bool _torch = false;
  String? _notice;
  Timer? _noticeTimer;

  @override
  void initState() {
    super.initState();
    _sub = _controller.barcodes.listen(_onBarcodes);
  }

  void _onBarcodes(BarcodeCapture capture) {
    if (_handled || !mounted) return;
    for (final code in capture.barcodes) {
      final raw = code.rawValue?.trim() ?? '';
      if (raw.isEmpty) continue;
      final grant = extractGrant(raw);
      if (grant == null) {
        _flashNotice('无效二维码');
        continue;
      }
      _handled = true;
      _noticeTimer?.cancel();
      _controller.stop();
      Navigator.of(context).pop(
        ScannedPairResult(raw: raw, baseUrl: extractBaseUrl(raw)),
      );
      return;
    }
  }

  void _flashNotice(String text) {
    _noticeTimer?.cancel();
    setState(() => _notice = text);
    _noticeTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _notice = null);
    });
  }

  Future<void> _toggleTorch() async {
    try {
      await _controller.toggleTorch();
      if (mounted) setState(() => _torch = !_torch);
    } catch (_) {
      _flashNotice('不支持闪光灯');
    }
  }

  @override
  void dispose() {
    _noticeTimer?.cancel();
    _sub?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: const Text('扫码配对'),
        actions: [
          IconButton(
            tooltip: _torch ? '关闭手电筒' : '打开手电筒',
            onPressed: _toggleTorch,
            icon: Icon(_torch ? Icons.flash_on : Icons.flash_off),
          ),
        ],
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          MobileScanner(
            controller: _controller,
            errorBuilder: (context, error) => Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.no_photography_outlined, color: Colors.white70, size: 48),
                    const SizedBox(height: 16),
                    Text(
                      '无法打开相机',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.white70),
                    ),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: () => _controller.start(),
                      child: const Text('重试'),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Center(
            child: Container(
              width: 260,
              height: 260,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: Colors.white, width: 3),
              ),
            ),
          ),
          Positioned(
            left: 24,
            right: 24,
            bottom: 48,
            child: Column(
              children: [
                if (_notice != null) ...[
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(
                      color: const Color(0xDDE53935),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(_notice!, style: const TextStyle(color: Colors.white)),
                  ),
                  const SizedBox(height: 12),
                ],
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: const Text(
                    '对准二维码',
                    style: TextStyle(color: Colors.white, fontSize: 15),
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
