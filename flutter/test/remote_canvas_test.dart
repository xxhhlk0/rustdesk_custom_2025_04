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
  @override
  late final _InputCapture inputModel = _InputCapture(this);
}

class _InputCapture extends InputModel {
  _InputCapture(FFI ffi) : super(WeakReference(ffi));
  final moves = <Offset>[];
  @override
  Map<String, dynamic>? handleMouse(Map<String, dynamic> evt, Offset p,
      {bool onExit = false, bool moveCanvas = true, bool edgeScroll = false}) {
    final e = processEventToPeer(evt, p,
        onExit: onExit, moveCanvas: moveCanvas, edgeScroll: edgeScroll);
    if (e != null && e['type'] == '') {
      moves.add(Offset(double.parse(e['x']), double.parse(e['y'])));
    }
    return e;
  }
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

  testWidgets('the mouse maps straight onto the remote cursor', (tester) async {
    final ffi = mobileSession(tester);
    final canvas = ffi.canvasModel..update(-1000, -275, 1.25);
    canvas.moveDesktopMouse(200, 400);
    expect(Offset(canvas.x, canvas.y), const Offset(-1000, -275));
    expect(canvas.mobileMouseCursor, const Offset(200, 400));
    // Past the view edge the cursor is clamped there, the canvas still stays put.
    canvas.moveDesktopMouse(399.5, 400);
    expect(canvas.mobileMouseCursor, const Offset(399, 400));
    expect(Offset(canvas.x, canvas.y), const Offset(-1000, -275));
    canvas.moveDesktopMouse(200, 400);
  });

  testWidgets('resting inside the edge band slides the canvas on its own',
      (tester) async {
    final ffi = mobileSession(tester);
    final canvas = ffi.canvasModel..update(-1000, -275, 1.25);

    // 60 px short of the edge is still outside the band.
    canvas.moveDesktopMouse(340, 400);
    await tester.pump(const Duration(seconds: 3));
    expect(canvas.x, -1000);

    // Inside the band the desktop keeps sliding with no further pointer moves.
    canvas.moveDesktopMouse(370, 400);
    await tester.pump(const Duration(seconds: 3));
    expect(canvas.x, -2000);
    expect(canvas.mobileMouseCursor, const Offset(370, 400));
    expect(ffi.inputModel.moves.last.dx, closeTo(1896, 1));

    // Leaving the band stops it, and the canvas does not roll back.
    canvas.moveDesktopMouse(200, 400);
    await tester.pump(const Duration(seconds: 3));
    expect(canvas.x, -2000);
  });

  testWidgets('resting on the view corner reaches the desktop corner',
      (tester) async {
    final ffi = mobileSession(tester);
    final canvas = ffi.canvasModel..update(-1000, -275, 1.25);
    canvas.moveDesktopMouse(399, 799);
    await tester.pump(const Duration(seconds: 4));
    expect(Offset(canvas.x, canvas.y), const Offset(-2000, -550));
    expect(ffi.inputModel.moves.last.dx, closeTo(1919, 1));
    // The peer conversion re-applies the top inset, which is non-zero when the
    // host reports itself as a desktop (as it does under `flutter test`).
    expect(ffi.inputModel.moves.last.dy,
        closeTo((799 - CanvasModel.topToEdge - canvas.y) / 1.25, 1));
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
