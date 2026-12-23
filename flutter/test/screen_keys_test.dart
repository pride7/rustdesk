import 'package:flutter/material.dart';
import 'package:flutter_hbb/generated_bridge.dart' hide Display;
import 'package:flutter_hbb/mobile/widgets/screen_keys.dart';
import 'package:flutter_hbb/mobile/widgets/screen_keys_layout.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

class _Binding extends Fake implements RustdeskImpl {
  final options = <String, String>{};

  /// Every key event sent to the remote computer: USB code and down or up.
  final sent = <(int, bool)>[];

  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name;

  @override
  String mainGetLocalOption({required String key, dynamic hint}) =>
      options[key] ?? '';

  @override
  Future<void> mainSetLocalOption(
      {required String key, required String value, dynamic hint}) async {
    options[key] = value;
  }

  @override
  String mainGetPeerOptionSync(
          {required String id, required String key, dynamic hint}) =>
      options[key] ?? '';

  @override
  Future<void> sessionPeerOption(
      {required UuidValue sessionId,
      required String name,
      required String value,
      dynamic hint}) async {
    options[name] = value;
  }

  @override
  Future<String?> sessionGetKeyboardMode(
          {required UuidValue sessionId, dynamic hint}) async =>
      'map';

  @override
  Future<void> sessionHandleFlutterKeyEvent(
      {required UuidValue sessionId,
      required String character,
      required int usbHid,
      required int lockModes,
      required bool downOrUp,
      dynamic hint}) async {
    sent.add((usbHid, downOrUp));
  }
}

class _Input extends Fake implements InputModel {
  @override
  final UuidValue sessionId = const Uuid().v4obj();
  @override
  bool get isViewCamera => false;
}

class _FFI extends Fake implements FFI {
  _FFI() {
    ffiModel = FfiModel(WeakReference(this));
    ffiModel.pi.displays.add(Display());
    ffiModel.waitForFirstImage.value = false;
  }
  @override
  final InputModel inputModel = _Input();
  @override
  UuidValue get sessionId => inputModel.sessionId;
  @override
  late final FfiModel ffiModel;
}

void main() {
  late _Binding binding;
  late _FFI ffi;
  setUp(() {
    platformFFI.setBindingForTesting(binding = _Binding());
    ffi = _FFI();
  });

  ScreenKeysController controller() =>
      ScreenKeysController(ffi: ffi, id: 'peer');

  Future<void> pump(WidgetTester tester, ScreenKeysController controller,
          {VoidCallback? onPictureTap}) =>
      tester.pumpWidget(MaterialApp(
        home: Stack(children: [
          Positioned.fill(
            child: GestureDetector(
                behavior: HitTestBehavior.opaque, onTap: onPictureTap),
          ),
          ScreenKeysLayer(controller: controller, softKeyboardVisible: false),
        ]),
      ));

  test('a layout of one\'s own is there again in the next session', () {
    final layout = ScreenKeyLayout(id: 'u1', name: 'Game', keys: const [
      ScreenKey(
          id: 'c0',
          type: ScreenKeyType.combo,
          inputs: ['ControlLeft', 'KeyC'],
          toggle: true,
          label: 'Copy',
          landscape: ScreenKeyPlace(.25, .5, 1.5)),
      ScreenKey(
          id: 'c1',
          type: ScreenKeyType.stick,
          stick: ScreenStickKeys.arrows,
          landscape: ScreenKeyPlace(.1, .8),
          portrait: ScreenKeyPlace(.2, .9)),
    ]);
    controller()
      ..put(layout)
      ..use(layout)
      ..setOpacity(.5, save: true);

    final next = controller();
    expect(next.active?.toJson(), layout.toJson());
    expect(next.opacity, .5);

    next.setShown(false);
    expect(controller().active, isNull);
  });

  testWidgets('a key goes down once, and up when the keys are hidden',
      (tester) async {
    final keys = controller();
    keys.use(keys.layouts.firstWhere((e) => e.name == 'WASD'));
    await pump(tester, keys);
    const e = 0x08, w = 0x1a;

    await tester.startGesture(tester.getCenter(find.text('E')));
    await tester.startGesture(tester.getCenter(find.text('W')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(binding.sent, [(e, true), (w, true)]);

    keys.setShown(false);
    await tester.pump();
    expect(find.text('E'), findsNothing);
    expect(binding.sent.skip(2), unorderedEquals([(e, false), (w, false)]));

    await tester.pump(const Duration(seconds: 2));
    expect(binding.sent, hasLength(4));
  });

  testWidgets('touches beside the controls reach the picture', (tester) async {
    final keys = controller();
    keys.use(keys.layouts.firstWhere((e) => e.name == 'WASD'));
    var taps = 0;
    await pump(tester, keys, onPictureTap: () => taps++);

    await tester.tapAt(const Offset(400, 150));
    expect(taps, 1);
    expect(binding.sent, isEmpty);

    await tester.tap(find.text('E'));
    await tester.pump();
    expect(taps, 1);
    expect(binding.sent, hasLength(2));
  });
}
