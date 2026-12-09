import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';

import 'conn_diag.dart';
import 'file_open.dart';

/// 应用界面承载页：WebView 加载 PC 端应用的 UI（http://<host>:<port>/）。
class AppWebPage extends StatefulWidget {
  const AppWebPage({super.key, required this.title, required this.url});
  final String title;
  final String url;

  @override
  State<AppWebPage> createState() => _AppWebPageState();
}

class _AppWebPageState extends State<AppWebPage> {
  late final WebViewController _controller;
  bool _loading = true;
  String _err = '';

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.white)
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) { if (mounted) setState(() => _loading = true); },
          onPageFinished: (_) { if (mounted) setState(() => _loading = false); },
          onWebResourceError: (e) {
            if (e.isForMainFrame == true && mounted) {
              setState(() {
                _loading = false;
                _err = '无法连接应用：${e.description}';
              });
            }
          },
        ),
      )
      ..loadRequest(Uri.parse(widget.url));
    // 网页 <input type=file> 上传按钮：调起原生文件选择器，选中后回传 file:// URI。
    final platform = _controller.platform;
    if (platform is AndroidWebViewController) {
      platform.setOnShowFileSelector((params) async {
        final path = await pickNativeFile();
        if (path == null || path.isEmpty) return const <String>[];
        return <String>['file://$path'];
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Theme.of(context).colorScheme.surface,
        foregroundColor: Theme.of(context).colorScheme.onSurface,
        elevation: 0,
        title: Text(widget.title, style: const TextStyle(fontWeight: FontWeight.w600)),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: '刷新',
            onPressed: () {
              setState(() { _err = ''; _loading = true; });
              _controller.reload();
            },
          ),
        ],
      ),
      body: Stack(
        children: [
          if (_err.isNotEmpty)
            Center(child: Text(_err, style: TextStyle(color: Colors.grey.shade500)))
          else
            WebViewWidget(controller: _controller),
          if (_loading)
            const Align(
              alignment: Alignment.topCenter,
              child: LinearProgressIndicator(minHeight: 2, color: kSeed, backgroundColor: Colors.transparent),
            ),
        ],
      ),
    );
  }
}
