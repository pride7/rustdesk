// Not in upstream RustDesk. App windows: a window of this computer shows one
// window of a Windows peer, never its desktop.
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';

// Local option: the apps pinned to the home page, of all peers.
const kPinnedAppsOption = 'pride7-pinned-app-windows';

class PeerAppInfo {
  final String name;
  // The program, for finding its windows, empty for a store app.
  final String path;
  // Its name in the peer's folder of all apps, for starting it.
  final String appId;
  // An open window of it, 0 for none.
  final int window;
  final String title;
  // A PNG in base64, empty for none.
  final String icon;
  const PeerAppInfo(
      {required this.name,
      required this.path,
      this.appId = '',
      this.window = 0,
      this.title = '',
      this.icon = ''});

  factory PeerAppInfo.fromJson(Map<String, dynamic> m) => PeerAppInfo(
        name: m['name'] as String? ?? '',
        path: m['path'] as String? ?? '',
        appId: m['app_id'] as String? ?? '',
        window: m['window'] as int? ?? 0,
        title: m['title'] as String? ?? '',
        icon: m['icon'] as String? ?? '',
      );

  Map<String, dynamic> toJson() => {
        'name': name,
        'path': path,
        'app_id': appId,
        'window': window,
        'title': title,
        'icon': icon,
      };

  /// The same for every window of the app.
  String get key => (appId.isEmpty ? path : appId).toLowerCase();
}

Map<String, dynamic> _readPinned() {
  try {
    return jsonDecode(bind.mainGetLocalOption(key: kPinnedAppsOption))
        as Map<String, dynamic>;
  } catch (_) {
    return {};
  }
}

List<PeerAppInfo> pinnedAppsOf(String peerId) => [
      for (final a in _readPinned()[peerId] as List<dynamic>? ?? [])
        PeerAppInfo.fromJson(a as Map<String, dynamic>)
    ];

Future<void> setAppPinned(String peerId, PeerAppInfo app, bool pinned) async {
  final all = _readPinned();
  final apps = pinnedAppsOf(peerId)
      .where((a) => a.key != app.key)
      .toList();
  if (pinned) apps.add(app);
  all[peerId] = [
    for (final a in apps) {...a.toJson(), 'window': 0, 'title': ''}
  ];
  if (apps.isEmpty) all.remove(peerId);
  await bind.mainSetLocalOption(
      key: kPinnedAppsOption, value: jsonEncode(all));
}

bool isAppPinned(String peerId, PeerAppInfo app) =>
    pinnedAppsOf(peerId).any((a) => a.key == app.key);

/// Opens `app` of the peer in a window of its own.
Future<void> openAppWindow(
    BuildContext context, String peerId, PeerAppInfo app) async {
  if (!isDesktop) return;
  final id = await bind.mainHandleRelayId(id: peerId);
  await rustDeskWinManager.newAppWindow(id,
      app: app.toJson(), forceRelay: id != peerId);
}

/// Lets the user pick an app of the peer, in a window that never shows the
/// peer's desktop.
Future<void> pickPeerApp(BuildContext context, String peerId) async {
  if (!isDesktop) return;
  final id = await bind.mainHandleRelayId(id: peerId);
  await rustDeskWinManager.newAppWindow(id, forceRelay: id != peerId);
}

// By their base64, so that a list that is built often decodes them once.
final _icons = <String, Uint8List>{};

/// The program's icon, or a letter for one without.
Widget appIcon(PeerAppInfo app, double size) {
  if (app.icon.isEmpty) return appAvatar(app.name, size);
  if (_icons.length > 1000) _icons.clear();
  final png = _icons.putIfAbsent(app.icon, () {
    try {
      return base64Decode(app.icon);
    } catch (_) {
      return Uint8List(0);
    }
  });
  return Image.memory(png,
      width: size,
      height: size,
      filterQuality: FilterQuality.medium,
      gaplessPlayback: true,
      errorBuilder: (_, __, ___) => appAvatar(app.name, size));
}

Widget appAvatar(String name, double size) {
  const colors = [
    Color(0xFF2FBF71),
    Color(0xFF4F6FD8),
    Color(0xFFD9822B),
    Color(0xFF8A5CD1),
    Color(0xFF1F7A4D),
    Color(0xFF2B5CAD),
    Color(0xFFC9A227),
  ];
  final text = name.isEmpty ? '?' : String.fromCharCode(name.runes.first);
  return Container(
    width: size,
    height: size,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: colors[name.hashCode.abs() % colors.length],
      borderRadius: BorderRadius.circular(size * 0.26),
    ),
    child: Text(text.toUpperCase(),
        style: TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.bold,
            fontSize: size * 0.45)),
  );
}
