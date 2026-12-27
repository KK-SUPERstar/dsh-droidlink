/// 当前会话的官方统计（DSH 的 sessionStats / tokenUsage / contextPressure /
/// contextBreakdown 投影）。缺哪块就是 null——不知道就说不知道，不拿 0 冒充。
class SessionActivityStats {
  final int turns;
  final int steps;
  final int llmMs;
  final int toolMs;
  final int ttftMs;
  final int ttftSteps;
  final int decodeMs;
  final int decodeTokens;

  const SessionActivityStats({
    this.turns = 0,
    this.steps = 0,
    this.llmMs = 0,
    this.toolMs = 0,
    this.ttftMs = 0,
    this.ttftSteps = 0,
    this.decodeMs = 0,
    this.decodeTokens = 0,
  });

  factory SessionActivityStats.from(Map<String, dynamic> d) =>
      SessionActivityStats(
        turns: _nonNegInt(d['turns']),
        steps: _nonNegInt(d['steps']),
        llmMs: _nonNegInt(d['llmMs']),
        toolMs: _nonNegInt(d['toolMs']),
        ttftMs: _nonNegInt(d['ttftMs']),
        ttftSteps: _nonNegInt(d['ttftSteps']),
        decodeMs: _nonNegInt(d['decodeMs']),
        decodeTokens: _nonNegInt(d['decodeTokens']),
      );

  bool get hasVisibleData => steps > 0;

  double? get tokensPerSecond =>
      decodeMs > 0 ? decodeTokens * 1000 / decodeMs : null;

  String? get tpsText {
    final value = tokensPerSecond;
    return value == null ? null : formatStatsTps(value);
  }

  String get countsText => '$turns轮 $steps步';
}

class TokenUsageStats {
  final int uncachedInputTokens;
  final int outputTokens;
  final int cacheReadTokens;
  final int cacheWriteTokens;

  const TokenUsageStats({
    this.uncachedInputTokens = 0,
    this.outputTokens = 0,
    this.cacheReadTokens = 0,
    this.cacheWriteTokens = 0,
  });

  factory TokenUsageStats.from(Map<String, dynamic> d) => TokenUsageStats(
    uncachedInputTokens: _nonNegInt(d['uncachedInputTokens']),
    outputTokens: _nonNegInt(d['outputTokens']),
    cacheReadTokens: _nonNegInt(d['cacheReadTokens']),
    cacheWriteTokens: _nonNegInt(d['cacheWriteTokens']),
  );

  int get billedInputTokens =>
      uncachedInputTokens + cacheReadTokens + cacheWriteTokens;

  int get totalTokens => billedInputTokens + outputTokens;

  bool get hasActivity => billedInputTokens > 0 || outputTokens > 0;

  String? get cacheHitPercentText {
    final denominator = billedInputTokens;
    if (denominator <= 0) return null;
    return formatCacheHitPercent(cacheReadTokens, denominator);
  }
}

class SessionContextStats {
  final int used;
  final int window;

  const SessionContextStats({required this.used, required this.window});

  factory SessionContextStats.from(Map<String, dynamic> d) =>
      SessionContextStats(
        used: _nonNegInt(d['used']),
        window: _nonNegInt(d['window']),
      );

  bool get isUsable => window > 0 && used >= 0;

  double get fraction =>
      window <= 0 ? 0 : (used / window).clamp(0.0, 1.0).toDouble();

  int get percent =>
      window <= 0 ? 0 : (used / window * 100).round().clamp(0, 100).toInt();
}

class ContextBreakdownStats {
  final int systemTokens;
  final int toolsTokens;
  final int messageTokens;

  const ContextBreakdownStats({
    this.systemTokens = 0,
    this.toolsTokens = 0,
    this.messageTokens = 0,
  });

  factory ContextBreakdownStats.from(Map<String, dynamic> d) =>
      ContextBreakdownStats(
        systemTokens: _nonNegInt(d['systemTokens']),
        toolsTokens: _nonNegInt(d['toolsTokens']),
        messageTokens: _nonNegInt(d['messageTokens']),
      );

  int get total => systemTokens + toolsTokens + messageTokens;
}

class SessionStats {
  final SessionActivityStats? activity;
  final TokenUsageStats? usage;
  final SessionContextStats? context;
  final ContextBreakdownStats? breakdown;

  const SessionStats({this.activity, this.usage, this.context, this.breakdown});

  static const empty = SessionStats();

  factory SessionStats.from(Map<String, dynamic> d) {
    final statsMap = _mapOf(d['stats']);
    final usageMap = _mapOf(d['usage']);
    final contextMap = _mapOf(d['context']);
    final breakdownMap = _mapOf(d['breakdown']);
    final context = contextMap == null
        ? null
        : SessionContextStats.from(contextMap);
    return SessionStats(
      activity: statsMap == null ? null : SessionActivityStats.from(statsMap),
      usage: usageMap == null ? null : TokenUsageStats.from(usageMap),
      context: context != null && context.isUsable ? context : null,
      breakdown: breakdownMap == null
          ? null
          : ContextBreakdownStats.from(breakdownMap),
    );
  }

