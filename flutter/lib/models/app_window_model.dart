// Not in upstream RustDesk. A session that shows one window of a Windows peer
// and never its desktop, see `AppWindowLogin` in message.proto.
import 'dart:async';
import 'dart:convert';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/widgets/app_window.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:get/get.dart';

enum AppWindowPhase {
  connecting,
  opening,
  shown,
  // The peer is locked or asks for administrator rights.
  paused,
  closed,
  failed,
  // The peer cannot show single windows.
  unsupported,
}

/// What the card about the background mode says.
enum AppBackgroundEvent { on, click, drop, sameProgram }

const _kOptionBackground = 'app-window-background';

class AppWindowModel {
  final FFI ffi;
  // The app shown, or to be opened. Null until the user has picked one.
  final Rxn<PeerAppInfo> current;
  final phase = AppWindowPhase.connecting.obs;
  final picking = false.obs;
  // The peer's apps, null until it has answered.
  final apps = Rxn<List<PeerAppInfo>>();
  final title = ''.obs;
  final error = ''.obs;
  // The mouse and keyboard of the peer are left to someone who works there.
  final background = false.obs;
  final notice = Rxn<AppBackgroundEvent>();
  Timer? _noticeTimer;
  Size? _sentSize;
  Timer? _resizeTimer;

  AppWindowModel(this.ffi, PeerAppInfo? app) : current = Rxn(app);

  /// There is no picture of the app, so its cover shows instead.
  bool get isCovered =>
      picking.value ||
      phase.value != AppWindowPhase.shown ||
      ffi.ffiModel.waitForFirstImage.value;

  String get peerLabel {
    final alias = bind.mainGetPeerOptionSync(id: ffi.id, key: 'alias');
    if (alias.isNotEmpty) return alias;
    final host = ffi.ffiModel.pi.hostname;
    return host.isNotEmpty ? host : ffi.id;
  }

  void start() {
    ffi.canvasModel.addListener(_onCanvasChanged);
  }

  void dispose() {
    _resizeTimer?.cancel();
    _noticeTimer?.cancel();
    ffi.canvasModel.removeListener(_onCanvasChanged);
  }

  /// The session is up, for the first time or again.
  void onPeerInfo() {
    if (ffi.ffiModel.pi.platformAdditions['support_app_window'] != true) {
      phase.value = AppWindowPhase.unsupported;
      // A peer that does not know app windows sends its desktop.
      bind.sessionClose(sessionId: ffi.sessionId);
      return;
    }
    background.value = supportsBackground &&
        bind.mainGetPeerOptionSync(id: ffi.id, key: _kOptionBackground) == 'Y';
    if (background.value) _sendBackground();
    final app = current.value;
    if (app == null) {
      pick();
    } else {
      open(app);
    }
  }

  bool get supportsBackground =>
      ffi.ffiModel.pi.platformAdditions['support_app_background'] == true;

  void setBackground(bool on) {
    background.value = on;
    bind.mainSetPeerOptionSync(
        id: ffi.id, key: _kOptionBackground, value: on ? 'Y' : '');
    _sendBackground();
    _notify(on ? AppBackgroundEvent.on : null);
  }

  void _sendBackground() =>
      _send({'command': 'app_window_background', 'on': background.value});

  void _notify(AppBackgroundEvent? event) {
    _noticeTimer?.cancel();
    notice.value = event;
    _noticeTimer = Timer(const Duration(seconds: 8), () => notice.value = null);
  }

  void open(PeerAppInfo app) {
    current.value = app;
    picking.value = false;
    phase.value = AppWindowPhase.opening;
    title.value = '';
    error.value = '';
    _updateWindowTitle();
    final size = _sentSize = ffi.canvasModel.getSize();
    _send({
      'command': 'open_app_window',
      ...app.toJson()..remove('icon'),
      'width': size.width.round(),
      'height': size.height.round(),
    });
  }

  void pick() {
    apps.value = null;
    picking.value = true;
    _send({'command': 'get_app_windows'});
  }

  void refreshApps() => _send({'command': 'get_app_windows'});

  void openDesktop(BuildContext context) => connect(context, ffi.id);

  void handleEvent(String name, Map<String, dynamic> evt) {
    if (name == 'app_windows') {
      final list = jsonDecode(evt['apps'] as String) as List<dynamic>;
      apps.value = [
        for (final a in list) PeerAppInfo.fromJson(a as Map<String, dynamic>)
      ];
      // It may have been picked before the icons came.
      final app = current.value;
      if (app != null && app.icon.isEmpty) {
        current.value =
            apps.value!.firstWhereOrNull((a) => a.key == app.key) ?? app;
      }
      return;
    }
    switch (evt['state']) {
      case 'Opening':
        // From these the window has gone, and the peer waits for another one of
        // the app, as after a login.
        phase.value = phase.value == AppWindowPhase.shown ||
                phase.value == AppWindowPhase.paused
            ? AppWindowPhase.closed
            : AppWindowPhase.opening;
        break;
      case 'Shown':
        phase.value = AppWindowPhase.shown;
        _onTitle(evt['title'] as String? ?? '');
        _onCanvasChanged();
        break;
      case 'Paused':
        phase.value = AppWindowPhase.paused;
        break;
      case 'Minimized':
        // The window's own minimize button. The peer has restored it already.
        WindowController.fromWindowId(stateGlobal.windowId).minimize();
        break;
      case 'Closed':
        phase.value = AppWindowPhase.closed;
        break;
      case 'Failed':
        phase.value = AppWindowPhase.failed;
        error.value = evt['error'] as String? ?? '';
        break;
      case 'NotInBackground':
        // It may have been on its way when the mode was turned off.
        if (background.isFalse) break;
        _notify(evt['error'] == 'drop'
            ? AppBackgroundEvent.drop
            : evt['error'] == 'same_program'
                ? AppBackgroundEvent.sameProgram
                : AppBackgroundEvent.click);
        break;
    }
  }

  void _onTitle(String text) {
    title.value = text;
    _updateWindowTitle();
  }

  void _updateWindowTitle() {
    final name = current.value?.name ?? '';
    final text = title.value.isEmpty ? name : title.value;
    WindowController.fromWindowId(stateGlobal.windowId)
        .setTitle(text.isEmpty ? peerLabel : '$text — $peerLabel');
  }

  void _onCanvasChanged() {
    if (phase.value != AppWindowPhase.shown || stateGlobal.isMinimized) return;
    // In logical pixels, so the app looks as big as on a screen of this size.
    final size = ffi.canvasModel.getSize();
    if (size == _sentSize || size.width < 100 || size.height < 100) return;
    // Wait until the window has stopped changing size.
    _resizeTimer?.cancel();
    _resizeTimer = Timer(const Duration(milliseconds: 250), () {
      if (phase.value != AppWindowPhase.shown || ffi.closed) return;
      _sentSize = size;
      _send({
        'command': 'resize_app_window',
        'width': size.width.round(),
        'height': size.height.round(),
      });
    });
  }

  void _send(Map<String, dynamic> command) {
    bind.sessionPride7Command(
        sessionId: ffi.sessionId, command: jsonEncode(command));
  }
}

final _models = Expando<AppWindowModel>();

/// Null for a session with the peer's desktop.
AppWindowModel? appWindowOf(FFI? ffi) => ffi == null ? null : _models[ffi];

/// Makes the session of `ffi` an app window. Before it starts.
AppWindowModel initAppWindow(FFI ffi, PeerAppInfo? app) =>
    _models[ffi] = AppWindowModel(ffi, app);
