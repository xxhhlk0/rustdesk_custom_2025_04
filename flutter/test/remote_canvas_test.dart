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
    tester.view.resetPadding();
    await tester.pump(const Duration(milliseconds: 101));
    expect(canvas.y + 1080 * canvas.scale, canvas.getSize().height);
    expect(canvas.x, -200);
  });

  testWidgets('a held button drags evenly and leaves the canvas alone',
      (tester) async {
    final ffi = mobileSession(tester);
    final canvas = ffi.canvasModel..update(-1000, -275, 1.25);
    final input = InputModel(WeakReference(ffi));
    Offset drag(double x, double y) {
      final event = input.processEventToPeer(
          InputModel.getMouseEventMove()..['buttons'] = 1,
          Offset(x + CanvasModel.leftToEdge, y + CanvasModel.topToEdge))!;
      return Offset(double.parse(event['x']), double.parse(event['y']));
    }

    final start = drag(320, 550);
    final view = Offset(canvas.x, canvas.y);
    final right = drag(345, 550);
    expect(Offset(canvas.x, canvas.y), view);
    expect(right - start, const Offset(20, 0));
    final down = drag(345, 575);
    expect(Offset(canvas.x, canvas.y), view);
    expect(down - start, const Offset(20, 20));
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
