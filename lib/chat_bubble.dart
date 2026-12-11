import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_svg/flutter_svg.dart';

import 'chat_item.dart';
import 'file_open.dart';
import 'image_preview.dart';
import 'md_media.dart';
import 'md_table_fix.dart';
import 'md_builders.dart';
import 'theme_colors.dart';
import 'top_toast.dart';

/// 单条聊天气泡渲染（从 device_bubbles.dart 拆出，渲染行为不变）。
class ChatBubble extends StatelessWidget {
  const ChatBubble({
    super.key,
    required this.item,
    required this.seed,
    required this.onTapVideo,
    required this.onTapImage,
    required this.onTapAudio,
    required this.mediaUrl,
    required this.askAI,
    this.avatarBuilder,
  });

  final ChatItem item;
  final Color seed;
  final ValueChanged<String> onTapVideo;
  final ValueChanged<Uint8List> onTapImage;
  final VoidCallback onTapAudio;
  // 把正文里的 MEDIA:<本地路径> 行转成网关可取字节 URL（/device/media）。
  final String Function(String path) mediaUrl;
  // 长按选区菜单「问AI」：把选中文本交给 main 填入输入框。
  final ValueChanged<String> askAI;
  // 群聊头像：按 ChatItem 解析头像 widget（null=不显示头像）。
  final Widget Function(ChatItem)? avatarBuilder;

