import 'dart:io' show Platform;

import 'package:flutter/services.dart';

/// 任务输出完成的 App 推送（安卓系统通知）。
///
/// 目前走的是应用内的系统通知通道：App 的 SSE 连接收到「回复完成」事件时，
/// 如果 App 在后台或不在对话页，就通过原生 NotificationManager 发一条系统通知。
/// 手机上不需要 Firebase 凭据，也不会上传聊天内容到第三方推送服务。
class NotificationService {
  static const MethodChannel _ch = MethodChannel('dsh/native_notifications');

  /// 测试钩子：设置后由测试接管通知展示，不碰平台通道。
  static Future<void> Function(String title, String body, String sessionId)?
  debugOnShow;

  static Future<void> requestPermission() async {
    if (!Platform.isAndroid) return;
    try {
      await _ch.invokeMethod('requestPermission');
    } catch (_) {
      // 老安卓或测试环境没有这个通道：不影响聊天本身。
    }
  }

  static Future<bool> notificationsEnabled() async {
    if (!Platform.isAndroid) return true;
    try {
      final v = await _ch.invokeMethod<bool>('areNotificationsEnabled');
      return v ?? true;
    } catch (_) {
      return true;
    }
  }

  static Future<void> showTaskDone({
    required String title,
    required String body,
    String sessionId = '',
  }) async {
    final clean = body.trim();
    if (clean.isEmpty) return;
    final hook = debugOnShow;
    if (hook != null) {
      await hook(title, clean, sessionId);
      return;
    }
    if (!Platform.isAndroid) return;
    try {
      await _ch.invokeMethod('notify', {
        'title': title,
        'body': clean.length > 600 ? '${clean.substring(0, 600)}…' : clean,
        'sessionId': sessionId,
      });
    } catch (_) {
      // 没有通知权限或通道不可用时不打扰当前界面。
    }
  }
}
