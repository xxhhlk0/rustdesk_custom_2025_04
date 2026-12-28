import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart' as common;
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

class _Cursor extends Fake implements CursorModel {
  @override
  Rect? get keyHelpToolsRectToAdjustCanvas => null;
}

class _FFI extends Fake implements FFI {
  @override
  final UuidValue sessionId = const Uuid().v4obj();
  @override
  final CursorModel cursorModel = _Cursor();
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