  @override
  Widget build(BuildContext context) {
    if (item.isText) {
      final user = item.isUser;
      // 正在播报的气泡（highlight != -1）= 正在发言：白底 + 左侧 seed 竖条强调，不整框平铺底色。
      final speaking = !user && item.highlight != -1;
      final pal = ThemePalette.of(context);
      final bubble = Container(
        constraints: const BoxConstraints(maxWidth: 320),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: user ? seed : pal.surface,
          borderRadius: BorderRadius.circular(16),
          border: speaking ? Border(left: BorderSide(width: 3, color: seed)) : null,
          boxShadow: [
            BoxShadow(
              color: speaking ? seed.withValues(alpha: 0.18) : pal.cardShadow,
              blurRadius: speaking ? 14 : 10,
              offset: const Offset(0, 2),
            ),
          ],
        ),
        child: _bubbleText(item, user, context),
      );
      final actions = _BubbleActions(item: item, seed: seed, user: user);
      // 群聊：非用户气泡左侧头像 + 上方发送者名（谁说的）。
      if (!user && item.senderName.isNotEmpty) {
        return Padding(
          padding: const EdgeInsets.only(bottom: 2),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (avatarBuilder != null)
                Padding(
                  padding: const EdgeInsets.only(right: 8, top: 2),
                  child: avatarBuilder!(item),
                ),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(left: 4, bottom: 2),
                      child: Text(item.senderName, style: TextStyle(fontSize: 12, color: Colors.grey.shade600)),
                    ),
                    Align(alignment: Alignment.centerLeft, child: bubble),
                    actions,
                  ],
                ),
              ),
            ],
          ),
        );
      }
      return Padding(
        padding: const EdgeInsets.only(bottom: 2),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: user ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          children: [
            Align(alignment: user ? Alignment.centerRight : Alignment.centerLeft, child: bubble),
            actions,
          ],
        ),
      );
    }
    if (item.isVideo) {
      return Align(
        alignment: Alignment.centerLeft,
        child: GestureDetector(
          onTap: () => onTapVideo(item.videoUrl),
          child: Container(
            width: 200, height: 120,
            decoration: BoxDecoration(
              color: const Color(0xFF1F2937),
              borderRadius: BorderRadius.circular(16),
            ),
            child: const Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.play_circle_fill, size: 40, color: Colors.white),
                  SizedBox(height: 6),
                  Text('视频', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white)),
                ],
              ),
            ),
          ),
        ),
      );
    }
    if (item.isAudio) {
      return Align(
        alignment: Alignment.centerLeft,
        child: GestureDetector(
          onTap: onTapAudio,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: ThemePalette.of(context).surface,
              borderRadius: BorderRadius.circular(16),
              boxShadow: [BoxShadow(color: ThemePalette.of(context).cardShadow, blurRadius: 10, offset: const Offset(0, 2))],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  item.playing && !item.paused ? Icons.pause_circle_filled : Icons.play_circle_outline,
                  size: 20, color: seed,
                ),
                const SizedBox(width: 8),
                Text(item.paused ? '语音（已暂停）' : '语音', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: ThemePalette.of(context).text)),
              ],
            ),
          ),
        ),
      );
    }
    if (item.isFile) {
      return Align(
        alignment: item.isUser ? Alignment.centerRight : Alignment.centerLeft,
        child: GestureDetector(
          onTap: () => _openFile(context, item.fileUrl),
          child: Container(
            constraints: const BoxConstraints(maxWidth: 280),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: ThemePalette.of(context).surface,
              borderRadius: BorderRadius.circular(16),
              boxShadow: [BoxShadow(color: ThemePalette.of(context).cardShadow, blurRadius: 10, offset: const Offset(0, 2))],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.insert_drive_file_outlined, size: 28, color: seed),
                const SizedBox(width: 10),
                Flexible(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(item.fileName, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: ThemePalette.of(context).text), overflow: TextOverflow.ellipsis),
                      const SizedBox(height: 2),
                      const Text('点击复制下载链接', style: TextStyle(fontSize: 11, color: Color(0xFF9CA3AF))),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }
    if (item.audioUrl.isNotEmpty) {
      return Align(
        alignment: item.isUser ? Alignment.centerRight : Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 320),
          child: AudioEmbed(url: item.audioUrl),
        ),
      );
    }
    if (item.imageUrl.isNotEmpty) {
      final url = item.imageUrl;
      final isSvg = url.toLowerCase().contains('.svg');
      return Align(
        alignment: item.isUser ? Alignment.centerRight : Alignment.centerLeft,
        child: GestureDetector(
          onTap: () => showImagePreview(context, url: url),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 240, maxHeight: 300),
              child: isSvg
                  ? SvgPicture.network(url, fit: BoxFit.contain,
                      placeholderBuilder: (_) => Container(width: 200, height: 120, color: Colors.grey.shade200),
                      // SVG 无固有尺寸时 SvgPicture 会报错，回退文件卡片式占位避免破图。
                      errorBuilder: (_, __, ___) => Container(
                        width: 200, height: 120,
                        color: Colors.grey.shade200,
                        child: const Icon(Icons.broken_image_outlined, color: Colors.grey),
                      ))
                  : Image.network(url, fit: BoxFit.contain,
                      errorBuilder: (_, __, ___) => Container(
                        width: 200, height: 120,
                        color: Colors.grey.shade200,
                        child: const Icon(Icons.broken_image_outlined, color: Colors.grey),
                      )),
            ),
          ),
        ),
      );
    }
    final bytes = item.image!;
    return Align(
      alignment: item.isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        onTap: () => onTapImage(bytes),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 240, maxHeight: 300),
            child: Image.memory(bytes, fit: BoxFit.contain,
                errorBuilder: (_, __, ___) => Container(
                  width: 200, height: 120,
                  color: Colors.grey.shade200,
                  child: const Icon(Icons.broken_image_outlined, color: Colors.grey),
                )),
          ),
        ),
      ),
    );
  }

  // 文件气泡点击：优先起系统「打开方式」选择器（选已装 App 打开/保存）；失败回退直接打开；再失败复制下载链接。
  Future<void> _openFile(BuildContext context, String url) async {
    if (await openWithChooser(url, '*/*')) return;
    final uri = Uri.parse(url);
    final can = await canLaunchUrl(uri).catchError((_) => false);
    final ok = can && await launchUrl(uri, mode: LaunchMode.externalApplication).catchError((_) => false);
    if (!ok) {
      Clipboard.setData(ClipboardData(text: url));
      showTopToast(context, '无法打开，下载链接已复制');
    }
  }

  Widget _bubbleText(ChatItem item, bool user, BuildContext context) {
    final baseColor = user ? Colors.white : ThemePalette.of(context).text;
    // 剥正文里的 MEDIA:<本地路径> 行转成媒体/文件卡片（user 气泡也剥：群发图回推 content=MEDIA:）。
    final textLines = <String>[];
    final media = <Widget>[];
    for (final line in item.text.split('\n')) {
      final m = _mediaRe.firstMatch(line);
      if (m == null) {
        textLines.add(line);
        continue;
      }
      final before = line.substring(0, m.start).trim();
      if (before.isNotEmpty) textLines.add(before);
      final path = m.group(1)?.trim() ?? '';
      if (path.isEmpty) continue;
      media.add(_mediaCard(path, context));
    }
    final clean = textLines.join('\n');
    if (user) {
      // 用户气泡：纯文本（用户输入不含 markdown，不渲染）。
      final textWidget = Text(clean, style: TextStyle(fontSize: 15, height: 1.5, color: baseColor));
      if (media.isEmpty) return textWidget;
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [textWidget, ...media]);
    }
    Widget textWidget;
    // sentences 非空（已开始逐句播报）即进块级渲染+高亮分支：splitMarkdownBlocks 渲染全部已到达内容
    // （含流式后续 token 切出的尾部块），当前朗读句归一化命中哪个块就块级高亮，与语音同步不等全文到齐。
    if (item.sentences.isNotEmpty) {
      // 逐句播报：整段一次性 markdown 渲染（与 history 路径一致）。
      // 不再 splitMarkdownBlocks 切块：高亮已取消，切块是为逐句高亮服务；流式中途 token 会把
      // 表格/列表/代码块切成半截块逐块渲染 → 实时流渲染错乱。整段渲染与退出重进结果统一。
      // 渲染源：只用 subtitle 累积的 item.text。speak_text 整句语音文本只进 sentences 供高亮配对，
      // 不进气泡正文（音频走 PCM、字幕走 subtitle token 流，整句文本不该重复显示）。
      final src = clean;
      textWidget = _markdown(context, src, false, baseColor, selectable: !_hasTable(src));
    } else if (_hasMarkdown(clean)) {
      textWidget = _markdown(context, clean, false, baseColor, selectable: !_hasTable(clean));
    } else {
      // 纯文本/多段落（仅 \n 分段）：整段单个 SelectableText，支持跨段连续选区。
      textWidget = SelectableText(
        clean,
        style: TextStyle(fontSize: 15, height: 1.5, color: baseColor),
        contextMenuBuilder: _mdContextMenu,
      );
    }
    if (media.isEmpty) return textWidget;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [textWidget, ...media],
    );
  }

  static final RegExp _mediaRe = RegExp(r'MEDIA:(.*)');

  // 含任一 markdown 标记（代码块/标题/列表/表格/图片/链接/粗斜体/分隔线）→ 走富文本渲染；
  // 纯文字+换行→整段单个 SelectableText（可跨段选）。判定保守：宁可误判走富文本也不丢格式。
  static final RegExp _mdMarkRe = RegExp(
    r'```|\n?\s*#{1,6}\s|\n\s*[-*+]\s|\n\s*\d+\.\s|\n\s*\||!\[|\[[^\]]*\]\(|\*\*|__|^---\s*$|^\*\*\*\s*$',
    multiLine: true,
  );
  bool _hasMarkdown(String t) => _mdMarkRe.hasMatch(t);

  // 含表格行（行首可选空格 + 竖线）：表格需横向滚动，而 MarkdownBody selectable=true 的 SelectableRegion
  // 会拦截水平拖拽手势用于选词 → 表格滚不动。含表格时禁用选择以让出滚动手势。
  static final RegExp _tableRe = RegExp(r'^\s*\|', multiLine: true);
  bool _hasTable(String t) => _tableRe.hasMatch(t);

  // 实时正文里的 MEDIA 行 → 媒体/文件卡片（URL 走 mediaUrl 闭包 = /device/media）。
  Widget _mediaCard(String path, BuildContext context) {
    final url = mediaUrl(path);
    final ext = _extOf(path);
    const imgExt = {'png', 'jpg', 'jpeg', 'gif', 'webp', 'bmp'};
    const audioExt = {'wav', 'mp3', 'm4a', 'aac', 'ogg', 'flac'};
    const videoExt = {'mp4', 'mov', 'webm', 'mkv', 'avi'};
    if (imgExt.contains(ext)) {
      return Padding(
        padding: const EdgeInsets.only(top: 6),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 240, maxHeight: 300),
            child: Image.network(url, fit: BoxFit.contain,
                errorBuilder: (_, __, ___) => Container(
                  width: 200, height: 120, color: Colors.grey.shade200,
                  child: const Icon(Icons.broken_image_outlined, color: Colors.grey),
                )),
          ),
        ),
      );
    }
    if (audioExt.contains(ext)) {
      return Padding(
        padding: const EdgeInsets.only(top: 6),
        child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 320), child: AudioEmbed(url: url)),
      );
    }
    if (videoExt.contains(ext)) {
      return Padding(
        padding: const EdgeInsets.only(top: 6),
        child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 320), child: VideoEmbed(url: url)),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: GestureDetector(
        onTap: () => _openFile(context, url),
        child: Container(
          constraints: const BoxConstraints(maxWidth: 280),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: const Color(0xFFF3F4F6),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.insert_drive_file_outlined, size: 28, color: seed),
              const SizedBox(width: 10),
              Flexible(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_nameOf(path), style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: Color(0xFF1F2937)), overflow: TextOverflow.ellipsis),
                    const SizedBox(height: 2),
                    const Text('点击复制下载链接', style: TextStyle(fontSize: 11, color: Color(0xFF9CA3AF))),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _extOf(String path) {
    final q = path.indexOf('?');
    final p = q >= 0 ? path.substring(0, q) : path;
    return p.contains('.') ? p.substring(p.lastIndexOf('.') + 1).toLowerCase() : '';
  }

  String _nameOf(String path) {
    final q = path.indexOf('?');
    final p = q >= 0 ? path.substring(0, q) : path;
    final seg = p.split(RegExp(r'[\\/]')).last;
    return seg.isEmpty ? path : seg;
  }

  static final RegExp _normRe = RegExp(r'[\s\p{P}]', unicode: true);
  String _norm(String s) => s.replaceAll(_normRe, '');

  // 当前朗读句与渲染块的高亮匹配：双向包含。speak_text 句粒度与 splitMarkdownBlocks 句粒度不一定一致：
  // 一句可能跨多个 block（block 比 spoken 短），也可能一个 block 含多句（block 比 spoken 长）。
  // 任一方向包含即判命中，避免粒度不一致时 contains 单向失败致整段不高亮。
  bool _hit(String block, String spoken) {
    if (spoken.isEmpty) return false;
    final nb = _norm(block);
    if (nb.isEmpty) return false;
    return nb.contains(spoken) || spoken.contains(nb);
  }

  // 按 markdown 块边界切 text：代码围栏 / 连续表格 / 连续列表 / 普通段落各为一个完整块。
  // fence 优先：``` / ~~~ 开栏后整块吞到配平闭栏（块内 | / - 不误判表格/列表）；
  // 未闭合围栏（流式中途）吞到末尾当一个块，不渲染出裸 ```。
  List<String> splitMarkdownBlocks(String text) {
    final lines = text.split('\n');
    final blocks = <String>[];
    final buf = <String>[];
    void flush() {
      if (buf.isNotEmpty) {
        // 普通段落按句切（与 core split_sentences 同口径：。！？；\n），使逐句高亮只亮当前句；
        // 代码围栏/表格/列表走上面分支整块不切，不会被切碎。
        blocks.addAll(_splitSentences(buf.join('\n')));
        buf.clear();
      }
    }
    var i = 0;
    while (i < lines.length) {
      final line = lines[i];
      final fence = _fenceMarker(line);
      if (fence != null) {
        flush();
        final block = <String>[line];
        i++;
        var closed = false;
        while (i < lines.length) {
          block.add(lines[i]);
          if (_isFenceClose(lines[i], fence)) {
            closed = true;
            i++;
            break;
          }
          i++;
        }
        // 未闭合：整块（含开栏到末尾）仍作为一个 block，不拆。
        blocks.add(block.join('\n'));
        continue;
      }
      if (_isTableLine(line)) {
        flush();
        final block = <String>[];
        while (i < lines.length && _isTableLine(lines[i])) {
          block.add(lines[i]);
          i++;
        }
        blocks.add(block.join('\n'));
        continue;
      }
      if (_isListLine(line)) {
        flush();
        final block = <String>[];
        while (i < lines.length && (_isListLine(lines[i]) || _isListContinuation(lines[i]))) {
          block.add(lines[i]);
          i++;
        }
        blocks.add(block.join('\n'));
        continue;
      }
      if (line.trim().isEmpty) {
        flush();
        i++;
        continue;
      }
      // 普通段落：连续非空非特殊行。
      buf.add(line);
      i++;
    }
    flush();
    return blocks;
  }

  static final RegExp _fenceRe = RegExp(r'^ {0,3}(`{3,}|~{3,})');
  String? _fenceMarker(String line) => _fenceRe.firstMatch(line)?.group(1);

  // 普通段落按句末标点切句（与 core split_sentences 同口径：。！？；\n），标点归入前句。
  // 仅对无 markdown 结构的纯文本段落调用，代码块/表格/列表不走这里不会被切碎。
  List<String> _splitSentences(String text) {
    final out = <String>[];
    final cur = StringBuffer();
    for (final r in text.runes) {
      final ch = String.fromCharCode(r);
      cur.write(ch);
      if (ch == '。' || ch == '！' || ch == '？' || ch == '；' || ch == '\n') {
        final s = cur.toString();
        if (s.trim().isNotEmpty) out.add(s);
        cur.clear();
      }
    }
    if (cur.toString().trim().isNotEmpty) out.add(cur.toString());
    return out.isEmpty ? [text] : out;
  }
  bool _isFenceClose(String line, String marker) {
    final m = _fenceRe.firstMatch(line)?.group(1);
    return m != null && m[0] == marker[0] && m.length >= marker.length;
  }

  bool _isTableLine(String line) => line.trimLeft().startsWith('|');
  static final RegExp _listRe = RegExp(r'^\s*([-*+]|\d+[.)])\s+');
  bool _isListLine(String line) => _listRe.hasMatch(line);
  // 列表项缩进续行（非空、缩进≥2、不是新列表项/表格/围栏）。
  bool _isListContinuation(String line) {
    if (line.trim().isEmpty) return false;
    if (_isListLine(line) || _isTableLine(line) || _fenceMarker(line) != null) return false;
    return RegExp(r'^\s{2,}').hasMatch(line);
  }

  // 单句 markdown：当前朗读句用底色容器 + 文字变 seed 色高亮（与 TTS 逐句对齐）。
  // selectable=false 时内层 markdown 不单独选（由外层 SelectionArea 接管跨块选区）。
  Widget _mdSentence(BuildContext context, String text, bool active, Color baseColor, {bool selectable = true}) {
    if (!active) return _markdown(context, text, false, baseColor, selectable: selectable);
    return Container(
      decoration: BoxDecoration(
        color: seed.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
      child: _markdown(context, text, true, baseColor, selectable: selectable),
    );
  }

  Widget _markdown(BuildContext context, String text, bool active, Color baseColor, {bool selectable = true}) {
    final color = active ? seed : baseColor;
    final pal = ThemePalette.of(context);
    final codeBg = pal.inlineCodeBg;
    final base = MarkdownStyleSheet(
      p: TextStyle(fontSize: 15, height: 1.6, color: color),
      listBullet: TextStyle(fontSize: 15, height: 1.6, color: color),
      h1: TextStyle(fontSize: 18, height: 1.5, color: color, fontWeight: FontWeight.w700),
      h2: TextStyle(fontSize: 16.5, height: 1.5, color: color, fontWeight: FontWeight.w700),
      h3: TextStyle(fontSize: 15.5, height: 1.5, color: color, fontWeight: FontWeight.w700),
      h4: TextStyle(fontSize: 15, height: 1.5, color: color, fontWeight: FontWeight.w700),
      h5: TextStyle(fontSize: 15, height: 1.5, color: color, fontWeight: FontWeight.w700),
      h6: TextStyle(fontSize: 15, height: 1.5, color: color, fontWeight: FontWeight.w700),
      strong: TextStyle(color: color, fontWeight: FontWeight.w700),
      em: TextStyle(color: color, fontStyle: FontStyle.italic),
      blockquote: TextStyle(fontSize: 15, height: 1.6, color: color),
      tableBody: TextStyle(fontSize: 14, height: 1.5, color: color),
      tableHead: TextStyle(fontSize: 14, height: 1.5, color: color, fontWeight: FontWeight.w700),
      code: TextStyle(fontSize: 13, color: color, backgroundColor: codeBg),
      tableCellsDecoration: BoxDecoration(border: Border.all(color: pal.tableBorder)),
      // 官方内置表格滚动：tableColumnWidth 为 IntrinsicColumnWidth 时，flutter_markdown_plus 自动包
      // SingleChildScrollView(horizontal)+Scrollbar（builder.dart:448）。默认 FlexColumnWidth 会均分列宽
      // 窄屏挤成一列一字且不溢出→滚不动。IntrinsicColumnWidth 按内容撑开，超出屏宽官方自动可滚。
      tableColumnWidth: const IntrinsicColumnWidth(),
      tableBorder: TableBorder.all(color: pal.tableBorder, width: 1),
      tableScrollbarThumbVisibility: false,
      blockquoteDecoration: BoxDecoration(
        color: pal.chipBg,
        border: Border(left: BorderSide(width: 3, color: pal.tableBorder)),
      ),
      horizontalRuleDecoration: BoxDecoration(border: Border(top: BorderSide(width: 1, color: pal.divider))),
      blockSpacing: 6,
    );
    return MarkdownBody(
      data: fixTableSeparators(text),
      styleSheet: base,
      builders: {'pre': CodeBlockBuilder(), 'a': LinkBuilder()},
      imageBuilder: mdImageBuilder,
      selectable: selectable,
      contextMenuBuilder: _mdContextMenu,
      shrinkWrap: true,
    );
  }

  // SelectionArea（播报态跨块选区）的长按菜单：复制/全选/问AI，取选区内容走 getSelectedContent。
  Widget _regionContextMenu(BuildContext context, SelectableRegionState state) {
    return AdaptiveTextSelectionToolbar.buttonItems(
      anchors: state.contextMenuAnchors,
      buttonItems: <ContextMenuButtonItem>[
        ContextMenuButtonItem(
          label: '复制',
          type: ContextMenuButtonType.copy,
          onPressed: () => state.copySelection(SelectionChangedCause.toolbar),
        ),
        ContextMenuButtonItem(
          label: '全选',
          type: ContextMenuButtonType.selectAll,
          onPressed: () => state.selectAll(SelectionChangedCause.toolbar),
        ),
        ContextMenuButtonItem(
          label: '问AI',
          type: ContextMenuButtonType.custom,
          onPressed: () async {
            // SelectableRegionState 不暴露 getSelectedContent，走剪贴板中转取选区文本。
            state.copySelection(SelectionChangedCause.toolbar);
            final data = await Clipboard.getData(Clipboard.kTextPlain);
            final sel = data?.text;
            if (sel != null && sel.trim().isNotEmpty) askAI(sel);
          },
        ),
      ],
    );
  }

  // 长按选区菜单完全自定义：只放「复制」「全选」，屏蔽系统/第三方注入项（问AI/Share 等）。
  Widget _mdContextMenu(BuildContext context, EditableTextState state) {
    return AdaptiveTextSelectionToolbar.buttonItems(
      anchors: state.contextMenuAnchors,
      buttonItems: <ContextMenuButtonItem>[
        ContextMenuButtonItem(
          label: '复制',
          type: ContextMenuButtonType.copy,
          onPressed: () => state.copySelection(SelectionChangedCause.toolbar),
        ),
        ContextMenuButtonItem(
          label: '全选',
          type: ContextMenuButtonType.selectAll,
          onPressed: () => state.selectAll(SelectionChangedCause.toolbar),
        ),
        ContextMenuButtonItem(
          label: '问AI',
          type: ContextMenuButtonType.custom,
          onPressed: () {
            final ev = state.textEditingValue;
            final sel = ev.selection.textInside(ev.text);
            if (sel.trim().isNotEmpty) askAI(sel);
          },
        ),
      ],
    );
  }
}

