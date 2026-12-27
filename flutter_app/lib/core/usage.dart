import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// 这台手机用掉了多少——**只统计经过这台手机的量**，不是整台电脑的量。
///
/// 为什么要单算一份：服务端的上下文用量（`/mini/api/models` 的 context）是
/// 「这条会话现在占了多少窗口」，回答不了「我今天总共发了多少、用了多少字」。
/// 两个数各有各的用处，不能混着编。
class UsageMeter {
  static const _key = 'dsh.usage.v1';

  DateTime day;
  int todayMessages;
  int todayChars;
  int totalMessages;
  int totalChars;
  int toolCalls;
  DateTime? firstSeen;

  UsageMeter({
    required this.day,
    this.todayMessages = 0,
    this.todayChars = 0,
    this.totalMessages = 0,
    this.totalChars = 0,
    this.toolCalls = 0,
    this.firstSeen,
  });

  static UsageMeter blank() => UsageMeter(day: DateTime.now());

  Map<String, dynamic> toJson() => {
        'day': _dayKey(day),
        'todayMessages': todayMessages,
        'todayChars': todayChars,
        'totalMessages': totalMessages,
        'totalChars': totalChars,
        'toolCalls': toolCalls,
        'firstSeen': firstSeen?.toIso8601String(),
      };

  static String _dayKey(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  static UsageMeter fromJson(Map<String, dynamic> j) {
    final now = DateTime.now();
    final storedDay = (j['day'] ?? '').toString();
    final sameDay = storedDay == _dayKey(now);
    return UsageMeter(
      day: now,
      todayMessages: sameDay ? (j['todayMessages'] as num?)?.toInt() ?? 0 : 0,
      todayChars: sameDay ? (j['todayChars'] as num?)?.toInt() ?? 0 : 0,
      totalMessages: (j['totalMessages'] as num?)?.toInt() ?? 0,
      totalChars: (j['totalChars'] as num?)?.toInt() ?? 0,
      toolCalls: (j['toolCalls'] as num?)?.toInt() ?? 0,
      firstSeen: DateTime.tryParse((j['firstSeen'] ?? '').toString()),
    );
  }

  static Future<UsageMeter> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_key);
    if (raw == null || raw.isEmpty) return blank();
    try {
      return fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return blank();
    }
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(toJson()));
  }

  /// 记一条发出去的消息。跨天自动把「今日」清零。
  Future<void> recordMessage(String text) async {
    final now = DateTime.now();
    if (_dayKey(now) != _dayKey(day)) {
      day = now;
      todayMessages = 0;
      todayChars = 0;
    }
    todayMessages += 1;
    todayChars += text.characters;
    totalMessages += 1;
    totalChars += text.characters;
    firstSeen ??= now;
    await save();
  }

  Future<void> clear() async {
    todayMessages = 0;
    todayChars = 0;
    totalMessages = 0;
    totalChars = 0;
    toolCalls = 0;
    firstSeen = null;
    await save();
  }
}

extension on String {
  int get characters => runes.length;
}
