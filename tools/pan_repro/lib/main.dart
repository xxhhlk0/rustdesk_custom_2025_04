import 'dart:async';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;

const double kDesktopWidth = 2560;
const double kDesktopHeight = 1600;

/// One 16 ms frame of edge sliding, in view pixels.
const double kEdgePanStep = 12;

/// How close to a screen edge the pointer has to be before the canvas slides.
/// Measured in this screen's logical pixels, so the remote resolution does not
/// change when the slide kicks in. A hardware mouse often stops a few pixels
/// short of the panel edge, so this has to be a band rather than the last pixel.
const double kEdgeBand = 40;

void main() => runApp(const ReproApp());

class ReproApp extends StatelessWidget {
  const ReproApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData(colorSchemeSeed: Colors.blue, useMaterial3: true),
        home: const PanPage(),
      );
}

class PanPage extends StatefulWidget {
  const PanPage({super.key});

  @override
  State<PanPage> createState() => _PanPageState();
}

class _PanPageState extends State<PanPage> {
  double scale = 1.25;
  double x = 0;
  double y = 0;
  Size view = Size.zero;
  Offset? pointer;
  bool dragging = false;
  bool onCanvas = false;
  Offset? clickPoint;
  Timer? edgeTimer;
  double edgeDx = 0;
  double edgeDy = 0;
  ui.Image? desktopImage;

  /// The crosshair sits exactly under the mouse, so it can rest on any edge or
  /// corner of the screen.
  Offset? get cursor => pointer;

  double get contentW => kDesktopWidth * scale;
  double get contentH => kDesktopHeight * scale;
  double get limitX => view.width - contentW;
  double get limitY => view.height - contentH;

  /// Where the remote cursor sits, in desktop pixels.
  Offset? get remote {
    final c = cursor;
    if (c == null) return null;
    return Offset(
      ((c.dx - x) / scale).floorToDouble().clamp(0.0, kDesktopWidth - 1),
      ((c.dy - y) / scale).floorToDouble().clamp(0.0, kDesktopHeight - 1),
    );
  }

  @override
  void initState() {
    super.initState();
    _loadDesktopImage();
  }

