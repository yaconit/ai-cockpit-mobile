import 'package:flutter/material.dart';
import 'package:flutter_highlight/themes/atom-one-dark.dart';
import 'package:flutter_highlight/flutter_highlight.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:highlight/languages/all.dart';
import 'package:markdown/markdown.dart' as md;

import 'md_media.dart';
import 'mermaid_view.dart';
import 'theme_colors.dart';

// image builder：src 命中音频/视频扩展名 → 内嵌播放器，否则普通图片（对齐 PC image renderer）。
Widget mdImageBuilder(Uri uri, String? title, String? alt) {
  final s = uri.toString();
  if (audioExtRe.hasMatch(s)) return AudioEmbed(url: s);
  if (videoExtRe.hasMatch(s)) return VideoEmbed(url: s);
  return ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 300, maxHeight: 300),
    child: Image.network(s, fit: BoxFit.contain,
        errorBuilder: (_, __, ___) => const Text('图片加载失败')),
  );
}

final _audioLabelRe = RegExp(r'^audio$', caseSensitive: false);
final _videoLabelRe = RegExp(r'^video$', caseSensitive: false);

// link builder：label 恰为 audio/video 且 href 命中扩展名 → 内嵌播放器；否则回退默认链接（对齐 PC link renderer）。
class LinkBuilder extends MarkdownElementBuilder {
  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final href = element.attributes['href'] ?? '';
    final label = _elText(element).trim();
    if (audioExtRe.hasMatch(href) && _audioLabelRe.hasMatch(label)) {
      return AudioEmbed(url: href);
    }
    if (videoExtRe.hasMatch(href) && _videoLabelRe.hasMatch(label)) {
      return VideoEmbed(url: href);
    }
    return null; // 回退默认链接渲染（onTapLink 可点击）
  }
}

String _elText(md.Element el) {
  final sb = StringBuffer();
  for (final c in el.children ?? const <md.Node>[]) {
    if (c is md.Text) {
      sb.write(c.text);
    } else if (c is md.Element) {
      sb.write(_elText(c));
    }
  }
  return sb.toString();
}

// 代码块语法高亮：自定义 pre 元素用 flutter_highlight（highlight 包已注册全部语言）。
// 从 pre>code 取 language（class=language-xxx）与源码；无语言时 HighlightView 自动探语言。
class CodeBlockBuilder extends MarkdownElementBuilder {
  @override
  bool isBlockElement() => true;

  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final codeEl = _findCode(element);
    final lang = _langOf(codeEl);
    final src = _textOf(codeEl ?? element);
    if (lang != null && lang.toLowerCase() == 'mermaid') {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: MermaidView(src),
      );
    }
    // 语言合法性：只有 allLanguages 命中才进 HighlightView（language 非空断言）；
    // 空/null/未知语言一律降级纯文本 monospace，绝不进 HighlightView（会抛 Must not be null / Invalid argument）。
    final Widget child;
    if (lang != null && lang.isNotEmpty && allLanguages.containsKey(lang)) {
      child = HighlightView(src, language: lang, theme: atomOneDarkTheme, padding: const EdgeInsets.all(12), textStyle: const TextStyle(fontSize: 13, fontFamily: 'monospace', height: 1.4));
    } else {
      child = Padding(
        padding: const EdgeInsets.all(12),
        child: Text(src, style: const TextStyle(fontSize: 13, fontFamily: 'monospace', height: 1.4, color: Color(0xFFABB2BF))),
      );
    }
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: const Color(0xFF282C34),
        borderRadius: BorderRadius.circular(8),
      ),
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: child,
      ),
    );
  }

  md.Element? _findCode(md.Element el) {
    if (el.tag == 'code') return el;
    for (final c in el.children ?? const <md.Node>[]) {
      if (c is md.Element) {
        final r = _findCode(c);
        if (r != null) return r;
      }
    }
    return null;
  }

  String? _langOf(md.Element? codeEl) {
    final cls = codeEl?.attributes['class'] ?? '';
    final m = RegExp(r'language-([\w+-]+)').firstMatch(cls);
    return m?.group(1);
  }

  String _textOf(md.Element el) {
    final sb = StringBuffer();
    for (final c in el.children ?? const <md.Node>[]) {
      if (c is md.Text) {
        sb.write(c.text);
      } else if (c is md.Element) {
        sb.write(_textOf(c));
      }
    }
    return sb.toString();
  }
}

// 表格 builder：列宽按内容自然撑开（IntrinsicColumnWidth，不挤压竖排），整体横向滚动。
// 默认 MarkdownBody 表格按可用宽度均分列宽，窄屏下文字被挤成一列一字竖排；本 builder 改为
class TableBuilder extends MarkdownElementBuilder {
  @override
  bool isBlockElement() => true;

  @override
  Widget? visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) {
    final pal = ThemePalette.of(context);
    final rows = <List<_Cell>>[];
    for (final sec in element.children ?? const <md.Node>[]) {
      if (sec is! md.Element) continue;
      for (final tr in sec.children ?? const <md.Node>[]) {
        if (tr is! md.Element || tr.tag != 'tr') continue;
        final cells = <_Cell>[];
        for (final td in tr.children ?? const <md.Node>[]) {
          if (td is! md.Element) continue;
          cells.add(_Cell(_elText(td), bold: td.tag == 'th'));
        }
        if (cells.isNotEmpty) rows.add(cells);
      }
    }
    if (rows.isEmpty) return null;
    final cols = rows.map((r) => r.length).reduce((a, b) => a > b ? a : b);
    // 固定列宽 + 屏宽硬上限：flutter_markdown block 被放进无界宽容器时，SingleChildScrollView
    // 会按 Table 宽 shrink-wrap（自身不滚、超出部分被外层裁切）。用屏宽做 maxWidth 强制其 bounded，
    // Table 总宽=cols*colW 超出屏宽才能横向滚。列内 softWrap 换行不竖排。
    const double colW = 130;
    // LayoutBuilder 取气泡给的真实可用宽（bounded），强制 SingleChildScrollView 不 shrink-wrap。
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      child: LayoutBuilder(
        builder: (context, cbox) {
          final maxW = cbox.maxWidth.isFinite ? cbox.maxWidth : 320.0;
          debugPrint('[TABLE] cols=$cols cbox.maxWidth=${cbox.maxWidth} useMaxW=$maxW tight=${cbox.hasTightWidth}');
          return SizedBox(
            width: maxW,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minWidth: colW),
                child: Table(
                  defaultColumnWidth: const FixedColumnWidth(colW),
                  border: TableBorder.all(color: pal.tableBorder, width: 1),
                  children: [
                    for (final row in rows)
                      TableRow(
                        children: [
                          for (var c = 0; c < cols; c++)
                            Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                              child: Text(
                                c < row.length ? row[c].text : '',
                                softWrap: true,
                                style: TextStyle(
                                  fontSize: 14,
                                  height: 1.4,
                                  fontWeight: (c < row.length && row[c].bold) ? FontWeight.w700 : FontWeight.normal,
                                  color: preferredStyle?.color,
                                ),
                              ),
                            ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _Cell {
  final String text;
  final bool bold;
  _Cell(this.text, {this.bold = false});
}
