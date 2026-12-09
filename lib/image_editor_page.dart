import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'conn_diag.dart';
import 'theme_colors.dart';

// 拍照/选图后的图片编辑页：裁剪 + 画笔/箭头/文字标注 + 撤销，完成回传合成后的 PNG 字节。
// 坐标一律存「当前图片像素」坐标系；裁剪即时 destructive（应用后平移标注原点）。

enum _Tool { pan, crop, pen, arrow }

class _Stroke {
  _Stroke(this.color, this.width) : points = <Offset>[];
  final ui.Color color;
  final double width;
  final List<Offset> points;
}

class _Arrow {
  _Arrow(this.a, this.b, this.color, this.width);
  Offset a, b;
  final ui.Color color;
  final double width;
}

class ImageEditorPage extends StatefulWidget {
  const ImageEditorPage({super.key, required this.bytes});
  final Uint8List bytes;

  // 返回编辑后 PNG 字节；取消返回 null。
  static Future<Uint8List?> open(BuildContext context, Uint8List bytes) =>
      Navigator.of(context).push<Uint8List>(MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => ImageEditorPage(bytes: bytes),
      ));

  @override
  State<ImageEditorPage> createState() => _ImageEditorPageState();
}

class _ImageEditorPageState extends State<ImageEditorPage> {
  ui.Image? _img;
  _Tool _tool = _Tool.pan;
  final List<_Stroke> _strokes = [];
  final List<_Arrow> _arrows = [];
  // 拖动调位：pen/arrow 工具下按下命中已有笔画/箭头则整体平移。
  _Stroke? _moveStroke;
  _Arrow? _moveArrow;
  Offset _moveStart = Offset.zero;
  List<Offset>? _moveStrokeOrig;
  Offset? _moveArrowA0, _moveArrowB0;
  final List<void Function()> _undo = [];
  ui.Color _color = const ui.Color(0xFFFF3B30);
  double _penWidth = 6;

  // 裁剪框（图片像素坐标）；null=未进入裁剪或未选框。
  Rect? _crop;
  // 图片在画布中的实际渲染矩形（contain），由 LayoutBuilder 计算。
  Rect _displayed = Rect.zero;

  static const _colors = [
    ui.Color(0xFFFF3B30), ui.Color(0xFFFFCC00), ui.Color(0xFF34C759),
    ui.Color(0xFF007AFF), ui.Color(0xFFFFFFFF), ui.Color(0xFF000000),
  ];

  @override
  void initState() {
    super.initState();
    _decode(widget.bytes);
  }

  Future<void> _decode(Uint8List bytes) async {
    final codec = await ui.instantiateImageCodec(bytes);
    final f = await codec.getNextFrame();
    if (mounted) setState(() => _img = f.image);
  }

  // 图片像素坐标 -> 画布局部坐标。
  Offset _toCanvas(Offset p) {
    final img = _img;
    if (img == null || _displayed.width <= 0) return p;
    final sx = _displayed.width / img.width, sy = _displayed.height / img.height;
    return Offset(_displayed.left + p.dx * sx, _displayed.top + p.dy * sy);
  }

  // 画布局部坐标 -> 图片像素坐标。
  Offset _toImage(Offset p) {
    final img = _img;
    if (img == null || _displayed.width <= 0) return p;
    final sx = _displayed.width / img.width, sy = _displayed.height / img.height;
    return Offset((p.dx - _displayed.left) / sx, (p.dy - _displayed.top) / sy);
  }

