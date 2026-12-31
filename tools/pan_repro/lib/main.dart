import 'dart:async';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

const double kDesktopWidth = 1920;
const double kDesktopHeight = 1080;
const double kEdgePanStep = 10;

enum PanMode { middle, middleAuto, edgeAuto }

String modeLabel(PanMode mode) => switch (mode) {
      PanMode.middle => '① 中线跟随（现状）',
      PanMode.middleAuto => '② 中线+边缘自动滑',
      PanMode.edgeAuto => '③ 到边+边缘自动滑',
    };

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
  PanMode mode = PanMode.middle;
  double scale = 1.25;
  double x = 0;
  double y = 0;
  Size view = Size.zero;
  Offset? pointer;
  Offset? cursor;
  bool? rearmX;
  bool? rearmY;
  bool dragging = false;
  Offset? clickPoint;
  Timer? edgeTimer;
  double edgeDx = 0;
  double edgeDy = 0;

  double get contentW => kDesktopWidth * scale;
  double get contentH => kDesktopHeight * scale;
  double get limitX => view.width - contentW;
  double get limitY => view.height - contentH;
  double get thresholdX =>
      mode == PanMode.edgeAuto ? max(0, view.width - 1) : view.width / 2;
  double get thresholdY =>
      mode == PanMode.edgeAuto ? max(0, view.height - 1) : view.height / 2;

  @override
  void dispose() {
    edgeTimer?.cancel();
    super.dispose();
  }

  void recenter() {
    // Start on the top-left corner so the red marker is in sight and the first
    // push goes towards the far corner.
    x = 0;
    y = 0;
    pointer = null;
    cursor = null;
    rearmX = null;
    rearmY = null;
    clickPoint = null;
    stopEdgePan();
  }

  void setMode(PanMode next) {
    setState(() {
      mode = next;
      pointer = null;
      cursor = null;
      rearmX = null;
      rearmY = null;
      recenter();
    });
  }

  void setScale(double next) {
    setState(() {
      scale = next;
      recenter();
    });
  }

  ({double offset, double cursor, bool? rearm}) follow(
      double offset,
      double pointerPos,
      double previous,
      double cursorPos,
      double viewSize,
      double content,
      bool? rearmRight,
      double threshold) {
    final limit = viewSize - content;
    if (limit >= 0) return (offset: offset, cursor: pointerPos, rearm: null);
    if (rearmRight != null) {
      final crossed = rearmRight ? pointerPos <= threshold : pointerPos >= threshold;
      if (!crossed) return (offset: offset, cursor: cursorPos, rearm: rearmRight);
      previous = threshold;
      cursorPos = threshold;
      rearmRight = null;
    }
    final delta = pointerPos - previous;
    var next = offset.clamp(limit, 0.0).toDouble();
    var moved = cursorPos;
    if (delta > 0) {
      final toCursor = min(delta, max(0.0, threshold - cursorPos));
      moved = cursorPos + toCursor;
      final rest = delta - toCursor;
      if (rest > 0) {
        final pan = min(rest, next - limit);
        next -= pan;
        moved += rest - pan;
      }
    } else if (delta < 0) {
      final toCursor = max(delta, -max(0.0, cursorPos - threshold));
      moved = cursorPos + toCursor;
      final rest = delta - toCursor;
      if (rest < 0) {
        final pan = max(rest, next);
        next -= pan;
        moved += rest - pan;
      }
    }
    if (pointerPos >= viewSize - 1 && next != limit) rearmRight = true;
    if (pointerPos <= 0 && next != 0) rearmRight = false;
    return (offset: next, cursor: moved, rearm: rearmRight);
  }

  void move(Offset p) {
    final previous = pointer ?? p;
    final current = cursor ?? p;
    final horizontal = follow(
        x, p.dx, previous.dx, current.dx, view.width, contentW, rearmX, thresholdX);
    final vertical = follow(
        y, p.dy, previous.dy, current.dy, view.height, contentH, rearmY, thresholdY);
    setState(() {
      pointer = p;
      cursor = Offset(horizontal.cursor, vertical.cursor);
      rearmX = horizontal.rearm;
      rearmY = vertical.rearm;
      x = horizontal.offset;
      y = vertical.offset;
      clickPoint = null;
    });
    updateEdgePan();
  }

  void updateEdgePan() {
    final p = pointer;
    if (mode == PanMode.middle || p == null) {
      stopEdgePan();
      return;
    }
    var dx = 0.0;
    var dy = 0.0;
    if (limitX < 0) {
      if (p.dx >= view.width - 1.5 && x > limitX) {
        dx = -kEdgePanStep;
      } else if (p.dx <= 1.5 && x < 0) {
        dx = kEdgePanStep;
      }
    }
    if (limitY < 0) {
      if (p.dy >= view.height - 1.5 && y > limitY) {
        dy = -kEdgePanStep;
      } else if (p.dy <= 1.5 && y < 0) {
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
    if (cursor == null) {
      stopEdgePan();
      return;
    }
    var moved = false;
    if (edgeDx != 0 && limitX < 0) {
      final next = (x + edgeDx).clamp(limitX, 0.0).toDouble();
      moved = next != x;
      x = next;
      if (next == limitX || next == 0) edgeDx = 0;
    }
    if (edgeDy != 0 && limitY < 0) {
      final next = (y + edgeDy).clamp(limitY, 0.0).toDouble();
      moved = moved || next != y;
      y = next;
      if (next == limitY || next == 0) edgeDy = 0;
    }
    if (!moved) {
      stopEdgePan();
      return;
    }
    setState(() {});
    if (edgeDx == 0 && edgeDy == 0) stopEdgePan();
  }

  void stopEdgePan() {
    edgeTimer?.cancel();
    edgeTimer = null;
    edgeDx = 0;
    edgeDy = 0;
  }

  void click() {
    final c = cursor;
    if (c == null) return;
    setState(() =>
        clickPoint = Offset((c.dx - x) / scale, (c.dy - y) / scale));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(modeLabel(mode), style: const TextStyle(fontSize: 16)),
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
              return Listener(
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
                onPointerCancel: (_) => dragging = false,
                child: ClipRect(
                  child: CustomPaint(
                    key: const ValueKey('desktop'),
                    painter: DesktopPainter(
                      x: x,
                      y: y,
                      scale: scale,
                      cursor: cursor,
                      clickPoint: clickPoint,
                    ),
                    size: Size.infinite,
                  ),
                ),
              );
            }),
          ),
          _StatusBar(
            mode: mode,
            scale: scale,
            x: x,
            y: y,
            cursor: cursor,
            onMode: () => setMode(
                PanMode.values[(mode.index + 1) % PanMode.values.length]),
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
    required this.mode,
    required this.scale,
    required this.x,
    required this.y,
    required this.cursor,
    required this.onMode,
    required this.onScale,
  });

  final PanMode mode;
  final double scale;
  final double x;
  final double y;
  final Offset? cursor;
  final VoidCallback onMode;
  final VoidCallback onScale;

  @override
  Widget build(BuildContext context) {
    final remote = cursor == null
        ? '—'
        : '${((cursor!.dx - x) / scale).round()}, '
            '${((cursor!.dy - y) / scale).round()}';
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('模式 ${modeLabel(mode)}   缩放 ${scale}x',
              style: const TextStyle(fontSize: 13)),
          Text('画布 ${x.round()},${y.round()}   光标远端 $remote / 1920,1080',
              style: const TextStyle(fontSize: 13)),
          Text('把指针推到屏幕边停住，看画布是否自己滑到底、光标是否压在红块上',
              style: TextStyle(
                  fontSize: 12, color: Theme.of(context).hintColor)),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: FilledButton(
                    onPressed: onMode, child: const Text('切换平移模式')),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton(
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
  });

  final double x;
  final double y;
  final double scale;
  final Offset? cursor;
  final Offset? clickPoint;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xFF202124));
    canvas.save();
    canvas.translate(x, y);
    canvas.scale(scale);
    final desktop =
        Rect.fromLTWH(0, 0, kDesktopWidth, kDesktopHeight);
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
    canvas.drawRect(
        desktop,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 8
          ..color = const Color(0xFF1A73E8));
    const corner = 200.0;
    final cornerPaint = Paint()..color = const Color(0xFFE53935);
    final corners = <String, Offset>{
      '左上': Offset.zero,
      '右上': Offset(kDesktopWidth - corner, 0),
      '左下': Offset(0, kDesktopHeight - corner),
      '右下': Offset(kDesktopWidth - corner, kDesktopHeight - corner),
    };
    corners.forEach((label, topLeft) {
      canvas.drawRect(topLeft & const Size(corner, corner), cornerPaint);
      _text(canvas, label, topLeft + const Offset(24, 24), Colors.white, 48);
    });
    _text(canvas, '1920 x 1080 假桌面',
        const Offset(40, kDesktopHeight / 2 - 30), Colors.black54, 64);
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
      old.clickPoint != clickPoint;
}
