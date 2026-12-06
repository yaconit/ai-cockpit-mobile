import 'dart:typed_data';

import 'package:flutter/material.dart';

// 全屏图片预览：黑底 + InteractiveViewer 缩放，点任意处关闭。bytes（本地图）与 url（网络图）共用。
void showImagePreview(BuildContext context, {Uint8List? bytes, String? url}) {
  Navigator.of(context).push(MaterialPageRoute(
    fullscreenDialog: true,
    builder: (ctx) => Scaffold(
      backgroundColor: Colors.black,
      body: GestureDetector(
        onTap: () => Navigator.of(ctx).pop(),
        child: InteractiveViewer(
          maxScale: 5,
          child: Center(
            child: bytes != null
                ? Image.memory(bytes, fit: BoxFit.contain)
                : Image.network(url ?? '', fit: BoxFit.contain,
                    errorBuilder: (_, __, ___) => const Icon(Icons.broken_image_outlined, color: Colors.white54, size: 64)),
          ),
        ),
      ),
    ),
  ));
}