  Future<void> _loadDesktopImage() async {
    try {
      final data = await rootBundle.load('assets/desktop.webp');
      final codec = await ui.instantiateImageCodec(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
      final frame = await codec.getNextFrame();
      if (!mounted) {
        frame.image.dispose();
        return;
      }
      setState(() => desktopImage = frame.image);
    } catch (e) {
      debugPrint('desktop image load failed: $e');
    }
  }

  @override
  void dispose() {
    edgeTimer?.cancel();
    desktopImage?.dispose();
    super.dispose();
  }

  void recenter() {
    dragging = false;
    onCanvas = false;
    x = 0;
    y = 0;
    pointer = null;
    clickPoint = null;
    stopEdgePan();
  }

  void setScale(double next) => setState(() {
        scale = next;
        recenter();
      });

  void move(Offset local) {
    if (view.isEmpty) return;
    onCanvas = true;
    final p = Offset(
      local.dx.clamp(0.0, view.width - 1).toDouble(),
      local.dy.clamp(0.0, view.height - 1).toDouble(),
    );
    setState(() {
      pointer = p;
      clickPoint = null;
    });
    updateEdgePan();
  }

  void updateEdgePan() {
    final p = onCanvas ? pointer : null;
    if (p == null) {
      stopEdgePan();
      return;
    }
    var dx = 0.0;
    var dy = 0.0;
    if (limitX < 0) {
      if (p.dx >= view.width - kEdgeBand && x > limitX) {
        dx = -kEdgePanStep;
      } else if (p.dx <= kEdgeBand && x < 0) {
        dx = kEdgePanStep;
      }
    }
    if (limitY < 0) {
      if (p.dy >= view.height - kEdgeBand && y > limitY) {
        dy = -kEdgePanStep;
      } else if (p.dy <= kEdgeBand && y < 0) {
        dy = kEdgePanStep;
      }
    }
    edgeDx = dx;
    edgeDy = dy;
    if (dx == 0 && dy == 0) {
      stopEdgePan();
    } else {
      edgeTimer ??= Timer.periodic(
          const Duration(milliseconds: 16), (_) => tickEdge());
    }
  }

  void tickEdge() {
    var dx = edgeDx;
    var dy = edgeDy;
    if (dx != 0) {
      final next = (x + dx).clamp(limitX, 0.0).toDouble();
      if (next == x) {
        dx = 0;
      } else {
        x = next;
      }
    }
    if (dy != 0) {
      final next = (y + dy).clamp(limitY, 0.0).toDouble();
      if (next == y) {
        dy = 0;
      } else {
        y = next;
      }
    }
    edgeDx = dx;
    edgeDy = dy;
    if (dx == 0 && dy == 0) {
      stopEdgePan();
      if (mounted) setState(() {});
      return;
    }
    // Only the canvas moves. The crosshair stays under the mouse, and because
    // the canvas moved, the remote cursor keeps advancing.
    setState(() {});
  }

  void stopEdgePan() {
    edgeTimer?.cancel();
    edgeTimer = null;
    edgeDx = 0;
    edgeDy = 0;
  }

  void click() {
    final r = remote;
    if (r == null) return;
    setState(() => clickPoint = r);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('画布平移测试', style: TextStyle(fontSize: 16)),
        actions: [
          IconButton(
            tooltip: '复位',
            icon: const Icon(Icons.center_focus_strong),
            onPressed: () => setState(recenter),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: LayoutBuilder(builder: (context, constraints) {
              final size = Size(constraints.maxWidth, constraints.maxHeight);
              if (size != view) {
                final first = view.isEmpty;
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  setState(() {
                    view = size;
                    if (first) {
                      recenter();
                    } else {
                      x = x.clamp(min(0, limitX), max(0, limitX)).toDouble();
                      y = y.clamp(min(0, limitY), max(0, limitY)).toDouble();
                    }
                  });
                });
              }
              return MouseRegion(
                cursor: SystemMouseCursors.none,
                onExit: (_) {
                  onCanvas = false;
                  dragging = false;
                  stopEdgePan();
                },
                child: Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerHover: (event) => move(event.localPosition),
                  onPointerDown: (event) {
                    dragging = true;
                    move(event.localPosition);
                  },
                  onPointerMove: (event) {
                    if (dragging || event.kind == PointerDeviceKind.mouse) {
                      move(event.localPosition);
                    }
                  },
                  onPointerUp: (event) {
                    dragging = false;
                    click();
                  },
                  onPointerCancel: (_) {
                    dragging = false;
                    stopEdgePan();
                  },
                  child: ClipRect(
                    child: CustomPaint(
                      key: const ValueKey('desktop'),
                      painter: DesktopPainter(
                        x: x,
                        y: y,
                        scale: scale,
                        cursor: cursor,
                        clickPoint: clickPoint,
                        image: desktopImage,
                      ),
                      size: Size.infinite,
                    ),
                  ),
                ),
              );
            }),
          ),
          _StatusBar(
            scale: scale,
            x: x,
            y: y,
            remote: remote,
            onScale: () => setScale(switch (scale) {
                  1.0 => 1.25,
                  1.25 => 1.5,
                  _ => 1.0,
                }),
          ),
        ],
      ),
    );
  }
}

class _StatusBar extends StatelessWidget {
  const _StatusBar({
    required this.scale,
    required this.x,
    required this.y,
    required this.remote,
    required this.onScale,
  });

  final double scale;
  final double x;
  final double y;
  final Offset? remote;
  final VoidCallback onScale;

