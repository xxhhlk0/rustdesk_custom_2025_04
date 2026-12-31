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

Future<TestGesture> start(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1000, 1800);
  tester.view.devicePixelRatio = 2.125;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(const ReproApp());
  await tester.pumpAndSettle();
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: tester.getCenter(desktop));
  await mouse.moveTo(tester.getCenter(desktop));
  await tester.pump();
  return mouse;
}

/// Pumps frames until the canvas reaches the far bottom-right corner.
Future<void> settleToCorner(WidgetTester tester) async {
  final r = tester.getRect(desktop);
  for (var i = 0; i < 400; i++) {
    await tester.pump(const Duration(milliseconds: 16));
    final f = frame(tester);
    if (f.x <= r.width - kDesktopWidth * f.scale + 0.01 &&
        f.y <= r.height - kDesktopHeight * f.scale + 0.01) {
      return;
    }
  }
}

void main() {
  testWidgets('a fresh touch starts the cursor under the finger',
      (tester) async {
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

  testWidgets('the desktop screenshot is decoded and painted', (tester) async {
    tester.view.physicalSize = const Size(1000, 1800);
    tester.view.devicePixelRatio = 2.125;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const ReproApp());
    await tester.pump();
    // Decoding the asset needs real async time, which the fake clock here only
    // grants inside runAsync.
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 500)));
    await tester.pump();
    expect(frame(tester).image, isNotNull);
    expect(frame(tester).image!.width, kDesktopWidth);
  });

  testWidgets('the crosshair follows the mouse onto every screen edge',
      (tester) async {
    final mouse = await start(tester);
    final r = tester.getRect(desktop);
    for (final p in [
      r.topLeft + const Offset(1, 1),
      r.bottomRight - const Offset(1, 1),
      r.center,
    ]) {
      await mouse.moveTo(p);
      await tester.pump();
      expect(frame(tester).cursor, p - r.topLeft);
    }
    await mouse.moveTo(r.bottomRight - const Offset(1, 1));
    await tester.pump();
    expect(frame(tester).cursor!.dx, r.width - 1);
    expect(frame(tester).cursor!.dy, r.height - 1);
    await mouse.removePointer();
  });

  testWidgets('resting on the corner slides the canvas to the remote corner',
      (tester) async {
    final mouse = await start(tester);
    final r = tester.getRect(desktop);
    await mouse.moveTo(r.bottomRight - const Offset(1, 1));
    await tester.pump();
    await settleToCorner(tester);
    expect(remoteOf(tester),
        Offset(kDesktopWidth - 1, kDesktopHeight - 1));
    expect(frame(tester).cursor, r.bottomRight - r.topLeft - const Offset(1, 1));
    await mouse.removePointer();
  });

  testWidgets('the edge band slides without dragging the crosshair',
      (tester) async {
    final mouse = await start(tester);
    final r = tester.getRect(desktop);
    final rest = r.bottomRight - const Offset(40, 40);
    await mouse.moveTo(rest);
    await tester.pump();
    await settleToCorner(tester);
    final f = frame(tester);
    expect(f.x, lessThan(-100));
    expect(f.cursor, rest - r.topLeft);
    await mouse.removePointer();
  });

  testWidgets('moving back from the edge stops sliding and keeps the canvas',
      (tester) async {
    final mouse = await start(tester);
    final r = tester.getRect(desktop);
    await mouse.moveTo(r.bottomRight - const Offset(1, 1));
    await tester.pump();
    await settleToCorner(tester);
    final parked = frame(tester).x;

    await mouse.moveTo(r.center);
    await tester.pump(const Duration(seconds: 1));
    expect(frame(tester).x, parked);
    expect(frame(tester).cursor, r.center - r.topLeft);
    await mouse.removePointer();
  });
}