// 全局本地 TTS（flutter_tts）：多条气泡共用一个引擎，新播报前停旧的。
final FlutterTts _bubbleTts = FlutterTts();

// 文本气泡下方操作栏：时间 + 复制 + 本地播报。
class _BubbleActions extends StatefulWidget {
  const _BubbleActions({required this.item, required this.seed, required this.user});
  final ChatItem item;
  final Color seed;
  final bool user;

  @override
  State<_BubbleActions> createState() => _BubbleActionsState();
}

class _BubbleActionsState extends State<_BubbleActions> {
  bool _playing = false;

  @override
  void dispose() {
    if (_playing) {
      _bubbleTts.stop();
      widget.item.ttsPlaying = false;
    }
    super.dispose();
  }

  String _fmtTime(int ms) {
    if (ms <= 0) return '';
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    final now = DateTime.now();
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    final hm = '$hh:$mm';
    if (dt.year == now.year && dt.month == now.month && dt.day == now.day) return hm;
    final mo = dt.month.toString().padLeft(2, '0');
    final dd = dt.day.toString().padLeft(2, '0');
    if (dt.year == now.year) return '$mo-$dd $hm';
    return '${dt.year}-$mo-$dd $hm';
  }

  Future<void> _toggleSpeak() async {
    final text = _plainText(widget.item.text);
    if (text.isEmpty) return;
    if (_playing) {
      await _bubbleTts.stop();
      if (mounted) setState(() => _playing = false);
      widget.item.ttsPlaying = false;
      return;
    }
    await _bubbleTts.stop();
    try {
      await _bubbleTts.setLanguage('zh-CN');
      await _bubbleTts.awaitSpeakCompletion(true);
    } catch (_) {}
    if (mounted) setState(() => _playing = true);
    widget.item.ttsPlaying = true;
    await _bubbleTts.speak(text);
    if (mounted) setState(() => _playing = false);
    widget.item.ttsPlaying = false;
  }

