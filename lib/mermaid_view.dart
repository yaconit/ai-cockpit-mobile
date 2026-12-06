import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

/// 用离线 mermaid.min.js（assets/mermaid/）在 WebView 里把 mermaid 源码渲染成图。
/// fullscreen=false：列表内预览，SVG 撑满宽度，点击进全屏。
/// fullscreen=true：全屏查看，SVG 用原始尺寸，支持双指缩放。渲染失败回退普通代码块。
class MermaidView extends StatefulWidget {
  final String code;
  final bool fullscreen;
  const MermaidView(this.code, {super.key, this.fullscreen = false});

  @override
  State<MermaidView> createState() => _MermaidViewState();
}

class _MermaidViewState extends State<MermaidView> {
  double _height = 240;
  bool _failed = false;
  String? _js;
  WebViewController? _controller;

  @override
  void initState() {
    super.initState();
    rootBundle.loadString('assets/mermaid/mermaid.min.js').then((s) {
      if (mounted) setState(() => _js = s);
    }).catchError((_) {
      if (mounted) setState(() => _failed = true);
    });
  }

  String _html() {
    final code = jsonEncode(widget.code);
    // 两种场景 SVG 都撑满 WebView 宽度（sequence 图按屏宽放大）。区别：全屏允许 overflow:auto 平移缩放，列表内 hidden。
    final overflow = widget.fullscreen ? 'auto' : 'hidden';
    // 列表内：WebView 吞触摸事件，外层 GestureDetector 收不到 onTap，改由 JS click 回传 tap channel 触发全屏。
    final tapJs = widget.fullscreen
        ? ''
        : "document.getElementById('c').addEventListener('click', function(){ tap.postMessage('tap'); });";
    return '''
<!DOCTYPE html><html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0, user-scalable=yes">
<style>html,body{margin:0;padding:0;background:transparent;overflow:$overflow;font-family:sans-serif;}
#c{display:flex;justify-content:center;}
pre.mermaid{margin:0;}
svg{width:100%!important;max-width:none!important;height:auto;}</style>
<script>${_js}</script>
</head><body><div id="c"></div>
<script>
try {
  mermaid.initialize({startOnLoad:false, theme:'neutral', securityLevel:'loose', flowchart:{useMaxWidth:false}, sequence:{useMaxWidth:false}});
  var code = $code;
  mermaid.render('g'+Date.now(), code).then(function(result){
    document.getElementById('c').innerHTML = result.svg;
    var el = document.getElementById('c').querySelector('svg');
    if(el){el.style.maxWidth='none';el.style.width='100%';}
    var h = document.getElementById('c').scrollHeight || document.body.scrollHeight;
    resize.postMessage(String(h));
    $tapJs
  }).catch(function(e){
    fail.postMessage((e && e.message) ? (e.message + ' | ' + String(e)) : String(e));
  });
} catch(e) {
  fail.postMessage((e && e.message) ? (e.message + ' | ' + String(e)) : String(e));
}
</script></body></html>
''';
  }

  void _buildController() {
    final c = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.transparent)
      ..addJavaScriptChannel('resize', onMessageReceived: (m) {
        final h = (double.tryParse(m.message) ?? _height).clamp(80.0, 6000.0);
        if (mounted && (h - _height).abs() > 2) setState(() => _height = h + 8);
      })
      ..addJavaScriptChannel('fail', onMessageReceived: (m) {
        debugPrint('[MERMAID-FAIL] ${m.message}');
        if (mounted) setState(() => _failed = true);
      });
    if (!widget.fullscreen) {
      c.addJavaScriptChannel('tap', onMessageReceived: (_) {
        if (mounted) _openFullscreen();
      });
    }
    c
      ..setNavigationDelegate(NavigationDelegate(
        onWebResourceError: (e) {
          debugPrint('[MERMAID-WEBERR] ${e.errorCode} ${e.description}');
          if (mounted) setState(() => _failed = true);
        },
      ))
      ..loadHtmlString(_html());
    final platform = c.platform;
    if (platform is AndroidWebViewController) {
      platform.enableZoom(true);
    }
    _controller = c;
  }

  Widget _fallback() {
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: const Color(0xFF282C34),
        borderRadius: BorderRadius.circular(8),
      ),
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.all(12),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Text(widget.code,
            style: const TextStyle(fontSize: 13, fontFamily: 'monospace', height: 1.4, color: Color(0xFFABB2BF))),
      ),
    );
  }

  void _openFullscreen() {
    Navigator.of(context).push(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => _MermaidFullscreen(widget.code),
    ));
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) return _fallback();
    if (_js == null) {
      return const SizedBox(height: 240, width: double.infinity);
    }
    if (_controller == null) _buildController();
    if (widget.fullscreen) {
      // 全屏：WebView 不设固定高度，撑满可用空间；HTML overflow:auto + SVG 撑满屏宽，pinch 缩放/平移生效。
      return Expanded(
        child: WebViewWidget(controller: _controller!),
      );
    }
    final web = SizedBox(
      height: _height,
      child: WebViewWidget(controller: _controller!),
    );
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 4),
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(8),
      ),
      child: web,
    );
  }
}

/// 全屏查看 mermaid：独立 WebView（不被聊天 ListView 抢手势），SVG 原始尺寸 + 双指缩放。
class _MermaidFullscreen extends StatelessWidget {
  final String code;
  const _MermaidFullscreen(this.code);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        title: const Text('时序图'),
        leading: IconButton(
          icon: const Icon(Icons.close),
          onPressed: () => Navigator.of(context).pop(),
        ),
      ),
      body: SafeArea(
        child: Column(
          children: [
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 6),
              child: Text('双指缩放查看', style: TextStyle(fontSize: 12, color: Colors.grey)),
            ),
            MermaidView(code, fullscreen: true),
          ],
        ),
      ),
    );
  }
}
