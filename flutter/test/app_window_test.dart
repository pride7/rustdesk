import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/widgets/app_window.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/app_window_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

class _Binding extends Fake implements RustdeskImpl {
  final options = <String, String>{};
  final commands = <Map<String, dynamic>>[];
  bool closed = false;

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
      options['$id/$key'] ?? '';
  @override
  bool mainSetPeerOptionSync(
      {required String id,
      required String key,
      required String value,
      dynamic hint}) {
    options['$id/$key'] = value;
    return true;
  }

  @override
  Future<void> sessionPride7Command(
      {required UuidValue sessionId,
      required String command,
      dynamic hint}) async {
    commands.add(jsonDecode(command));
  }

  @override
  Future<void> sessionClose(
      {required UuidValue sessionId, dynamic hint}) async {
    closed = true;
  }
}

class _Canvas extends Fake implements CanvasModel {
  @override
  Size getSize() => const Size(900, 600);
}

class _FfiModel extends Fake implements FfiModel {
  @override
  final pi = PeerInfo();
}

class _FFI extends Fake implements FFI {
  @override
  final id = '1';
  @override
  final sessionId = const Uuid().v4obj();
  @override
  final canvasModel = _Canvas();
  @override
  final ffiModel = _FfiModel();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const notepad = PeerAppInfo(name: 'Notepad', path: r'C:\Notepad.exe');
  late _Binding binding;

  setUp(() {
    platformFFI.setBindingForTesting(binding = _Binding());
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('mixin.one/flutter_multi_window'),
            (_) async => null);
  });

  test('the session ends with a peer that would send its desktop', () {
    final model = AppWindowModel(_FFI(), notepad)..onPeerInfo();
    expect(model.phase.value, AppWindowPhase.unsupported);
    expect(binding.closed, true);
    expect(binding.commands, isEmpty);
  });

  test('the app opens at the size of the window, also after a reconnect', () {
    final ffi = _FFI();
    ffi.ffiModel.pi.platformAdditions['support_app_window'] = true;
    final model = AppWindowModel(ffi, null)..onPeerInfo();
    expect(model.picking.value, true);
    model.open(notepad);
    model.onPeerInfo();
    expect(binding.closed, false);
    expect(binding.commands.map((c) => c['command']),
        ['get_app_windows', 'open_app_window', 'open_app_window']);
    expect(binding.commands.last['path'], notepad.path);
    expect(binding.commands.last['width'], 900);
  });

  test('the background mode is kept for the peer, if it still has it', () {
    final ffi = _FFI();
    final additions = ffi.ffiModel.pi.platformAdditions;
    additions['support_app_window'] = true;
    additions['support_app_background'] = true;
    final model = AppWindowModel(ffi, notepad)..onPeerInfo();
    expect(binding.commands.map((c) => c['command']), ['open_app_window']);
    model.setBackground(true);
    model.handleEvent(
        'app_window_state', {'state': 'NotInBackground', 'error': 'drop'});
    expect(model.notice.value, AppBackgroundEvent.drop);

    // Before the app opens, so that it never comes to the front.
    binding.commands.clear();
    AppWindowModel(ffi, notepad).onPeerInfo();
    expect(binding.commands.first,
        {'command': 'app_window_background', 'on': true});
    expect(binding.commands.last['command'], 'open_app_window');

    binding.commands.clear();
    additions.remove('support_app_background');
    AppWindowModel(ffi, notepad).onPeerInfo();
    expect(binding.commands.map((c) => c['command']), ['open_app_window']);
  });

  test('apps are pinned per peer, once', () async {
    await setAppPinned('1', notepad, true);
    await setAppPinned('1',
        const PeerAppInfo(name: 'Notepad', path: r'c:\notepad.EXE'), true);
    expect(pinnedAppsOf('1').length, 1);
    expect(pinnedAppsOf('2'), isEmpty);
    await setAppPinned('1', notepad, false);
    expect(isAppPinned('1', notepad), false);
  });
}
