import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// 轻量 Markdown 渲染：只覆盖模型答复里真正会出现的那几种（标题、粗斜体、
/// 行内代码、代码块、有序/无序列表、引用、表格、分隔线、链接）。
///
/// 为什么不引第三方包：客户端现在依赖只有 http + shared_preferences，
/// 多引一个渲染包就要连带它的历史版本和对新版 Flutter 的兼容问题；
/// 而这里要的东西一屏就能写完，行为也完全可控（流式输出时半截代码块不会崩）。
class MarkdownView extends StatefulWidget {
  final String text;
  final double fontSize;

  /// 流式正文：累计文本每个合并帧都变，降频解析（最多 100ms 一次），
  /// 等待间隙沿用上一版 blocks——长回答不再每帧对整段重解析（O(L²) → 降约一个数量级）。
  final bool streaming;
  const MarkdownView(
    this.text, {
    super.key,
    this.fontSize = 15.5,
    this.streaming = false,
  });

  /// 解析结果缓存：滚动/流式刷新时会反复构建同一段正文，避免每次都重新解析。
  /// 最多留 80 段，超出丢最早的一段，内存很小。
  static final Map<String, List<_Block>> _parseCache = {};

  /// 流式中间文本单独一个小缓存：不然长回答的每个中间版本会把
  /// 完成态消息的解析缓存挤出去，滚回去又得重解析一遍。
  static final Map<String, List<_Block>> _streamCache = {};
  static const int _streamCacheMax = 8;

  static List<_Block> _blocksFor(String text, {bool stream = false}) {
    final cache = stream ? _streamCache : _parseCache;
    final hit = cache[text];
    if (hit != null) return hit;
    final parsed = _MarkdownViewState._parseBlocks(text);
    if (cache.length >= (stream ? _streamCacheMax : 80)) {
      cache.remove(cache.keys.first);
    }
    cache[text] = parsed;
    return parsed;
  }

  @override
  State<MarkdownView> createState() => _MarkdownViewState();
}

class _MarkdownViewState extends State<MarkdownView> {
  List<_Block> _blocks = const [];
  String _parsedFor = '\u0000';
  Timer? _throttle;

  @override
  void initState() {
    super.initState();
    _blocks = MarkdownView._blocksFor(widget.text, stream: widget.streaming);
    _parsedFor = widget.text;
  }

