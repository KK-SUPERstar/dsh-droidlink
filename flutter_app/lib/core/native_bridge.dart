import 'package:flutter/services.dart';

/// 安卓原生桥接：桌面快捷方式与本地生物识别。
class NativeBridge {
  static const _pin = MethodChannel('dsh/pin_shortcut');
  static const _bio = MethodChannel('dsh/biometric');
  static const _window = MethodChannel('dsh/window');
  static bool _pinListening = false;
  static void Function(String sessionId)? _onShortcutSession;

  /// 监听运行中点击桌面快捷方式（冷启动用 consumePendingSessionId 补齐）。
  static void listenShortcut(void Function(String sessionId) onSession) {
    _onShortcutSession = onSession;
    if (_pinListening) return;
    _pinListening = true;
    _pin.setMethodCallHandler((call) async {
      if (call.method == 'shortcutOpened') {
        final id = (call.arguments ?? '').toString();
        if (id.isNotEmpty) _onShortcutSession?.call(id);
      }
      return null;
    });
  }

  /// 把当前会话钉到桌面。返回是否成功（安卓 7.1+；老系统返回 false）。
  static Future<bool> pinChatShortcut({
    required String sessionId,
    required String title,
  }) async {
    if (sessionId.isEmpty) return false;
    try {
      final ok = await _pin.invokeMethod<bool>('pinChatShortcut', {
        'sessionId': sessionId,
        'title': title,
      });
      return ok ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// 启动时问一句：桌面快捷方式是不是带了一个会话回来；读完就清掉。
  static Future<String?> consumePendingSessionId() async {
    try {
      final id = await _pin.invokeMethod<String>('getPendingSessionId');
      if (id == null || id.isEmpty) return null;
      return id;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// 把安卓窗口背景同步成 Flutter 当前主题底色，避免恢复/转场时露出白底或纯黑。
  static Future<void> setWindowBackground(int argb) async {
    try {
      await _window.invokeMethod<void>('setBackgroundColor', argb);
    } on PlatformException {
      // 老版本或非安卓宿主没有这个通道时忽略，不影响页面。
    } on MissingPluginException {
      // 同上。
    }
  }

  /// 这台手机能不能做生物识别（指纹/面纹/设备凭据）。
  static Future<bool> biometricAvailable() async {
    try {
      return await _bio.invokeMethod<bool>('isAvailable') ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  /// 弹一次系统生物识别；成功回 true，取消/失败回 false。
  static Future<bool> biometricAuthenticate({String reason = '验证后打开这条聊天'}) async {
    try {
      return await _bio.invokeMethod<bool>('authenticate', {'reason': reason}) ?? false;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }
}