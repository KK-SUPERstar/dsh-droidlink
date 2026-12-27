/// 模型长度设置：上下文窗口（contextWindow）与最大输出 token 数（maxTokens）。
///
/// 这两项是**模型目录级**配置（官方在「设置 → 模型 → 模型选项」里改），
/// 不是会话级选择：改完对这个模型的所有会话生效。
class ModelLimits {
  final String provider;
  final String model;

  /// 这个模型能不能在手机上改。拿不到 settings 服务、或模型不在可改的目录里时为 false。
  final bool editable;

  /// 配置来源：pi-ai-models / pi-ai-overrides / deepseek-account-overrides / deepseek-models。
  final String? source;

  /// 用户给这个模型配的值；null = 没配，用提供商默认值（见 defaultXxx）。
  final int? contextWindow;
  final int? maxTokens;

  /// 提供商默认值；账号类路由没有默认值时为 null。
  final int? defaultContextWindow;
  final int? defaultMaxTokens;

  const ModelLimits({
    required this.provider,
    required this.model,
    this.editable = false,
    this.source,
    this.contextWindow,
    this.maxTokens,
    this.defaultContextWindow,
    this.defaultMaxTokens,
  });

  factory ModelLimits.from(Map<String, dynamic> d) {
    int? numOf(dynamic v) {
      if (v is num) {
        final n = v.toInt();
        return n > 0 ? n : null;
      }
      return null;
    }

    return ModelLimits(
      provider: (d['provider'] ?? '').toString(),
      model: (d['model'] ?? '').toString(),
      editable: d['editable'] == true,
      source: d['source'] as String?,
      contextWindow: numOf(d['contextWindow']),
      maxTokens: numOf(d['maxTokens']),
      defaultContextWindow: numOf(d['defaultContextWindow']),
      defaultMaxTokens: numOf(d['defaultMaxTokens']),
    );
  }

  /// 实际生效的上下文窗口：配了用配的，没配用提供商默认。
  int? get effectiveContextWindow => contextWindow ?? defaultContextWindow;
  int? get effectiveMaxTokens => maxTokens ?? defaultMaxTokens;

  ModelLimits copyWith({
    int? contextWindow,
    int? maxTokens,
    bool clearContextWindow = false,
    bool clearMaxTokens = false,
  }) {
    return ModelLimits(
      provider: provider,
      model: model,
      editable: editable,
      source: source,
      contextWindow: clearContextWindow ? null : (contextWindow ?? this.contextWindow),
      maxTokens: clearMaxTokens ? null : (maxTokens ?? this.maxTokens),
      defaultContextWindow: defaultContextWindow,
      defaultMaxTokens: defaultMaxTokens,
    );
  }
}

/// 模型长度缓存键（provider 与 model 之间用不可能出现在名字里的分隔符）。
String modelLimitCacheKey(String provider, String model) => '$provider\u0000$model';

/// 把 token 数写成手机上好读的写法：1000000 → `1M`，128000 → `128K`，
/// 不是整千的（例如 131072）原样给出数字，不硬凑成「131.072K」。
String formatTokenCapacity(int? n) {
  if (n == null || n <= 0) return '';
  if (n % 1000000 == 0) return '${n ~/ 1000000}M';
  if (n % 1000 == 0) return '${n ~/ 1000}K';
  return '$n';
}

/// 解析手填的长度，和官方一样支持 `128K` / `1M` / `131072` 这几种写法。
/// 认不出来返回 null（调用方给错误提示，不瞎猜一个值）。
int? parseTokenCapacity(String raw) {
  final s = raw.trim().toLowerCase().replaceAll(',', '').replaceAll('_', '');
  if (s.isEmpty) return null;
  final m = RegExp(r'^(\d+(?:\.\d+)?)([km])?$').firstMatch(s);
  if (m == null) return null;
  final n = double.tryParse(m.group(1)!);
  if (n == null || n <= 0) return null;
  final mult = m.group(2) == 'm'
      ? 1000000
      : m.group(2) == 'k'
          ? 1000
          : 1;
  final v = (n * mult).round();
  if (v <= 0 || v > 100000000) return null;
  return v;
}

/// 快捷选项（和常见模型档位对齐，都是整千的）。
const List<int> kContextWindowPresets = [
  32000,
  64000,
  128000,
  200000,
  256000,
  512000,
  1000000,
];

const List<int> kMaxTokensPresets = [
  4000,
  8000,
  16000,
  32000,
  64000,
  128000,
];