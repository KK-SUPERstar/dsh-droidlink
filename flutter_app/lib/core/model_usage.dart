/// 全机按模型汇总的 token 用量（设置页「各模型用量」）。
class ModelUsageRow {
  final String provider;
  final String model;
  final int calls;
  final int inputTokens;
  final int outputTokens;
  final int cacheReadTokens;
  final int cacheWriteTokens;
  final int totalTokens;
  final DateTime? firstUsedAt;
  final DateTime? lastUsedAt;

  const ModelUsageRow({
    required this.provider,
    required this.model,
    required this.calls,
    required this.inputTokens,
    required this.outputTokens,
    required this.cacheReadTokens,
    required this.cacheWriteTokens,
    required this.totalTokens,
    this.firstUsedAt,
    this.lastUsedAt,
  });

  factory ModelUsageRow.zero(String provider, String model) => ModelUsageRow(
    provider: provider,
    model: model,
    calls: 0,
    inputTokens: 0,
    outputTokens: 0,
    cacheReadTokens: 0,
    cacheWriteTokens: 0,
    totalTokens: 0,
  );

  static int _intOf(Object? v) =>
      v is num && v.isFinite && v > 0 ? v.toInt() : 0;

  static DateTime? _timeOf(Object? v) =>
      v is num && v > 0 ? DateTime.fromMillisecondsSinceEpoch(v.toInt()) : null;

  factory ModelUsageRow.fromJson(Map<String, dynamic> d) => ModelUsageRow(
    provider: (d['provider'] ?? '').toString(),
    model: (d['model'] ?? '').toString(),
    calls: _intOf(d['calls']),
    inputTokens: _intOf(d['inputTokens']),
    outputTokens: _intOf(d['outputTokens']),
    cacheReadTokens: _intOf(d['cacheReadTokens']),
    cacheWriteTokens: _intOf(d['cacheWriteTokens']),
    totalTokens: _intOf(d['totalTokens']),
    firstUsedAt: _timeOf(d['firstUsedAt']),
    lastUsedAt: _timeOf(d['lastUsedAt']),
  );
}

class ModelUsageReport {
  final DateTime generatedAt;
  final int sessionCount;
  final int scannedSessions;
  final int failedSessions;
  final List<ModelUsageRow> models;

  const ModelUsageReport({
    required this.generatedAt,
    required this.sessionCount,
    required this.scannedSessions,
    required this.failedSessions,
    required this.models,
  });

  factory ModelUsageReport.fromJson(Map<String, dynamic> d) {
    final list = d['models'];
    final rows = <ModelUsageRow>[];
    if (list is List) {
      for (final item in list) {
        if (item is Map) {
          final row = ModelUsageRow.fromJson(item.cast<String, dynamic>());
          if (row.provider.isNotEmpty && row.model.isNotEmpty) rows.add(row);
        }
      }
    }
    int intOf(Object? v) => v is num && v.isFinite && v > 0 ? v.toInt() : 0;
    final generated = intOf(d['generatedAt']);
    return ModelUsageReport(
      generatedAt: generated > 0
          ? DateTime.fromMillisecondsSinceEpoch(generated)
          : DateTime.fromMillisecondsSinceEpoch(0),
      sessionCount: intOf(d['sessionCount']),
      scannedSessions: intOf(d['scannedSessions']),
      failedSessions: intOf(d['failedSessions']),
      models: rows,
    );
  }

  int get totalTokens => models.fold(0, (a, b) => a + b.totalTokens);
  int get totalCalls => models.fold(0, (a, b) => a + b.calls);
}

/// 用量数字的紧凑写法：988 → 988，1234 → 1.2K，1234567 → 1.23M。
String formatUsageTokens(int n) {
  if (n <= 0) return '0';
  if (n >= 1000000) {
    final v = n / 1000000;
    return '${v.toStringAsFixed(v >= 100
        ? 0
        : v >= 10
        ? 1
        : 2)}M';
  }
  if (n >= 1000) {
    final v = n / 1000;
    return '${v.toStringAsFixed(v >= 100
        ? 0
        : v >= 10
        ? 1
        : 2)}K';
  }
  return '$n';
}