  @override
  void didUpdateWidget(covariant MarkdownView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) _reparse();
  }

  @override
  void dispose() {
    _throttle?.cancel();
    super.dispose();
  }

  void _reparse() {
    if (!widget.streaming) {
      _throttle?.cancel();
      _throttle = null;
      _blocks = MarkdownView._blocksFor(widget.text);
      _parsedFor = widget.text;
      // didUpdateWidget 之后框架本来就会 build，不能在这里再 setState。
      return;
    }
    if (widget.text == _parsedFor) return;
    if (_throttle?.isActive == true) return;
    _throttle?.cancel();
    _throttle = Timer(const Duration(milliseconds: 100), () {
      _throttle = null;
      if (!mounted) return;
      _blocks = MarkdownView._blocksFor(widget.text, stream: true);
      _parsedFor = widget.text;
      setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) {
    final blocks = _blocks;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final base = TextStyle(
      fontSize: widget.fontSize,
      height: 1.62,
      color: dark ? Colors.white : const Color(0xFF1A1A1A),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [for (final b in blocks) _block(context, b, base, dark)],
    );
  }

  Widget _block(BuildContext context, _Block b, TextStyle base, bool dark) {
    final codeBg = dark ? const Color(0xFF20232A) : const Color(0xFFF4F6F8);
    final muted = dark ? Colors.white60 : const Color(0xFF6B7280);

    switch (b.kind) {
      case _BlockKind.code:
        return Padding(
          padding: const EdgeInsets.only(top: 6, bottom: 12),
          child: Container(
            width: double.infinity,
            decoration: BoxDecoration(
              color: codeBg,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 6, 6, 0),
                  child: Row(
                    children: [
                      Text(
                        b.lang.isEmpty ? '代码' : b.lang,
                        style: TextStyle(
                          fontSize: 11,
                          color: muted,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const Spacer(),
                      InkWell(
                        onTap: () {
                          Clipboard.setData(ClipboardData(text: b.text));
                          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                            const SnackBar(
                              content: Text('代码已复制'),
                              duration: Duration(milliseconds: 900),
                            ),
                          );
                        },
                        borderRadius: BorderRadius.circular(6),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 4,
                          ),
                          child: Icon(
                            Icons.copy_rounded,
                            size: 14,
                            color: muted,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                  child: Text(
                    b.text,
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: widget.fontSize - 2.5,
                      height: 1.5,
                      color: dark
                          ? const Color(0xFFE5E7EB)
                          : const Color(0xFF1F2937),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );

      case _BlockKind.h1:
      case _BlockKind.h2:
      case _BlockKind.h3:
        final size = switch (b.kind) {
          _BlockKind.h1 => widget.fontSize + 6,
          _BlockKind.h2 => widget.fontSize + 3.5,
          _ => widget.fontSize + 1.5,
        };
        return Padding(
          padding: const EdgeInsets.only(top: 14, bottom: 6),
          child: Text.rich(
            TextSpan(
              style: base.copyWith(
                fontSize: size,
                fontWeight: FontWeight.w700,
                height: 1.4,
              ),
              children: _inline(
                b.text,
                base.copyWith(fontSize: size, fontWeight: FontWeight.w700),
                codeBg,
                dark,
              ),
            ),
          ),
        );

      case _BlockKind.bullet:
        return Padding(
          padding: EdgeInsets.only(
            left: 4 + b.indent * 14.0,
            top: 2,
            bottom: 2,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 18,
                child: Padding(
                  padding: const EdgeInsets.only(top: 2),
                  child: Text(b.marker, style: base.copyWith(color: muted)),
                ),
              ),
              Expanded(
                child: Text.rich(
                  TextSpan(
                    style: base,
                    children: _inline(b.text, base, codeBg, dark),
                  ),
                ),
              ),
            ],
          ),
        );

      case _BlockKind.quote:
        return Container(
          margin: const EdgeInsets.symmetric(vertical: 6),
          padding: const EdgeInsets.only(left: 12),
          decoration: BoxDecoration(
            border: Border(
              left: BorderSide(
                color: dark ? Colors.white24 : const Color(0xFFD0D5DD),
                width: 3,
              ),
            ),
          ),
          child: Text.rich(
            TextSpan(
              style: base.copyWith(
                color: dark ? Colors.white70 : const Color(0xFF4B5563),
              ),
              children: _inline(
                b.text,
                base.copyWith(
                  color: dark ? Colors.white70 : const Color(0xFF4B5563),
                ),
                codeBg,
                dark,
              ),
            ),
          ),
        );

      case _BlockKind.hr:
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Divider(
            height: 1,
            color: dark ? Colors.white12 : const Color(0xFFE5E7EB),
          ),
        );

      case _BlockKind.table:
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: _table(b, base, codeBg, dark),
          ),
        );

      case _BlockKind.para:
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Text.rich(
            TextSpan(
              style: base,
              children: _inline(b.text, base, codeBg, dark),
            ),
          ),
        );
    }
  }

  Widget _table(_Block b, TextStyle base, Color codeBg, bool dark) {
    final rows = b.rows;
    if (rows.isEmpty) return const SizedBox.shrink();
    final cols = rows
        .map((r) => r.length)
        .fold<int>(0, (a, c) => c > a ? c : a);
    final border = BorderSide(
      color: dark ? Colors.white24 : const Color(0xFFE5E7EB),
    );
    return Table(
      border: TableBorder(
        horizontalInside: border,
        verticalInside: border,
        top: border,
        bottom: border,
        left: border,
        right: border,
      ),
      defaultColumnWidth: const IntrinsicColumnWidth(),
      children: [
        for (var i = 0; i < rows.length; i++)
          TableRow(
            decoration: i == 0
                ? BoxDecoration(
                    color: dark
                        ? const Color(0xFF23262E)
                        : const Color(0xFFF7F8FA),
                  )
                : null,
            children: [
              for (var j = 0; j < cols; j++)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  child: Text.rich(
                    TextSpan(
                      style: base.copyWith(
                        fontSize: widget.fontSize - 3,
                        height: 1.4,
                        fontWeight: i == 0 ? FontWeight.w700 : FontWeight.w400,
                      ),
                      children: _inline(
                        j < rows[i].length ? rows[i][j].trim() : '',
                        base.copyWith(
                          fontSize: widget.fontSize - 3,
                          height: 1.4,
                        ),
                        codeBg,
                        dark,
                      ),
                    ),
                  ),
                ),
            ],
          ),
      ],
    );
  }

  // ---- 行内：**粗**、*斜*、`代码`、[文字](链接)、~~删除线~~、裸链接 ----
  List<InlineSpan> _inline(String s, TextStyle style, Color codeBg, bool dark) {
    final out = <InlineSpan>[];
    final re = RegExp(
      r'(`[^`]+`|\*\*[^*]+\*\*|__[^_]+__|\*[^*\n]+\*|_[^_\n]+_|~~[^~]+~~|\[[^\]]+\]\([^)]+\)|https?://[^\s)]+)',
    );
    var idx = 0;
    for (final m in re.allMatches(s)) {
      if (m.start > idx) out.add(TextSpan(text: s.substring(idx, m.start)));
      final tok = m.group(0)!;
      if (tok.startsWith('`')) {
        out.add(
          TextSpan(
            text: tok.substring(1, tok.length - 1),
            style: TextStyle(
              fontFamily: 'monospace',
              fontSize: style.fontSize! - 1.5,
              backgroundColor: codeBg,
              color: dark ? const Color(0xFFF9A8D4) : const Color(0xFFC7254E),
            ),
          ),
        );
      } else if (tok.startsWith('**') || tok.startsWith('__')) {
        // 粗体里面还能嵌行内代码/斜体（`**`x` 报错**` 很常见），递归一遍把它们也渲染出来，
        // 不然反引号会原样露在界面上。
        out.addAll(
          _inline(
            tok.substring(2, tok.length - 2),
            style.copyWith(fontWeight: FontWeight.w700),
            codeBg,
            dark,
          ),
        );
      } else if (tok.startsWith('~~')) {
        out.addAll(
          _inline(
            tok.substring(2, tok.length - 2),
            style.copyWith(decoration: TextDecoration.lineThrough),
            codeBg,
            dark,
          ),
        );
      } else if (tok.startsWith('*') || tok.startsWith('_')) {
        out.addAll(
          _inline(
            tok.substring(1, tok.length - 1),
            style.copyWith(fontStyle: FontStyle.italic),
            codeBg,
            dark,
          ),
        );
      } else if (tok.startsWith('[')) {
        final mm = RegExp(r'^\[([^\]]+)\]\(([^)]+)\)$').firstMatch(tok);
        final label = mm?.group(1) ?? tok;
        final url = mm?.group(2) ?? '';
        out.add(
          TextSpan(
            text: label,
            style: const TextStyle(
              color: Color(0xFF4D6BFE),
              decoration: TextDecoration.underline,
            ),
            // 链接点了直接复制：这客户端没有内置浏览器，复制比点了没反应强
            semanticsLabel: url,
          ),
        );
      } else {
        out.add(
          TextSpan(
            text: tok,
            style: const TextStyle(color: Color(0xFF4D6BFE)),
          ),
        );
      }
      idx = m.end;
    }
    if (idx < s.length) out.add(TextSpan(text: s.substring(idx)));
    return out;
  }

  // ---- 块级切分 ----
  static List<_Block> _parseBlocks(String src) {
    final lines = src.replaceAll('\r\n', '\n').split('\n');
    final out = <_Block>[];
    var i = 0;
    var para = <String>[];

    void flushPara() {
      if (para.isEmpty) return;
      out.add(_Block.para(para.join('\n').trim()));
      para = [];
    }

    while (i < lines.length) {
      final line = lines[i];
      final trimmed = line.trim();

      // 代码围栏（流式输出时可能只有开头没有结尾——那就把剩下的都当代码）
      if (trimmed.startsWith('```')) {
        flushPara();
        final lang = trimmed.substring(3).trim();
        i++;
        final buf = <String>[];
        while (i < lines.length && !lines[i].trim().startsWith('```')) {
          buf.add(lines[i]);
          i++;
        }
        if (i < lines.length) i++;
        out.add(_Block.code(lang, buf.join('\n')));
        continue;
      }

      if (trimmed.isEmpty) {
        flushPara();
        i++;
        continue;
      }

      final h = RegExp(r'^(#{1,6})\s+(.*)$').firstMatch(trimmed);
      if (h != null) {
        flushPara();
        final level = h.group(1)!.length;
        out.add(
          _Block(
            level <= 1
                ? _BlockKind.h1
                : (level == 2 ? _BlockKind.h2 : _BlockKind.h3),
            h.group(2)!,
          ),
        );
        i++;
        continue;
      }

      if (RegExp(r'^(\*\*\*|---|___)\s*$').hasMatch(trimmed)) {
        flushPara();
        out.add(const _Block(_BlockKind.hr, ''));
        i++;
        continue;
      }

      // 表格：本行有 |，下一行是 |---|---|
      if (trimmed.contains('|') &&
          i + 1 < lines.length &&
          RegExp(r'^\s*\|?[\s:|-]+\|[\s:|-]*$').hasMatch(lines[i + 1])) {
        flushPara();
        final rows = <List<String>>[_splitRow(trimmed)];
        i += 2;
        while (i < lines.length && lines[i].trim().contains('|')) {
          rows.add(_splitRow(lines[i].trim()));
          i++;
        }
        out.add(_Block.table(rows));
        continue;
      }

      final l = RegExp(r'^(\s*)([-*+]|\d+[.)])\s+(.*)$').firstMatch(line);
      if (l != null) {
        flushPara();
        final indent = (l.group(1)!.length / 2).floor();
        final marker = l.group(2)!;
        final markerText = RegExp(r'^\d').hasMatch(marker)
            ? marker.replaceAll('.', '. ').trim()
            : '•';
        out.add(
          _Block(
            _BlockKind.bullet,
            l.group(3)!,
            indent: indent,
            marker: markerText,
          ),
        );
        i++;
        continue;
      }

      if (trimmed.startsWith('>')) {
        flushPara();
        final buf = <String>[];
        while (i < lines.length && lines[i].trim().startsWith('>')) {
          buf.add(lines[i].trim().replaceFirst(RegExp(r'^>\s?'), ''));
          i++;
        }
        out.add(_Block(_BlockKind.quote, buf.join('\n')));
        continue;
      }

      para.add(line);
      i++;
    }
    flushPara();
    return out;
  }

  static List<String> _splitRow(String line) {
    var s = line.trim();
    if (s.startsWith('|')) s = s.substring(1);
    if (s.endsWith('|')) s = s.substring(0, s.length - 1);
    return s.split('|');
  }
}

enum _BlockKind { para, code, h1, h2, h3, bullet, quote, hr, table }

class _Block {
  final _BlockKind kind;
  final String text;
  final String lang;
  final int indent;
  final String marker;
  final List<List<String>> rows;
  const _Block(
    this.kind,
    this.text, {
    this.lang = '',
    this.indent = 0,
    this.marker = '•',
    this.rows = const [],
  });
  factory _Block.para(String t) => _Block(_BlockKind.para, t);
  factory _Block.code(String lang, String text) =>
      _Block(_BlockKind.code, text, lang: lang);
  factory _Block.table(List<List<String>> rows) =>
      _Block(_BlockKind.table, '', rows: rows);
}