  @override
  Widget build(BuildContext context) {
    final hint = remote == null
        ? '光标未定位：先移动一下鼠标或按屏幕一下'
        : '画布 ${x.round()},${y.round()}   光标远端 ${remote!.dx.toInt()}, ${remote!.dy.toInt()} / ${kDesktopWidth.toInt()},${kDesktopHeight.toInt()}';
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('缩放 ${scale}x   贴边 ${kEdgeBand.round()}px 自动滑',
              style: const TextStyle(fontSize: 13)),
          SizedBox(
            height: 22,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(hint,
                  maxLines: 1,
                  style: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w600)),
            ),
          ),
          Text('准星跟着鼠标走；把准星压到屏幕边缘停住，画布自动滑到远端边界',
              style:
                  TextStyle(fontSize: 12, color: Theme.of(context).hintColor)),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: FilledButton(
                    onPressed: onScale, child: const Text('切换缩放')),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class DesktopPainter extends CustomPainter {
  DesktopPainter({
    required this.x,
    required this.y,
    required this.scale,
    required this.cursor,
    required this.clickPoint,
    required this.image,
  });

  final double x;
  final double y;
  final double scale;
  final Offset? cursor;
  final Offset? clickPoint;
  final ui.Image? image;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
        Offset.zero & size, Paint()..color = const Color(0xFF202124));
    canvas.save();
    canvas.translate(x, y);
    canvas.scale(scale);
    final desktop = Rect.fromLTWH(0, 0, kDesktopWidth, kDesktopHeight);
    final img = image;
    if (img != null) {
      canvas.drawImageRect(
        img,
        Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
        desktop,
        Paint()..filterQuality = FilterQuality.medium,
      );
    } else {
      canvas.drawRect(desktop, Paint()..color = const Color(0xFFF5F5F5));
      final grid = Paint()
        ..color = const Color(0xFFD0D0D0)
        ..strokeWidth = 2;
      for (var gx = 0.0; gx <= kDesktopWidth; gx += 120) {
        canvas.drawLine(Offset(gx, 0), Offset(gx, kDesktopHeight), grid);
      }
      for (var gy = 0.0; gy <= kDesktopHeight; gy += 120) {
        canvas.drawLine(Offset(0, gy), Offset(kDesktopWidth, gy), grid);
      }
    }
    canvas.drawRect(
        desktop,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 8
          ..color = const Color(0xFF1A73E8));
    const corner = 200.0;
    final cornerPaint = Paint()..color = const Color(0x4DE53935);
    final cornerEdge = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 8
      ..color = const Color(0xFFD32F2F);
    final corners = <String, Offset>{
      '左上': Offset.zero,
      '右上': Offset(kDesktopWidth - corner, 0),
      '左下': Offset(0, kDesktopHeight - corner),
      '右下': Offset(kDesktopWidth - corner, kDesktopHeight - corner),
    };
    corners.forEach((label, topLeft) {
      canvas.drawRect(topLeft & const Size(corner, corner), cornerPaint);
      canvas.drawRect(topLeft & const Size(corner, corner), cornerEdge);
      final at = topLeft + const Offset(24, 24);
      canvas.drawRect(
          (at - const Offset(10, 10)) & const Size(140, 74),
          Paint()..color = const Color(0xCCD32F2F));
      _text(canvas, label, at, Colors.white, 48);
    });
    if (clickPoint != null) {
      canvas.drawCircle(clickPoint!, 26, Paint()..color = Colors.green);
      canvas.drawCircle(
          clickPoint!,
          26,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 6
            ..color = Colors.white);
    }
    canvas.restore();

    final c = cursor;
    if (c != null) {
      final paint = Paint()
        ..color = const Color(0xFF000000)
        ..strokeWidth = 2;
      canvas.drawLine(c - const Offset(22, 0), c + const Offset(22, 0), paint);
      canvas.drawLine(c - const Offset(0, 22), c + const Offset(0, 22), paint);
      canvas.drawCircle(
          c,
          12,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..color = const Color(0xFF000000));
    }
  }

  void _text(Canvas canvas, String text, Offset at, Color color, double size) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: TextStyle(color: color, fontSize: size)),
      textDirection: TextDirection.ltr,
    )..layout();
    painter.paint(canvas, at);
  }

  @override
  bool shouldRepaint(covariant DesktopPainter old) =>
      old.x != x ||
      old.y != y ||
      old.scale != scale ||
      old.cursor != cursor ||
      old.clickPoint != clickPoint ||
      old.image != image;
}
