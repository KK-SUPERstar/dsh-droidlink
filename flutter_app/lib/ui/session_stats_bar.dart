import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/app_state.dart';
import '../core/session_stats.dart';
import '../main.dart';

const Color _accent = Color(0xFF4D6BFE);
const Color _systemColor = Color(0xFFE3A43A);
const Color _toolsColor = Color(0xFF5B8DEF);
const Color _messagesColor = Color(0xFF39A878);

/// 手机端底栏的 DSH 会话数据行：轮次/步数/速度 · Token/缓存命中 · 上下文%。
/// 点整行打开小窗看三项明细（会话统计 / Token 用量 / 上下文组成）。
class SessionStatsBar extends StatelessWidget {
  const SessionStatsBar({super.key, this.safeBottom = true});

  /// 嵌在带底部导航的壳里时由导航栏吃系统底部安全区，这里不再重复留白。
  final bool safeBottom;

  @override
  Widget build(BuildContext context) {
    final state = AppScope.read(context);
    final dark = Theme.of(context).brightness == Brightness.dark;
    final bg = dark ? const Color(0xFF14161B) : Colors.white;
    final row = ValueListenableBuilder<SessionStats?>(
      valueListenable: state.sessionStatsNotifier,
      builder: (context, stats, _) {
        return InkWell(
          key: const ValueKey('session-stats-bar'),
          onTap: () => showSessionStatsSheet(context, state),
          child: Container(
            height: 20,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: stats == null || !stats.hasVisibleData
                ? _BarPlaceholder(dark: dark)
                : _BarReadings(stats: stats, dark: dark),
          ),
        );
      },
    );
    return Material(
      color: bg,
      child: safeBottom ? SafeArea(top: false, child: row) : row,
    );
  }
}

class _BarPlaceholder extends StatelessWidget {
  final bool dark;
  const _BarPlaceholder({required this.dark});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Text(
        '暂无会话统计',
        style: TextStyle(
          fontSize: 10.5,
          color: dark ? const Color(0xFF7B828F) : const Color(0xFF9AA0AA),
        ),
      ),
    );
  }
}

class _BarReadings extends StatelessWidget {
  final SessionStats stats;
  final bool dark;
  const _BarReadings({required this.stats, required this.dark});

  @override
  Widget build(BuildContext context) {
    final activity = stats.activityText;
    final usage = stats.usageText;
    final ctx = stats.context;
    if (activity == null && usage == null) {
      if (ctx == null) return _BarPlaceholder(dark: dark);
      return Center(
        child: _ContextBadge(ctx: ctx, dark: dark),
      );
    }
    final children = <Widget>[];
    if (activity != null) {
      children.add(
        Expanded(
          flex: 5,
          child: _BarReading(
            icon: Icons.speed_rounded,
            text: activity,
            dark: dark,
          ),
        ),
      );
    }
    if (activity != null && usage != null) {
      children.add(const SizedBox(width: 6));
    }
    if (usage != null) {
      children.add(
        Expanded(
          flex: 6,
          child: _BarReading(
            icon: Icons.storage_rounded,
            text: usage,
            dark: dark,
          ),
        ),
      );
    }
    if (ctx != null) {
      children.add(const SizedBox(width: 8));
      children.add(_ContextBadge(ctx: ctx, dark: dark));
    }
    return Row(children: children);
  }
}

class _BarReading extends StatelessWidget {
  final IconData icon;
  final String text;
  final bool dark;
  const _BarReading({
    required this.icon,
    required this.text,
    required this.dark,
  });

