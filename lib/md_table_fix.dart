/// GFM 表格分隔行补齐（移植自 web/src/utils/md-table-fix.ts）。
///
/// markdown 包判表格硬要求「表头列数 == 分隔行列数」，模型常写出 `| a | b | c |`
/// 配 `|---|---|` 这类少一个单元的表 → 整块不认表格退化成段落原文。解析前把分隔行
/// 补齐到表头列数（原有对齐符号保留）。body 行 markdown 包自己会补，无需处理。
library;

final _splitRe = RegExp(r'(?<!\\)\|');
final _delimCellRe = RegExp(r'^:?-+:?$');
final _fenceRe = RegExp(r'^ {0,3}(`{3,}|~{3,})');

/// 按未转义竖线切行，去掉首尾空单元（与 markdown 包 splitRow 同口径）。
List<String> _splitRow(String line) {
  final parts = line.trim().split(_splitRe);
  if (parts.isNotEmpty && parts.first.trim() == '') parts.removeAt(0);
  if (parts.isNotEmpty && parts.last.trim() == '') parts.removeLast();
  return parts;
}

bool _isDelimRow(String line) {
  final cells = _splitRow(line);
  return cells.isNotEmpty && cells.every((c) => _delimCellRe.hasMatch(c.trim()));
}

String fixTableSeparators(String src) {
  if (src.isEmpty || !src.contains('|')) return src;
  final lines = src.split('\n');
  List<String>? out;
  String fence = '';
  for (var i = 0; i < lines.length; i++) {
    final fm = _fenceRe.firstMatch(lines[i]);
    if (fm != null) {
      if (fence.isEmpty) {
        fence = fm.group(1)!;
      } else if (lines[i].trimLeft().startsWith(fence)) {
        fence = '';
      }
      continue;
    }
    if (fence.isNotEmpty || i == 0) continue;
    final head = lines[i - 1];
    if (!_splitRe.hasMatch(head) || _isDelimRow(head)) continue;
    if (!_isDelimRow(lines[i])) continue;
    final cols = _splitRow(head).length;
    final cells = _splitRow(lines[i]).map((c) => c.trim()).toList();
    if (cells.length == cols) continue;
    while (cells.length < cols) {
      cells.add('---');
    }
    if (cells.length > cols) cells.removeRange(cols, cells.length);
    out ??= List.of(lines);
    out[i] = '| ${cells.join(' | ')} |';
  }
  return out != null ? out.join('\n') : src;
}