  @override
  Widget build(BuildContext context) {
    final pal = ThemePalette.of(context);
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: pal.surface,
        foregroundColor: Theme.of(context).colorScheme.onSurface,
        elevation: 0,
        leading: IconButton(onPressed: () => Navigator.of(context).pop(), icon: const Icon(Icons.close)),
        title: const Text('编辑图片', style: TextStyle(fontWeight: FontWeight.w600)),
        actions: [
          IconButton(onPressed: _undo.isEmpty ? null : _doUndo, icon: const Icon(Icons.undo)),
          IconButton(onPressed: _img == null ? null : _finish, icon: const Icon(Icons.check), tooltip: '完成'),
        ],
      ),
      body: _img == null
          ? const Center(child: CircularProgressIndicator(color: kSeed))
          : Column(
              children: [
                Expanded(child: _canvas(pal)),
                _toolbar(pal),
                if (_tool == _Tool.crop) _cropActions(pal),
              ],
            ),
    );
  }

  Widget _canvas(ThemePalette pal) {
    final img = _img!;
    return LayoutBuilder(builder: (ctx, box) {
      // contain 渲染矩形
      final s = (box.maxWidth / img.width < box.maxHeight / img.height)
          ? box.maxWidth / img.width
          : box.maxHeight / img.height;
      final w = img.width * s, h = img.height * s;
      _displayed = Rect.fromLTWH((box.maxWidth - w) / 2, (box.maxHeight - h) / 2, w, h);
      return GestureDetector(
        onPanStart: _onPanStart,
        onPanUpdate: _onPanUpdate,
        onPanEnd: _onPanEnd,
        child: CustomPaint(
          painter: _EditorPainter(
            img: img, displayed: _displayed, strokes: _strokes, arrows: _arrows,
            crop: _crop, tool: _tool,
            cur: _cur, curArrow: _curArrow,
          ),
          size: Size.infinite,
        ),
      );
    });
  }

  _Stroke? _cur;
  _Arrow? _curArrow;
  Offset _cropStart = Offset.zero;
  // 裁剪框拖拽：''=新建，move=整体移动，nw/ne/sw/se/n/s/w/e=对应角/边缩放。
  String _cropMode = '';
  Rect? _cropOrig;

  // 按下点（图片坐标）落在已有裁剪框的哪个部位：''=框外新建，move=框内移动，
  // nw/ne/sw/se=四角，n/s/w/e=四边。阈值按显示缩放换算到图片像素。
  String _cropHit(Offset p) {
    final c = _crop;
    if (c == null) return '';
    final img = _img!;
    final scale = _displayed.width / img.width;
    final thr = 28 / (scale <= 0 ? 1 : scale);
    final corners = {
      'nw': Offset(c.left, c.top), 'ne': Offset(c.right, c.top),
      'sw': Offset(c.left, c.bottom), 'se': Offset(c.right, c.bottom),
    };
    for (final e in corners.entries) {
      if ((p - e.value).distance <= thr) return e.key;
    }
    final inX = p.dx >= c.left - thr && p.dx <= c.right + thr;
    final inY = p.dy >= c.top - thr && p.dy <= c.bottom + thr;
    if (inX && (p.dy - c.top).abs() <= thr) return 'n';
    if (inX && (p.dy - c.bottom).abs() <= thr) return 's';
    if (inY && (p.dx - c.left).abs() <= thr) return 'w';
    if (inY && (p.dx - c.right).abs() <= thr) return 'e';
    if (c.contains(p)) return 'move';
    return '';
  }

  void _onPanStart(DragStartDetails d) {
    if (_tool == _Tool.pen) {
      final hit = _hitStroke(_toImage(d.localPosition));
      if (hit != null) {
        _moveStroke = hit;
        _moveStrokeOrig = List.of(hit.points);
        _moveStart = _toImage(d.localPosition);
      } else {
        _cur = _Stroke(_color, _penWidth)..points.add(_toImage(d.localPosition));
      }
    } else if (_tool == _Tool.arrow) {
      final p = _toImage(d.localPosition);
      final hit = _hitArrow(p);
      if (hit != null) {
        _moveArrow = hit;
        _moveArrowA0 = hit.a; _moveArrowB0 = hit.b;
        _moveStart = p;
      } else {
        _curArrow = _Arrow(p, p, _color, _penWidth);
      }
    } else if (_tool == _Tool.crop) {
      final p = _clampImage(_toImage(d.localPosition));
      _cropStart = p;
      _cropMode = _cropHit(p);
      _cropOrig = _crop;
      if (_cropMode == '') {
        // 框外：新建。
        _crop = Rect.fromPoints(_cropStart, _cropStart);
      }
    }
  }

  void _onPanUpdate(DragUpdateDetails d) {
    if (_moveStroke != null) {
      final p = _toImage(d.localPosition);
      final dx = p.dx - _moveStart.dx, dy = p.dy - _moveStart.dy;
      final orig = _moveStrokeOrig!;
      for (var i = 0; i < _moveStroke!.points.length; i++) {
        _moveStroke!.points[i] = orig[i] + Offset(dx, dy);
      }
      setState(() {});
      return;
    }
    if (_moveArrow != null) {
      final p = _toImage(d.localPosition);
      final d0 = p - _moveStart;
      _moveArrow!.a = _moveArrowA0! + d0;
      _moveArrow!.b = _moveArrowB0! + d0;
      setState(() {});
      return;
    }
    if (_tool == _Tool.pen && _cur != null) {
      _cur!.points.add(_toImage(d.localPosition));
      setState(() {});
    } else if (_tool == _Tool.arrow && _curArrow != null) {
      _curArrow!.b = _toImage(d.localPosition);
      setState(() {});
    } else if (_tool == _Tool.crop && _crop != null) {
      final p = _clampImage(_toImage(d.localPosition));
      final orig = _cropOrig ?? _crop!;
      setState(() {
        switch (_cropMode) {
          case 'move':
            final dx = p.dx - _cropStart.dx, dy = p.dy - _cropStart.dy;
            var l = orig.left + dx, t = orig.top + dy;
            final w = orig.width, h = orig.height;
            final img = _img!;
            l = l.clamp(0.0, img.width - w); t = t.clamp(0.0, img.height - h);
            _crop = Rect.fromLTWH(l, t, w, h);
          case 'nw': _crop = Rect.fromLTRB(p.dx, p.dy, orig.right, orig.bottom);
          case 'ne': _crop = Rect.fromLTRB(orig.left, p.dy, p.dx, orig.bottom);
          case 'sw': _crop = Rect.fromLTRB(p.dx, orig.top, orig.right, p.dy);
          case 'se': _crop = Rect.fromLTRB(orig.left, orig.top, p.dx, p.dy);
          case 'n': _crop = Rect.fromLTRB(orig.left, p.dy, orig.right, orig.bottom);
          case 's': _crop = Rect.fromLTRB(orig.left, orig.top, orig.right, p.dy);
          case 'w': _crop = Rect.fromLTRB(p.dx, orig.top, orig.right, orig.bottom);
          case 'e': _crop = Rect.fromLTRB(orig.left, orig.top, p.dx, orig.bottom);
          default:
            _crop = Rect.fromPoints(_cropStart, p);
        }
        // 归一化：防拖过对角产生负宽高。
        final cr = _crop!;
        _crop = Rect.fromLTRB(
          math.min(cr.left, cr.right), math.min(cr.top, cr.bottom),
          math.max(cr.left, cr.right), math.max(cr.top, cr.bottom));
      });
    }
  }

  void _onPanEnd(DragEndDetails d) {
    if (_moveStroke != null) { _moveStroke = null; _moveStrokeOrig = null; return; }
    if (_moveArrow != null) { _moveArrow = null; _moveArrowA0 = null; _moveArrowB0 = null; return; }
    if (_tool == _Tool.pen && _cur != null) {
      _strokes.add(_cur!);
      final s = _cur!;
      _undo.add(() => _strokes.remove(s));
      _cur = null;
      setState(() {});
    } else if (_tool == _Tool.arrow && _curArrow != null) {
      _arrows.add(_curArrow!);
      final a = _curArrow!;
      _undo.add(() => _arrows.remove(a));
      _curArrow = null;
      setState(() {});
    }
  }

  Offset _clampImage(Offset p) {
    final img = _img!;
    return Offset(p.dx.clamp(0.0, img.width.toDouble()), p.dy.clamp(0.0, img.height.toDouble()));
  }

  // 命中检测（图片坐标）：按下点落在哪个已有笔画/箭头附近，用于拖动调位。
  double get _hitThr {
    final img = _img!;
    final scale = _displayed.width / img.width;
    return 24 / (scale <= 0 ? 1 : scale);
  }

  _Stroke? _hitStroke(Offset p) {
    final thr = _hitThr;
    for (var i = _strokes.length - 1; i >= 0; i--) {
      for (final q in _strokes[i].points) {
        if ((p - q).distance <= thr) return _strokes[i];
      }
    }
    return null;
  }

  _Arrow? _hitArrow(Offset p) {
    final thr = _hitThr;
    for (var i = _arrows.length - 1; i >= 0; i--) {
      final a = _arrows[i];
      if (_distToSeg(p, a.a, a.b) <= thr) return a;
    }
    return null;
  }

  double _distToSeg(Offset p, Offset a, Offset b) {
    final ab = b - a;
    final len2 = ab.distanceSquared;
    if (len2 == 0) return (p - a).distance;
    var t = ((p.dx - a.dx) * ab.dx + (p.dy - a.dy) * ab.dy) / len2;
    t = t.clamp(0.0, 1.0);
    return (p - Offset(a.dx + ab.dx * t, a.dy + ab.dy * t)).distance;
  }

  void _doUndo() {
    if (_undo.isEmpty) return;
    _undo.removeLast()();
    setState(() {});
  }

  void _applyCrop() {
    final img = _img, c = _crop;
    if (img == null || c == null || c.width < 8 || c.height < 8) { setState(() => _crop = null); return; }
    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec);
    final src = Rect.fromLTWH(c.left, c.top, c.width, c.height);
    canvas.drawImageRect(img, src, Rect.fromLTWH(0, 0, c.width, c.height), Paint());
    final w = c.width.round(), h = c.height.round();
    final pic = rec.endRecording();
    // 异步 toImage 后替换 _img 并平移标注原点。
    pic.toImage(w, h).then((newImg) {
      final dx = c.left, dy = c.top;
      setState(() {
        _img = newImg;
        _crop = null;
        for (final s in _strokes) { for (var i = 0; i < s.points.length; i++) s.points[i] -= Offset(dx, dy); }
        for (final a in _arrows) { a.a -= Offset(dx, dy); a.b -= Offset(dx, dy); }
      });
    });
  }

  Future<void> _finish() async {
    final img = _img;
    if (img == null) return;
    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec);
    canvas.drawImage(img, Offset.zero, Paint());
    _paintAnnotations(canvas, Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()), img.width.toDouble(), img.height.toDouble());
    final pic = rec.endRecording();
    final out = await pic.toImage(img.width, img.height);
    final data = await out.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) return;
    if (mounted) Navigator.of(context).pop(data.buffer.asUint8List());
  }

  // 把标注画到 canvas（坐标已是图片像素；displayed 给文字缩放基准）。
  void _paintAnnotations(Canvas canvas, Rect displayed, double imgW, double imgH) {
    for (final s in _strokes) {
      if (s.points.length < 2) continue;
      final path = Path()..moveTo(s.points.first.dx, s.points.first.dy);
      for (final p in s.points.skip(1)) path.lineTo(p.dx, p.dy);
      canvas.drawPath(path, Paint()
        ..color = s.color
        ..strokeWidth = s.width
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round);
    }
    for (final a in _arrows) _drawArrow(canvas, a);
  }

  void _drawArrow(Canvas canvas, _Arrow a) {
    final p = Paint()
      ..color = a.color
      ..strokeWidth = a.width
      ..strokeCap = StrokeCap.round
      ..style = PaintingStyle.stroke;
    canvas.drawLine(a.a, a.b, p);
    final ang = (a.b - a.a).direction;
    final head = a.width * 4;
    canvas.drawLine(a.b, a.b - Offset(head * math.cos(ang + 0.5), head * math.sin(ang + 0.5)), p);
    canvas.drawLine(a.b, a.b - Offset(head * math.cos(ang - 0.5), head * math.sin(ang - 0.5)), p);
  }

  Widget _toolbar(ThemePalette pal) {
    Widget tool(IconData ic, _Tool t) => IconButton(
          onPressed: () => setState(() { _tool = t; _crop = null; }),
          icon: Icon(ic, color: _tool == t ? kSeed : pal.text),
        );
    return Container(
      color: pal.surface,
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
      child: SafeArea(
        top: false,
        child: Column(
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                tool(Icons.pan_tool, _Tool.pan),
                tool(Icons.crop, _Tool.crop),
                tool(Icons.brush, _Tool.pen),
                tool(Icons.arrow_outward, _Tool.arrow),
              ],
            ),
            if (_tool == _Tool.pen || _tool == _Tool.arrow)
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  for (final c in _colors)
                    GestureDetector(
                      onTap: () => setState(() => _color = c),
                      child: Container(
                        margin: const EdgeInsets.symmetric(horizontal: 4),
                        width: 24, height: 24,
                        decoration: BoxDecoration(
                          color: c, shape: BoxShape.circle,
                          border: Border.all(color: _color == c ? kSeed : Colors.grey, width: _color == c ? 3 : 1),
                        ),
                      ),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _cropActions(ThemePalette pal) {
    return Container(
      color: pal.surface,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: Row(
        children: [
          Expanded(child: Text('拖动选择裁剪区域', style: TextStyle(color: pal.text, fontSize: 13))),
          TextButton(onPressed: () => setState(() => _crop = null), child: const Text('重置')),
          FilledButton(onPressed: _applyCrop, child: const Text('应用裁剪')),
        ],
      ),
    );
  }
}

class _EditorPainter extends CustomPainter {
  _EditorPainter({required this.img, required this.displayed, required this.strokes,
    required this.arrows, required this.crop, required this.tool,
    this.cur, this.curArrow});
  final ui.Image img;
  final Rect displayed;
  final List<_Stroke> strokes;
  final List<_Arrow> arrows;
  final Rect? crop;
  final _Tool tool;
  final _Stroke? cur;
  final _Arrow? curArrow;

  @override
  void paint(Canvas canvas, Size size) {
    final sx = displayed.width / img.width, sy = displayed.height / img.height;
    canvas.drawImageRect(img, Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()), displayed, Paint());
    canvas.clipRect(displayed);
    // 标注：图片像素坐标 -> 画布坐标
    Offset m(Offset p) => Offset(displayed.left + p.dx * sx, displayed.top + p.dy * sy);
    for (final s in strokes) {
      if (s.points.length < 2) continue;
      final path = Path()..moveTo(m(s.points.first).dx, m(s.points.first).dy);
      for (final p in s.points.skip(1)) { final q = m(p); path.lineTo(q.dx, q.dy); }
      canvas.drawPath(path, Paint()..color = s.color..strokeWidth = s.width * sx..style = PaintingStyle.stroke..strokeCap = StrokeCap.round..strokeJoin = StrokeJoin.round);
    }
    for (final a in arrows) {
      final p = Paint()..color = a.color..strokeWidth = a.width * sx..strokeCap = StrokeCap.round..style = PaintingStyle.stroke;
      final A = m(a.a), B = m(a.b);
      canvas.drawLine(A, B, p);
      final ang = (B - A).direction;
      final head = a.width * sx * 4;
      canvas.drawLine(B, B - Offset(head * math.cos(ang + 0.5), head * math.sin(ang + 0.5)), p);
      canvas.drawLine(B, B - Offset(head * math.cos(ang - 0.5), head * math.sin(ang - 0.5)), p);
    }
    // 正在画的笔画/箭头实时上屏（未松手也显示）。
    final c = cur;
    if (c != null && c.points.length >= 2) {
      final path = Path()..moveTo(m(c.points.first).dx, m(c.points.first).dy);
      for (final p in c.points.skip(1)) { final q = m(p); path.lineTo(q.dx, q.dy); }
      canvas.drawPath(path, Paint()..color = c.color..strokeWidth = c.width * sx..style = PaintingStyle.stroke..strokeCap = StrokeCap.round..strokeJoin = StrokeJoin.round);
    }
    final ca = curArrow;
    if (ca != null) {
      final p = Paint()..color = ca.color..strokeWidth = ca.width * sx..strokeCap = StrokeCap.round..style = PaintingStyle.stroke;
      final A = m(ca.a), B = m(ca.b);
      canvas.drawLine(A, B, p);
      final ang = (B - A).direction;
      final head = ca.width * sx * 4;
      canvas.drawLine(B, B - Offset(head * math.cos(ang + 0.5), head * math.sin(ang + 0.5)), p);
      canvas.drawLine(B, B - Offset(head * math.cos(ang - 0.5), head * math.sin(ang - 0.5)), p);
    }
    if (crop != null) {
      final c0 = m(crop!.topLeft), c1 = m(crop!.bottomRight);
      final r = Rect.fromLTWH(c0.dx, c0.dy, (c1.dx - c0.dx).abs(), (c1.dy - c0.dy).abs());
      canvas.drawRect(r, Paint()..color = const ui.Color(0x66000000)..style = PaintingStyle.fill);
      canvas.drawRect(r, Paint()..color = const ui.Color(0xFFFFFFFF)..strokeWidth = 1.5..style = PaintingStyle.stroke);
      // 四角手柄：提示可拖角缩放。
      final h = Paint()..color = const ui.Color(0xFFFFFFFF)..style = PaintingStyle.fill;
      const hs = 7.0;
      for (final p in [r.topLeft, r.topRight, r.bottomLeft, r.bottomRight]) {
        canvas.drawRect(Rect.fromCircle(center: p, radius: hs), h);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _EditorPainter old) => true;
}