  @override
  Widget build(BuildContext context) {
    final color = dark ? const Color(0xFFB8BFCA) : const Color(0xFF5C6470);
    return Tooltip(
      message: text,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon,
            size: 12,
            color: dark ? const Color(0xFF8B93A0) : const Color(0xFF7C8491),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              text,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w500,
                color: color,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ContextBadge extends StatelessWidget {
  final SessionContextStats ctx;
  final bool dark;
  const _ContextBadge({required this.ctx, required this.dark});

  @override
  Widget build(BuildContext context) {
    final track = dark ? const Color(0xFF2C313A) : const Color(0xFFE2E6EE);
    final textColor = dark ? const Color(0xFFB8BFCA) : const Color(0xFF5C6470);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 11,
          height: 11,
          child: CircularProgressIndicator(
            value: ctx.fraction,
            strokeWidth: 2,
            strokeCap: StrokeCap.round,
            backgroundColor: track,
            valueColor: AlwaysStoppedAnimation<Color>(
              dark ? const Color(0xFF8FA2FF) : _accent,
            ),
          ),
        ),
        const SizedBox(width: 4),
        Text(
          '${ctx.percent}%',
          style: TextStyle(
            fontSize: 10.5,
            fontWeight: FontWeight.w600,
            color: textColor,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}

Future<void> showSessionStatsSheet(BuildContext context, AppState state) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    showDragHandle: true,
    isScrollControlled: true,
    backgroundColor: dark ? const Color(0xFF181B21) : Colors.white,
    constraints: const BoxConstraints(maxWidth: 560),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (sheetContext) => SafeArea(
      top: false,
      child: ValueListenableBuilder<SessionStats?>(
        valueListenable: state.sessionStatsNotifier,
        builder: (context, stats, _) =>
            _StatsSheet(stats: stats ?? SessionStats.empty, dark: dark),
      ),
    ),
  );
}

class _StatsSheet extends StatelessWidget {
  final SessionStats stats;
  final bool dark;
  const _StatsSheet({required this.stats, required this.dark});

  @override
  Widget build(BuildContext context) {
    final primary = dark ? const Color(0xFFE8EAEF) : const Color(0xFF1B1D22);
    final secondary = dark ? const Color(0xFFA7AEBA) : const Color(0xFF667085);
    final divider = dark ? const Color(0xFF2A2E36) : const Color(0xFFEDF0F4);
    if (!stats.hasVisibleData) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(20, 10, 20, 34),
        child: Center(
          child: Text(
            '暂无会话数据',
            style: TextStyle(fontSize: 13, color: secondary),
          ),
        ),
      );
    }

    final sections = <Widget>[];
    final a = stats.activity;
    if (a != null && a.hasVisibleData) {
      final rows = <Widget>[];
      if (a.llmMs > 0) {
        rows.add(
          _DetailRow(label: '模型用时', value: formatStatsDuration(a.llmMs)),
        );
      }
      if (a.toolMs > 0) {
        rows.add(
          _DetailRow(label: '工具调用用时', value: formatStatsDuration(a.toolMs)),
        );
      }
      if (a.ttftSteps > 0) {
        final avg = (a.ttftMs / a.ttftSteps).round();
        rows.add(
          _DetailRow(label: '首token平均（TTFT）', value: formatStatsDuration(avg)),
        );
      }
      final tps = a.tpsText;
      if (tps != null) {
        rows.add(_DetailRow(label: '输出速度（TPS）', value: '$tps tok/s'));
      }
      sections.add(
        _StatsSection(
          icon: Icons.speed_rounded,
          title: '会话统计',
          titleValue: a.countsText,
          rows: rows,
          dark: dark,
          primary: primary,
          secondary: secondary,
          divider: divider,
        ),
      );
    }

    final u = stats.usage;
    if (u != null && u.hasActivity) {
      final rows = <Widget>[
        if (u.cacheHitPercentText != null)
          _DetailRow(label: '缓存命中', value: '${u.cacheHitPercentText}%'),
        _DetailRow(
          label: '未缓存输入',
          value: '${formatStatsExact(u.uncachedInputTokens)} tok',
        ),
        _DetailRow(
          label: '缓存读取',
          value: '${formatStatsExact(u.cacheReadTokens)} tok',
        ),
        if (u.cacheWriteTokens != 0)
          _DetailRow(
            label: '缓存写入',
            value: '${formatStatsExact(u.cacheWriteTokens)} tok',
          ),
        _DetailRow(
          label: '输出',
          value: '${formatStatsExact(u.outputTokens)} tok',
        ),
      ];
      sections.add(
        _StatsSection(
          icon: Icons.storage_rounded,
          title: 'Token 用量',
          titleValue: '${formatStatsExact(u.totalTokens)} tok',
          rows: rows,
          dark: dark,
          primary: primary,
          secondary: secondary,
          divider: divider,
        ),
      );
    }

    final ctx = stats.context;
    if (ctx != null) {
      sections.add(
        _ContextSection(
          ctx: ctx,
          breakdown: stats.breakdown,
          dark: dark,
          primary: primary,
          secondary: secondary,
          divider: divider,
        ),
      );
    }

    final content = <Widget>[];
    for (var i = 0; i < sections.length; i++) {
      if (i > 0) {
        content.add(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 14),
            child: Divider(height: 1, color: divider),
          ),
        );
      }
      content.add(sections[i]);
    }
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 2, 20, 22),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: content,
      ),
    );
  }
}

class _StatsSection extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? titleValue;
  final List<Widget> rows;
  final bool dark;
  final Color primary;
  final Color secondary;
  final Color divider;

  const _StatsSection({
    required this.icon,
    required this.title,
    required this.titleValue,
    required this.rows,
    required this.dark,
    required this.primary,
    required this.secondary,
    required this.divider,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SectionHeader(
          icon: icon,
          title: title,
          trailing: titleValue == null
              ? null
              : Text(
                  titleValue!,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: primary,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
          primary: primary,
          dark: dark,
        ),
        const SizedBox(height: 9),
        Divider(height: 1, color: divider),
        if (rows.isNotEmpty) const SizedBox(height: 5),
        ...rows,
      ],
    );
  }
}

class _ContextSection extends StatelessWidget {
  final SessionContextStats ctx;
  final ContextBreakdownStats? breakdown;
  final bool dark;
  final Color primary;
  final Color secondary;
  final Color divider;

  const _ContextSection({
    required this.ctx,
    required this.breakdown,
    required this.dark,
    required this.primary,
    required this.secondary,
    required this.divider,
  });

