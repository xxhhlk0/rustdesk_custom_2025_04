import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pan_repro/main.dart';

final desktop = find.byKey(const ValueKey('desktop'));

DesktopPainter frame(WidgetTester tester) =>
    tester.widget<CustomPaint>(desktop).painter! as DesktopPainter;

Offset remoteOf(WidgetTester tester) {
  final text =
      tester.widgetList<Text>(find.textContaining('光标远端')).single.data!;
  final part = text.split('光标远端 ').last.split(' /').first;
  final xy = part.split(', ').map(double.parse).toList();
  return Offset(xy[0], xy[1]);
}

Future<TestGesture> start(WidgetTester tester, PanMode mode) async {
  tester.view.physicalSize = const Size(1000, 1800);
  tester.view.devicePixelRatio = 2.125;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(const ReproApp());
  await tester.pumpAndSettle();
  for (var i = 0; i < mode.index; i++) {
    await tester.tap(find.text('切换平移模式'));
    await tester.pumpAndSettle();
  }
  expect(find.text(modeLabel(mode)), findsOneWidget);
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: tester.getCenter(desktop));
  await mouse.moveTo(tester.getCenter(desktop));
  await tester.pump();
  return mouse;
}

void main() {
  testWidgets('a fresh touch starts the cursor under the finger', (tester) async {
    tester.view.physicalSize = const Size(1000, 1800);
    tester.view.devicePixelRatio = 2.125;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const ReproApp());
    await tester.pumpAndSettle();

    final r = tester.getRect(desktop);
    final finger = await tester.createGesture();
    final first = r.topLeft + const Offset(60, 60);
    final second = r.topLeft + const Offset(200, 300);
    await finger.down(first);
    await tester.pump();
    expect(frame(tester).cursor, first - r.topLeft);
    await finger.up();
    await tester.pump();

    await finger.down(second);
    await tester.pump();
    expect(frame(tester).cursor, second - r.topLeft);
    await finger.up();
  });

  testWidgets('pushing to the edge keeps progress instead of rolling back',
      (tester) async {
    final mouse = await start(tester, PanMode.middle);
    final r = tester.getRect(desktop);
    final edge = r.centerRight - const Offset(0.5, 0);

    await mouse.moveTo(edge);
    await tester.pump();
    final first = frame(tester).x;
    expect(first, lessThan(-100));

    await mouse.moveTo(r.center);
    await tester.pump();
    expect(frame(tester).x, first);

    await mouse.moveTo(edge);
    await tester.pump();
    expect(frame(tester).x, lessThan(first));

    expect(frame(tester).cursor!.dx,
        inInclusiveRange(0, tester.getSize(desktop).width - 1));
    await mouse.removePointer();
  });

  for (final mode in [PanMode.middleAuto, PanMode.edgeAuto]) {
    testWidgets('$mode slides to the desktop corner when the pointer rests',
        (tester) async {
      final mouse = await start(tester, mode);
      final r = tester.getRect(desktop);
      await mouse.moveTo(r.bottomRight - const Offset(0.25, 0.25));
      for (var i = 0; i < 400; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        final f = frame(tester);
        if (f.x <= r.width - 1920 * f.scale + 0.01 &&
            f.y <= r.height - 1080 * f.scale + 0.01) {
          break;
        }
      }
      expect(remoteOf(tester), const Offset(1919, 1079));
      final f = frame(tester);
      expect(f.cursor!.dx, inInclusiveRange(0, r.width - 1));
      expect(f.cursor!.dy, inInclusiveRange(0, r.height - 1));
      await mouse.removePointer();
    });

    testWidgets('$mode stops sliding once the pointer leaves the canvas',
        (tester) async {
      final mouse = await start(tester, mode);
      final r = tester.getRect(desktop);
      await mouse.moveTo(r.bottomCenter - const Offset(0, 0.5));
      await tester.pump(const Duration(milliseconds: 64));
      final slid = frame(tester).y;
      expect(slid, lessThan(0));

      await mouse.moveTo(Offset(r.center.dx, r.bottom + 40));
      await tester.pump(const Duration(seconds: 1));
      expect(frame(tester).y, slid);
      await mouse.removePointer();
    });
  }
}
