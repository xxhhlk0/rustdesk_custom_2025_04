import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart' as common;
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

class _Peer extends Fake implements FfiModel {
  @override
  final rect = const Rect.fromLTWH(0, 0, 1920, 1080);
  @override
  final pi = PeerInfo()..platform = kPeerPlatformWindows;
  @override
  bool get viewOnly => false;
  @override
  bool get keyboard => true;
}

class _FFI extends Fake implements FFI {
  @override
  final UuidValue sessionId = const Uuid().v4obj();
  @override
  final connType = ConnType.defaultConn;
  @override
  final ffiModel = _Peer();
  @override
  late final cursorModel = CursorModel(WeakReference(this));
  @override
  late final canvasModel = _Canvas(this);
}

class _Canvas extends CanvasModel {
  _Canvas(FFI ffi) : super(WeakReference(ffi));

  @override
  Future<void> updateViewStyle({refreshMousePos = true, notify = true}) async {}
}

void main() {
  testWidgets('mobile viewport follows the visible bar and keyboard',
      (tester) async {
    final mobile = common.isMobile;
    addTearDown(() => common.isMobile = mobile);
    common.isMobile = true;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
    addTearDown(tester.view.reset);
    final canvas = _Canvas(_FFI());
    final base = 844 - CanvasModel.topToEdge - CanvasModel.bottomToEdge;
    canvas.setBottomBarInset(kMinInteractiveDimension);
    expect(canvas.getSize().height, base - 48 - 34 - 47);
    canvas.setBottomBarInset(0);
    expect(canvas.getSize().height, base - 47);
    canvas.setBottomBarInset(kMinInteractiveDimension);
    expect(canvas.getSize().height, base - 48 - 34 - 47);
    tester.view.padding = const FakeViewPadding(top: 47);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    expect(canvas.getSize().height, base - 300 - 47);
    canvas.clear();
    tester.view.resetViewInsets();
    expect(canvas.getSize().height, base - 47);
  });

  _FFI mobileSession(WidgetTester tester) {
    final mobile = common.isMobile;
    addTearDown(() => common.isMobile = mobile);
    common.isMobile = true;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(
        400 + CanvasModel.leftToEdge + CanvasModel.rightToEdge,
        800 + CanvasModel.topToEdge + CanvasModel.bottomToEdge);
    addTearDown(tester.view.reset);
    final ffi = _FFI();
    ffi.canvasModel.updateSize();
    return ffi;
  }

  testWidgets('a zoomed view waits for the pointer before it pans',
      (tester) async {
    final ffi = mobileSession(tester);
    final canvas = ffi.canvasModel..update(-1000, -275, 1.25);
    canvas.moveDesktopMouse(200, 400);
    expect(Offset(canvas.x, canvas.y), const Offset(-1000, -275));
    canvas.moveDesktopMouse(399, 799);
    expect(Offset(canvas.x, canvas.y), const Offset(-2000, -550));
    canvas.moveDesktopMouse(200, 400);
    expect(Offset(canvas.x, canvas.y), const Offset(-2000, -550));
    canvas.moveDesktopMouse(100, 250);
    expect(canvas.x, greaterThan(-2000));
    expect(canvas.y, greaterThan(-550));
    canvas.moveDesktopMouse(0, 0);
    expect(Offset(canvas.x, canvas.y), Offset.zero);
  });

  testWidgets('the canvas reaches the edge with half a view left for the cursor',
      (tester) async {
    final ffi = mobileSession(tester);
    final canvas = ffi.canvasModel..update(-1950, -500, 1.25);
    final input = InputModel(WeakReference(ffi));
    final origin = Offset(CanvasModel.leftToEdge, CanvasModel.topToEdge);
    void move(double x, double y, Offset view, Offset cursor) {
      final event = input.processEventToPeer(
          InputModel.getMouseEventMove(), origin + Offset(x, y))!;
      expect(Offset(canvas.x, canvas.y), view);
      expect(Offset(double.parse(event['x']), double.parse(event['y'])),
          (cursor - view) / canvas.scale);
    }

    move(200, 400, const Offset(-1950, -500), const Offset(200, 400));
    move(230, 430, const Offset(-1980, -530), const Offset(200, 400));
    move(220, 420, const Offset(-1970, -520), const Offset(200, 400));
    move(250, 450, const Offset(-2000, -550), const Offset(200, 400));
    move(300, 500, const Offset(-2000, -550), const Offset(250, 450));
    move(250, 450, const Offset(-2000, -550), const Offset(200, 400));
    move(240, 440, const Offset(-1990, -540), const Offset(200, 400));
  });

  testWidgets('a fast mouse reaches the last pixel after an off-center zoom',
      (tester) async {
    final ffi = mobileSession(tester);
    final canvas = ffi.canvasModel..update(-210, -90, 1.5);
    canvas.moveDesktopMouse(350, 750);
    expect(Offset(canvas.x, canvas.y), const Offset(-210, -90));
    canvas.moveDesktopMouse(360, 760);
    expect(Offset(canvas.x, canvas.y), const Offset(-220, -100));
    canvas.moveDesktopMouse(350, 750);
    expect(Offset(canvas.x, canvas.y), const Offset(-220, -100));
    canvas.moveDesktopMouse(399, 799);
    expect(Offset(canvas.x, canvas.y), const Offset(-2480, -820));
    canvas.moveDesktopMouse(200, 400);
    expect(Offset(canvas.x, canvas.y), const Offset(-2480, -820));
    canvas.moveDesktopMouse(0, 0);
    expect(Offset(canvas.x, canvas.y), Offset.zero);
  });

  testWidgets('closing the keyboard keeps a zoomed desktop inside the viewport',
      (tester) async {
    final ffi = mobileSession(tester);
    final canvas = ffi.canvasModel;
    tester.view.padding = const FakeViewPadding(top: 43);
    canvas.updateSize();
    canvas.update(-200, -323, 1);
    canvas.saveMobileOffsetBeforeSoftKeyboard();
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    canvas.updateSize();
    canvas.restoreMobileOffsetAfterSoftKeyboard();
    tester.view.resetViewInsets();
    await tester.pump(const Duration(milliseconds: 101));
    expect(canvas.y + 1080 * canvas.scale, canvas.getSize().height);
    tester.view.resetPadding();
    canvas.updateMobileViewport();
    expect(canvas.y + 1080 * canvas.scale, canvas.getSize().height);
    expect(canvas.x, -200);
  });

  testWidgets('a zoomed circular drag starts at the last visible hover point',
      (tester) async {
    final ffi = mobileSession(tester);
    final input = InputModel(WeakReference(ffi));
    final canvas = ffi.canvasModel;
    final origin = Offset(CanvasModel.leftToEdge, CanvasModel.topToEdge);
    Offset move(Offset p, {int buttons = 0}) {
      final event = input.processEventToPeer(
          InputModel.getMouseEventMove()..['buttons'] = buttons, p + origin)!;
      return Offset(double.parse(event['x']), double.parse(event['y']));
    }

    const center = Offset(310, 590);
    const start = Offset(340, 590);
    for (final zoom in [0.5, 0.9, 1.25, 1.5]) {
      canvas.update((400 - 1920 * zoom) / 2, (800 - 1080 * zoom) / 2, zoom);
      const middle = Offset(200, 400);
      final peerCenter = (center - Offset(canvas.x, canvas.y)) / zoom;
      move(middle);
      final first = move(start);
      for (var i = 1; i <= 36; i++) {
        final point = center + Offset.fromDirection(i * pi / 18, 30);
        expect((move(point) - peerCenter).distance, closeTo(30 / zoom, 1.5));
      }
      expect((move(start) - first).distance, lessThan(1.5));
      input.processEventToPeer(
          {'type': 'mousedown', 'buttons': 1}, start + origin);
      for (var i = 1; i <= 36; i++) {
        final point = center + Offset.fromDirection(i * pi / 18, 30);
        final remote = move(point, buttons: 1);
        expect((remote - peerCenter).distance, closeTo(30 / zoom, 1.5));
      }
      expect((move(start, buttons: 1) - first).distance, lessThan(1.5));
      input.processEventToPeer(
          {'type': 'mouseup', 'buttons': 1}, start + origin);
    }
  });

  test('only mobile adaptive view fits the remaining dimension', () {
    final mobile = common.isMobile;
    addTearDown(() => common.isMobile = mobile);
    final wide = ViewStyle(
        style: kRemoteViewStyleAdaptive,
        width: 500,
        height: 0,
        displayWidth: 2560,
        displayHeight: 1600);
    final tall = ViewStyle(
        style: kRemoteViewStyleAdaptive,
        width: 0,
        height: 500,
        displayWidth: 2560,
        displayHeight: 1600);
    common.isMobile = true;
    expect(wide.scale, 500 / 2560);
    expect(tall.scale, 500 / 1600);
    common.isMobile = false;
    expect(wide.scale, 1);
    expect(tall.scale, 1);
  });
}
