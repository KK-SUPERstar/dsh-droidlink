import 'package:flutter_test/flutter_test.dart';

import 'package:dsh_remote/core/session_stats.dart';

void main() {
  test('解析官方会话统计投影并算底栏/小窗数字', () {
    final s = SessionStats.from({
      'stats': {
        'turns': 21,
        'steps': 425,
        'llmMs': 2196000,
        'toolMs': 3458000,
        'ttftMs': 1020,
        'ttftSteps': 425,
        'decodeMs': 1199000,
        'decodeTokens': 205862,
      },
      'usage': {
        'uncachedInputTokens': 1563346,
        'outputTokens': 205862,
        'cacheReadTokens': 87240192,
        'cacheWriteTokens': 0,
      },
      'context': {'used': 342000, 'window': 1000000},
      'breakdown': {
        'systemTokens': 5900,
        'toolsTokens': 14800,
        'messageTokens': 354000,
      },
    });
    expect(s.hasVisibleData, isTrue);
    expect(s.activityText, '21轮 425步 · 172 tok/s');
    expect(s.usage?.totalTokens, 89009400);
    expect(s.usageText, '89M tok · 缓存命中98%');
    expect(s.context?.percent, 34);
    expect(s.breakdown?.total, 374700);
  });

  test('空数据不冒充 0；缺哪块就 null', () {
    final empty = SessionStats.from({
      'stats': {'turns': 0, 'steps': 0},
      'usage': {'uncachedInputTokens': 0, 'outputTokens': 0},
    });
    expect(empty.hasVisibleData, isFalse);
    expect(empty.activityText, isNull);
    expect(empty.usageText, isNull);
    expect(empty.context, isNull);

    final fallback = empty.withFallbackContext(
      const SessionContextStats(used: 250, window: 1000),
    );
    expect(fallback.hasVisibleData, isTrue);
    expect(fallback.context?.percent, 25);
    expect(fallback.activityText, isNull);
  });

  test('数字格式与 DSH 桌面一致', () {
    expect(formatStatsCompact(0), '0');
    expect(formatStatsCompact(999), '999');
    expect(formatStatsCompact(5900), '5.9K');
    expect(formatStatsCompact(14800), '14.8K');
    expect(formatStatsCompact(354000), '354K');
    expect(formatStatsCompact(89009400), '89M');
    expect(formatStatsCompact(76700000), '76.7M');
    expect(formatStatsCompact(1000000), '1M');
    expect(formatStatsExact(89009400), '89,009,400');
    expect(formatStatsExact(205862), '205,862');
    expect(formatStatsDuration(2196000), '36分36秒');
    expect(formatStatsDuration(3458000), '57分38秒');
    expect(formatStatsDuration(2400), '2.4秒');
    expect(formatCacheHitPercent(87240192, 88803538), '98');
    expect(formatCacheHitPercent(999, 1000), '99.9');
    expect(formatCacheHitPercent(1000, 1000), '100');
  });
}
