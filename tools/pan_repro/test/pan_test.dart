import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pan_repro/main.dart';

Offset remoteOf(WidgetTester tester) {
  final text =
      tester.widgetList<Text>(find.textContaining('光标远端')).single.data!;
  final part = text.split('光标远端 ').last.split(' /').first;
  final xy = part.split(', ').map(double.parse).toList();
  return Offset(xy[0], xy[1]);
}

void main() {
  testWidgets('the edge auto mode pans to the desktop corner', (tester) async {
    await tester.pumpWidget(const ReproApp());
    await tester.pump();
    await tester.tap(find.text('切换平移模式'));
    await tester.pump();
    await tester.tap(find.text('切换平移模式'));
    await tester.pump();
    expect(find.textContaining('③ 到边+边缘自动滑'), findsWidgets);

    final rect = tester.getRect(find.byKey(const ValueKey('desktop')));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: rect.center);
    await mouse.moveTo(rect.center);
    await tester.pump();
    expect(find.textContaining('画布 0,0'), findsOneWidget);

    // Reaching the limit leaves the pointer on the very corner of the desktop.
    await mouse.moveTo(rect.bottomRight - const Offset(0.5, 0.5));
    await tester.pump(const Duration(seconds: 4));
    final corner = remoteOf(tester);
    expect(corner.dx, greaterThanOrEqualTo(1919));
    expect(corner.dy, greaterThanOrEqualTo(1079));
    await mouse.removePointer();
  });

  testWidgets('the middle mode keeps the cursor near the middle', (tester) async {
    await tester.pumpWidget(const ReproApp());
    await tester.pump();

    final rect = tester.getRect(find.byKey(const ValueKey('desktop')));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: rect.center);
    await mouse.moveTo(rect.center);
    await mouse.moveTo(rect.bottomRight - const Offset(0.5, 0.5));
    await tester.pump(const Duration(seconds: 4));

    expect(remoteOf(tester).dx, lessThan(1300));
    await mouse.removePointer();
  });
}
