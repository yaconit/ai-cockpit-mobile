import 'package:flutter/services.dart';

const MethodChannel _fileChannel = MethodChannel('com.cockpit/cockpit/tsnet');

/// 原生选任意文件（ACTION_OPEN_DOCUMENT，零第三方依赖）。返回本地文件绝对路径；null=取消/失败。
Future<String?> pickNativeFile() async {
  try {
    final path = await _fileChannel.invokeMethod<String>('pickFile');
    return (path != null && path.isNotEmpty) ? path : null;
  } catch (_) {
    return null;
  }
}

/// 起 Android 原生「打开方式」选择器（浏览器/WPS/文本编辑器…）。
/// 返回 true=已弹出选择器；false=失败（调用方回退 url_launcher/复制）。
Future<bool> openWithChooser(String url, String mime) async {
  try {
    final ok = await _fileChannel.invokeMethod<bool>('openWithChooser', {
      'url': url,
      'mime': mime,
    });
    return ok ?? false;
  } catch (_) {
    return false;
  }
}

// 按扩展名给 MIME（与网关 media_mime 口径一致），让系统只列能处理的 App。
String mimeOf(String name) {
  final ext = name.contains('.') ? name.substring(name.lastIndexOf('.') + 1).toLowerCase() : '';
  switch (ext) {
    case 'md':
    case 'markdown':
    case 'txt':
    case 'log':
    case 'csv':
      return 'text/plain';
    case 'json':
      return 'application/json';
    case 'pdf':
      return 'application/pdf';
    case 'zip':
    case '7z':
      return 'application/zip';
    case 'doc':
      return 'application/msword';
    case 'docx':
      return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
    case 'xls':
      return 'application/vnd.ms-excel';
    case 'xlsx':
      return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
    case 'ppt':
      return 'application/vnd.ms-powerpoint';
    case 'pptx':
      return 'application/vnd.openxmlformats-officedocument.presentationml.presentation';
    case 'png':
      return 'image/png';
    case 'jpg':
    case 'jpeg':
      return 'image/jpeg';
    case 'gif':
      return 'image/gif';
    case 'webp':
      return 'image/webp';
    case 'bmp':
      return 'image/bmp';
    case 'mp3':
      return 'audio/mpeg';
    case 'wav':
      return 'audio/wav';
    case 'm4a':
      return 'audio/mp4';
    case 'aac':
      return 'audio/aac';
    case 'ogg':
      return 'audio/ogg';
    case 'flac':
      return 'audio/flac';
    case 'mp4':
      return 'video/mp4';
    case 'webm':
      return 'video/webm';
    case 'mov':
      return 'video/quicktime';
    case 'mkv':
      return 'video/x-matroska';
    case 'avi':
      return 'video/x-msvideo';
    default:
      return '*/*';
  }
}