  bool get hasVisibleData =>
      (activity?.hasVisibleData ?? false) ||
      (usage?.hasActivity ?? false) ||
      context != null;

  SessionStats withFallbackContext(SessionContextStats? fallback) {
    if (context != null || fallback == null || !fallback.isUsable) return this;
    return SessionStats(
      activity: activity,
      usage: usage,
      context: fallback,
      breakdown: breakdown,
    );
  }

  String get signature {
    final a = activity;
    final u = usage;
    final c = context;
    final b = breakdown;
    return [
      a?.turns,
      a?.steps,
      a?.llmMs,
      a?.toolMs,
      a?.ttftMs,
      a?.ttftSteps,
      a?.decodeMs,
      a?.decodeTokens,
      u?.uncachedInputTokens,
      u?.outputTokens,
      u?.cacheReadTokens,
      u?.cacheWriteTokens,
      c?.used,
      c?.window,
      b?.systemTokens,
      b?.toolsTokens,
      b?.messageTokens,
    ].join('|');
  }

  String? get activityText {
    final a = activity;
    if (a == null || !a.hasVisibleData) return null;
    final parts = <String>[a.countsText];
    final tps = a.tpsText;
    if (tps != null) parts.add('$tps tok/s');
    return parts.join(' · ');
  }

  String? get usageText {
    final u = usage;
    if (u == null || !u.hasActivity) return null;
    final parts = <String>['${formatStatsCompact(u.totalTokens)} tok'];
    final hit = u.cacheHitPercentText;
    if (hit != null) parts.add('缓存命中$hit%');
    return parts.join(' · ');
  }
}

Map<String, dynamic>? _mapOf(Object? value) {
  if (value is Map) return value.cast<String, dynamic>();
  return null;
}

int _nonNegInt(Object? value) {
  if (value is num && value.isFinite && value > 0) return value.toInt();
  return 0;
}

/// 紧凑 token 数，和 DSH 桌面底栏同口径：5.9K / 354K / 76.7M / 1M。
String formatStatsCompact(int value) {
  if (value < 0) return '-${formatStatsCompact(-value)}';
  if (value < 1000) return '$value';
  String scaled(double v) {
    final rounded = (v * 10).round() / 10;
    final text = rounded == rounded.roundToDouble()
        ? rounded.round().toString()
        : rounded.toStringAsFixed(1);
    return text;
  }

  if (value < 1000000) return '${scaled(value / 1000)}K';
  return '${scaled(value / 1000000)}M';
}

/// 精确 token 数：89,009,400。
String formatStatsExact(int value) {
  final negative = value < 0;
  final digits = value.abs().toString();
  final out = StringBuffer();
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 == 0) out.write(',');
    out.write(digits[i]);
  }
  return negative ? '-$out' : out.toString();
}

String formatStatsTps(double tps) {
  if (!tps.isFinite || tps <= 0) return '0';
  if (tps >= 100) return tps.round().toString();
  final rounded = (tps * 10).round() / 10;
  return rounded == rounded.roundToDouble()
      ? rounded.round().toString()
      : rounded.toStringAsFixed(1);
}

String formatCacheHitPercent(int cacheRead, int billedInput) {
  if (billedInput <= 0) return '0';
  if (cacheRead >= billedInput) return '100';
  final pct = cacheRead / billedInput * 100;
  final rounded = pct.round();
  if (rounded < 100) return '$rounded';
  // 接近 100 但没满：退到小数，别把 99.6% 显示成 100%。
  final oneDecimal = (pct * 10).floor() / 10;
  return oneDecimal.toStringAsFixed(1);
}

String formatStatsDuration(int ms) {
  if (ms <= 0) return '0秒';
  final seconds = ms / 1000;
  if (seconds < 60) {
    final rounded = (seconds * 10).round() / 10;
    final text = rounded == rounded.roundToDouble()
        ? rounded.round().toString()
        : rounded.toStringAsFixed(1);
    return '$text秒';
  }
  if (seconds < 3600) {
    var minutes = ms ~/ 60000;
    var secs = ((ms % 60000) / 1000).round();
    if (secs >= 60) {
      minutes += 1;
      secs = 0;
    }
    return '$minutes分$secs秒';
  }
  var hours = ms ~/ 3600000;
  var minutes = (ms % 3600000) ~/ 60000;
  var secs = ((ms % 60000) / 1000).round();
  if (secs >= 60) {
    minutes += 1;
    secs = 0;
  }
  if (minutes >= 60) {
    hours += 1;
    minutes = 0;
  }
  return '$hours小时$minutes分$secs秒';
}