  @override
  Widget build(BuildContext context) {
    final bd = breakdown;
    final accent = dark ? const Color(0xFF8FA2FF) : _accent;
    final figures = TextStyle(
      fontSize: 12.5,
      color: secondary,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _SectionHeader(
          icon: Icons.donut_large_rounded,
          title: '上下文',
          primary: primary,
          dark: dark,
        ),
        const SizedBox(height: 9),
        Divider(height: 1, color: divider),
        const SizedBox(height: 11),
        Row(
          children: [
            Text('上下文已用 ', style: TextStyle(fontSize: 13, color: secondary)),
            Text(
              '${ctx.percent}%',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w700,
                color: accent,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const Spacer(),
            Text(
              '~${formatStatsCompact(ctx.used)} / ${formatStatsCompact(ctx.window)}',
              style: figures,
            ),
          ],
        ),
        const SizedBox(height: 9),
        _ContextBar(ctx: ctx, breakdown: bd, dark: dark),
        if (bd != null && bd.total > 0) ...[
          const SizedBox(height: 11),
          _BreakdownRow(
            label: '系统提示词',
            tokens: bd.systemTokens,
            color: _systemColor,
            primary: primary,
            secondary: secondary,
          ),
          const SizedBox(height: 7),
          _BreakdownRow(
            label: '工具定义',
            tokens: bd.toolsTokens,
            color: _toolsColor,
            primary: primary,
            secondary: secondary,
          ),
          const SizedBox(height: 7),
          _BreakdownRow(
            label: '对话消息',
            tokens: bd.messageTokens,
            color: _messagesColor,
            primary: primary,
            secondary: secondary,
          ),
        ],
      ],
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final IconData icon;
  final String title;
  final Widget? trailing;
  final Color primary;
  final bool dark;

  const _SectionHeader({
    required this.icon,
    required this.title,
    this.trailing,
    required this.primary,
    required this.dark,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(
          icon,
          size: 16,
          color: dark ? const Color(0xFF9DA6B4) : const Color(0xFF6A7380),
        ),
        const SizedBox(width: 6),
        Text(
          title,
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w600,
            color: primary,
          ),
        ),
        if (trailing != null) ...[const Spacer(), trailing!],
      ],
    );
  }
}

class _DetailRow extends StatelessWidget {
  final String label;
  final String value;
  const _DetailRow({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final secondary = dark ? const Color(0xFFA7AEBA) : const Color(0xFF667085);
    final primary = dark ? const Color(0xFFE8EAEF) : const Color(0xFF1B1D22);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5.5),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(fontSize: 13, color: secondary),
            ),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: 13,
              color: primary,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

class _ContextBar extends StatelessWidget {
  final SessionContextStats ctx;
  final ContextBreakdownStats? breakdown;
  final bool dark;
  const _ContextBar({
    required this.ctx,
    required this.breakdown,
    required this.dark,
  });

  @override
  Widget build(BuildContext context) {
    final track = dark ? const Color(0xFF2A2F38) : const Color(0xFFE9ECF2);
    final fallback = dark ? const Color(0xFF8FA2FF) : _accent;
    return LayoutBuilder(
      builder: (context, constraints) {
        final full = constraints.maxWidth;
        final filled = math.max(0.0, full * ctx.fraction);
        final bd = breakdown;
        List<Widget> segments = const [];
        if (bd != null && bd.total > 0) {
          int flexOf(int value) => value <= 0
              ? 0
              : ((value * 10000) / bd.total).round().clamp(1, 10000).toInt();
          segments = [
            if (bd.systemTokens > 0)
              Expanded(
                flex: flexOf(bd.systemTokens),
                child: const ColoredBox(color: _systemColor),
              ),
            if (bd.toolsTokens > 0)
              Expanded(
                flex: flexOf(bd.toolsTokens),
                child: const ColoredBox(color: _toolsColor),
              ),
            if (bd.messageTokens > 0)
              Expanded(
                flex: flexOf(bd.messageTokens),
                child: const ColoredBox(color: _messagesColor),
              ),
          ];
        }
        return Container(
          height: 6,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: track,
            borderRadius: BorderRadius.circular(3),
          ),
          alignment: Alignment.centerLeft,
          child: SizedBox(
            width: filled,
            height: 6,
            child: filled <= 0
                ? const SizedBox.shrink()
                : segments.isEmpty
                ? ColoredBox(color: fallback)
                : Row(children: segments),
          ),
        );
      },
    );
  }
}

class _BreakdownRow extends StatelessWidget {
  final String label;
  final int tokens;
  final Color color;
  final Color primary;
  final Color secondary;

  const _BreakdownRow({
    required this.label,
    required this.tokens,
    required this.color,
    required this.primary,
    required this.secondary,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 7),
        Expanded(
          child: Text(label, style: TextStyle(fontSize: 13, color: secondary)),
        ),
        Text(
          '~${formatStatsCompact(tokens)}',
          style: TextStyle(
            fontSize: 13,
            color: primary,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}
