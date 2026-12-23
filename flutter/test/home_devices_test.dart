import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/view_only_session.dart';
import 'package:flutter_hbb/common/widgets/peer_cover.dart';
import 'package:flutter_hbb/desktop/pages/home_devices.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/peer_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

Peer _peer(String id, {String alias = '', bool online = false}) =>
    Peer.fromJson({'id': id, 'alias': alias})..online = online;

class _PeerConfig extends Fake implements RustdeskImpl {
  final options = <String, String>{};
  bool viewOnly = false;

  @override
  String mainGetPeerOptionSync(
          {required String id, required String key, dynamic hint}) =>
      options[key] ?? '';
  @override
  bool mainSetPeerOptionSync(
      {required String id,
      required String key,
      required String value,
      dynamic hint}) {
    options[key] = value;
    return true;
  }

  @override
  bool sessionGetToggleOptionSync(
          {required UuidValue sessionId, required String arg, dynamic hint}) =>
      viewOnly;
  @override
  Future<void> sessionToggleOption(
      {required UuidValue sessionId,
      required String value,
      dynamic hint}) async {
    viewOnly = !viewOnly;
  }
}

class _Session extends Fake implements FFI {
  @override
  UuidValue get sessionId => const Uuid().v4obj();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('favorites come first and each device is listed once', () {
    final devices = mergeHomeDevices(
      favoriteIds: ['2', '3', '9'],
      favorites: [_peer('3'), _peer('2', alias: 'old', online: true)],
      recents: [_peer('1'), _peer('2', alias: 'new')],
    );
    expect(devices.map((p) => p.id), ['2', '3', '1']);
    expect(devices.first.alias, 'new');
    expect(devices.first.online, true);
  });

  test('view only lasts for the session it was asked for', () {
    final config = _PeerConfig();
    platformFFI.setBindingForTesting(config);
    void ask() => config.options[kViewOnlyAskedOption] =
        '${DateTime.now().millisecondsSinceEpoch}';
    bool connect() {
      applyViewOnlySession(_Session(), '1');
      return config.viewOnly;
    }

    ask();
    expect(connect(), true);
    ask();
    expect(connect(), true);
    expect(connect(), false);

    // The user's own choice stays.
    config.viewOnly = true;
    ask();
    expect(connect(), true);
    expect(connect(), true);
  });

  test('a cover is a small JPEG, kept in the folder of the covers', () async {
    final dir = await Directory.systemTemp.createTemp('covers');
    addTearDown(() => dir.delete(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => dir.path);
    Uint8List jpeg(int length) =>
        Uint8List(length)..setAll(0, [0xFF, 0xD8, 0xFF]);

    const id = r'..\..\1@host:1/2?key=3';
    await savePeerCover(id, jpeg(1000));
    await savePeerCover(id, jpeg(256 * 1024 + 1));
    await savePeerCover(id, Uint8List(500));
    expect((await loadPeerCover(id))?.length, 1000);
    expect(await loadPeerCover('2'), null);
    final files = dir.listSync(recursive: true).whereType<File>();
    expect(files.single.parent.path, endsWith('peer-covers'));
  });
}
