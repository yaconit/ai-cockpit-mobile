import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

/// 扫码页：扫二维码，命中指定 scheme 即返回该字符串。
/// [accept] 决定接受哪种码：
///   - 默认（null）：绑定用 cockpit://iot?...
///   - TunnelScan：隧道配对用 CockpitTunnel://pair/v1?code=&s=
class ScanPage extends StatefulWidget {
  const ScanPage({super.key, this.accept});

  /// 接受判据：传入原始二维码字符串，返回是否接受。
  final bool Function(String code)? accept;

  static bool tunnelScheme(String code) {
    final u = Uri.tryParse(code);
    return u != null && u.scheme == 'cockpittunnel' && u.host == 'pair';
  }

  // 统一配网码 v2：scheme/host 仍是 cockpit://iot，只加路径段 /v2（向后兼容旧 App）。
  static bool unifiedScheme(String code) {
    final u = Uri.tryParse(code);
    return u != null && u.scheme == 'cockpit' && u.host == 'iot' && u.path.contains('/v2');
  }

  @override
  State<ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends State<ScanPage> {
  bool _handled = false;
  final MobileScannerController _controller = MobileScannerController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _accept(String code) {
    if (_handled) return;
    final ok = widget.accept != null ? widget.accept!(code) : code.startsWith('cockpit://iot');
    if (ok) {
      _handled = true;
      Navigator.of(context).pop(code);
    }
  }

  // 相册选图→解码二维码（不依赖相机权限）。解不出/非二维码友好提示。
  Future<void> _pickFromGallery() async {
    final picker = ImagePicker();
    XFile? img;
    try {
      img = await picker.pickImage(source: ImageSource.gallery);
    } catch (_) {
      // MIUI 选图时会重建 Activity，image_picker 回传通道已关闭抛
      // "Cannot add event after closing"，但结果已存 native cache，retrieveLostData 取回。
      img = await _recoverLostImage(picker);
    }
    if (img == null || !mounted) return;
    BarcodeCapture? cap;
    try {
      cap = await _controller.analyzeImage(img.path);
    } catch (_) {
      cap = null;
    }
    if (!mounted) return;
    final code = (cap != null && cap.barcodes.isNotEmpty) ? (cap.barcodes.first.rawValue ?? '') : '';
    if (code.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('图片中未识别到二维码')));
      return;
    }
    final ok = widget.accept != null ? widget.accept!(code) : code.startsWith('cockpit://iot');
    if (!ok) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('二维码内容不是配网码')));
      return;
    }
    _handled = true;
    Navigator.of(context).pop(code);
  }

  // 从 image_picker 的 lost-data cache 取回被 Activity 重建丢掉的图片。
  Future<XFile?> _recoverLostImage(ImagePicker picker) async {
    try {
      final r = await picker.retrieveLostData();
      if (r.isEmpty) return null;
      return r.file;
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('扫码绑定'),
        actions: [
          IconButton(
            icon: const Icon(Icons.photo_library_outlined),
            tooltip: '从相册选择',
            onPressed: _pickFromGallery,
          ),
        ],
      ),
      body: Stack(
        children: [
          MobileScanner(
            controller: _controller,
            errorBuilder: (context, error, errorBox) => Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.no_photography_outlined, color: Colors.white70, size: 56),
                  const SizedBox(height: 12),
                  Text('相机不可用：${error.errorCode.name}',
                      style: const TextStyle(color: Colors.white70)),
                  const SizedBox(height: 8),
                  Text('请在系统设置里允许本应用使用相机',
                      style: TextStyle(color: Colors.white60, fontSize: 13)),
                ],
              ),
            ),
            onDetect: (capture) {
              if (_handled) return;
              final code = capture.barcodes.isEmpty ? '' : capture.barcodes.first.rawValue ?? '';
              if (code.isEmpty) return;
              _accept(code);
            },
          ),
          Center(
            child: Container(
              width: 240,
              height: 240,
              decoration: BoxDecoration(
                border: Border.all(color: Colors.white, width: 3),
                borderRadius: BorderRadius.circular(16),
              ),
            ),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 60,
            child: Text(
              '将二维码对准取景框',
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 15),
            ),
          ),
        ],
      ),
    );
  }
}