  // 剥 markdown 标记与 MEDIA 行，只留可朗读的纯文本。
  String _plainText(String raw) {
    final lines = <String>[];
    for (final line in raw.split('\n')) {
      if (line.trim().startsWith('MEDIA:')) continue;
      lines.add(line);
    }
    var t = lines.join('\n');
    t = t.replaceAll(RegExp(r'```[\s\S]*?```'), '');
    t = t.replaceAll(RegExp(r'`([^`]*)`'), r'$1');
    t = t.replaceAll(RegExp(r'!\[[^\]]*\]\([^)]*\)'), '');
    t = t.replaceAll(RegExp(r'\[([^\]]*)\]\([^)]*\)'), r'$1');
    t = t.replaceAll(RegExp(r'[#*_>~]'), '');
    return t.trim();
  }

  void _copy() {
    Clipboard.setData(ClipboardData(text: widget.item.text));
    showTopToast(context, '已复制');
  }

  @override
  Widget build(BuildContext context) {
    final pal = ThemePalette.of(context);
    final time = _fmtTime(widget.item.tsMs);
    final iconColor = pal.text.withValues(alpha: 0.55);
    return Padding(
      padding: EdgeInsets.only(top: 2, left: widget.user ? 0 : 4, right: widget.user ? 4 : 0),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (time.isNotEmpty)
            Text(time, style: TextStyle(fontSize: 11, color: iconColor)),
          if (time.isNotEmpty) const SizedBox(width: 8),
          GestureDetector(
            onTap: _copy,
            child: Icon(Icons.copy_rounded, size: 16, color: iconColor),
          ),
          const SizedBox(width: 10),
          GestureDetector(
            onTap: _toggleSpeak,
            child: Icon(_playing ? Icons.volume_off_rounded : Icons.volume_up_rounded, size: 16, color: _playing ? widget.seed : iconColor),
          ),
        ],
      ),
    );
  }
}