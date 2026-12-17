// Not in upstream RustDesk. App mode: a session shows one program of a
// Windows peer alone, on a virtual display the peer plugs in for it, sized to
// this window. See `PeerApp` and `OpenApp` in message.proto.
import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';
import 'package:get/get.dart';

// Per peer: the app to open once the session to it is up.
const _kPendingApp = 'pride7-app-pending';
// Local: the apps pinned to the home page.
const _kPinnedApps = 'pride7-pinned-apps';

class PeerAppInfo {
  final String name;
  final String path;
  final String shortcut;
  final int window;
  final String title;
  const PeerAppInfo(
      {required this.name,
      required this.path,
      this.shortcut = '',
      this.window = 0,
      this.title = ''});

  factory PeerAppInfo.fromJson(Map<String, dynamic> m) => PeerAppInfo(
        name: m['name'] as String? ?? '',
        path: m['path'] as String? ?? '',
        shortcut: m['shortcut'] as String? ?? '',
        window: m['window'] as int? ?? 0,
        title: m['title'] as String? ?? '',
      );

  Map<String, dynamic> toJson() => {
        'name': name,
        'path': path,
        'shortcut': shortcut,
        'window': window,
        'title': title,
      };

  bool get running => window != 0;
}

class AppModeState {
  // The app shown, null outside app mode.
  final current = Rxn<PeerAppInfo>();
  // The peer's apps, null until it has answered.
  final apps = ValueNotifier<List<PeerAppInfo>?>(null);
  final followSize = true.obs;
  int display = -1;
  PeerAppInfo? opening;
  Timer? _switchTimer;
  Timer? _resizeTimer;
  Size? _lastSize;
  VoidCallback? _sizeListener;
}

final _states = Expando<AppModeState>();

AppModeState appModeOf(FFI ffi) => _states[ffi] ??= AppModeState();

bool supportsAppMode(FFI ffi) =>
    isDesktop &&
    ffi.ffiModel.keyboard &&
    ffi.ffiModel.pi.platformAdditions['support_app_mode'] == true;

/// Called before connecting: the session to `id` opens `app` when it is up,
/// or lets the user pick one when `app` is null.
void requestOpenApp(String id, {PeerAppInfo? app}) {
  final value = app == null
      ? jsonEncode({'pick': true})
      : jsonEncode({...app.toJson(), 'window': 0});
  // Sync: the session window reads it as soon as it is told to connect.
  bind.mainSetPeerOptionSync(id: id, key: _kPendingApp, value: value);
}

/// Asks for `app` (or the picker) on `id` and brings up the session to it.
/// A session already open gets the request directly: connecting again would
/// rebuild its page state, which resets its current display to the first one.
Future<void> openAppOnPeer(String id,
    {PeerAppInfo? app, required VoidCallback connect}) async {
  requestOpenApp(id, app: app);
  final res = await rustDeskWinManager.call(
      WindowType.RemoteDesktop, kWindowEventActiveSession, id);
  if (res.result != true) connect();
}

/// Opens the app asked for with `requestOpenApp`, once per request.
void applyPendingApp(FFI ffi, String id) {
  if (!isDesktop || ffi.connType != ConnType.defaultConn) return;
  final raw = bind.mainGetPeerOptionSync(id: id, key: _kPendingApp);
  if (raw.isEmpty) return;
  // Through the session, so its own copy of the peer's options drops it too.
  bind.sessionPeerOption(sessionId: ffi.sessionId, name: _kPendingApp, value: '');
  if (!supportsAppMode(ffi)) {
    showToast(translate('app_mode_unsupported_tip'));
    return;
  }
  // The remote page dismisses every dialog when it rebuilds for the first
  // image, so open ours after that frame.
  WidgetsBinding.instance.addPostFrameCallback((_) {
    try {
      final m = jsonDecode(raw) as Map<String, dynamic>;
      if (m['pick'] == true) {
        showAppPicker(ffi);
      } else {
        openApp(ffi, PeerAppInfo.fromJson(m));
      }
    } catch (e) {
      debugPrint('Failed to open the pending app: $e');
    }
  });
  WidgetsBinding.instance.scheduleFrame();
}

/// For a session that was already up when an app was asked for.
void applyPendingAppIfConnected(FFI ffi, String id) {
  if (ffi.ffiModel.pi.isSet.isTrue) applyPendingApp(ffi, id);
}

void requestPeerApps(FFI ffi) {
  appModeOf(ffi).apps.value = null;
  bind.sessionGetPeerApps(sessionId: ffi.sessionId);
}

String _peerLabel(FFI ffi) {
  final alias = bind.mainGetPeerOptionSync(id: ffi.id, key: 'alias');
  if (alias.isNotEmpty) return alias;
  final host = ffi.ffiModel.pi.hostname;
  return host.isNotEmpty ? host : ffi.id;
}

void openApp(FFI ffi, PeerAppInfo app) {
  appModeOf(ffi).opening = app;
  ffi.dialogManager.show(
    (setState, close, context) => CustomAlertDialog(
      content: Row(children: [
        const SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2.4)),
        const SizedBox(width: 16),
        Expanded(
            child: Text(translate('Opening {${app.name}}...'))),
      ]),
      actions: [
        dialogButton('Cancel', onPressed: close, isOutline: true),
      ],
      onCancel: close,
    ),
    tag: 'app-mode-opening',
  );
  bind.sessionOpenApp(sessionId: ffi.sessionId, app: jsonEncode(app.toJson()));
}

/// Handles the `peer_apps` and `app_opened` session events.
void handleAppModeEvent(FFI ffi, String name, Map<String, dynamic> evt) {
  final state = appModeOf(ffi);
  try {
    if (name == 'peer_apps') {
      final list = jsonDecode(evt['apps'] as String) as List<dynamic>;
      state.apps.value = [
        for (final a in list) PeerAppInfo.fromJson(a as Map<String, dynamic>)
      ];
    } else if (name == 'app_opened') {
      ffi.dialogManager.dismissByTag('app-mode-opening');
      final opening = state.opening;
      state.opening = null;
      final display = int.tryParse(evt['display'] as String) ?? -1;
      if (display < 0 || opening == null) {
        final error = evt['error'] as String? ?? '';
        msgBox(
            ffi.sessionId,
            'custom-nocancel-nook-hasclose',
            translate('Failed to open {${opening?.name ?? ''}}'),
            error,
            '',
            ffi.dialogManager);
        return;
      }
      _enterAppMode(
          ffi,
          PeerAppInfo(
            name: opening.name,
            path: opening.path,
            shortcut: opening.shortcut,
            window: int.tryParse(evt['window'] as String) ?? 0,
            title: evt['title'] as String? ?? '',
          ),
          display);
    }
  } catch (e) {
    debugPrint('Failed to handle $name: $e');
  }
}

void _enterAppMode(FFI ffi, PeerAppInfo app, int display) {
  final state = appModeOf(ffi);
  state.current.value = app;
  state.display = display;
  _setWindowTitle('${app.name} — ${_peerLabel(ffi)}');
  state._sizeListener ??= () => _onCanvasChanged(ffi);
  ffi.canvasModel.removeListener(state._sizeListener!);
  ffi.canvasModel.addListener(state._sizeListener!);
  // The peer reports its new display a moment after plugging it in.
  state._switchTimer?.cancel();
  var tries = 0;
  state._switchTimer = Timer.periodic(const Duration(milliseconds: 300), (timer) {
    final pi = ffi.ffiModel.pi;
    if (state.current.value == null || ++tries > 40) {
      timer.cancel();
      return;
    }
    if (pi.currentDisplay != display) {
      if (display < pi.displays.length && tries % 5 == 1) {
        openMonitorInTheSameTab(display, ffi, pi, recordSelection: false);
      }
      return;
    }
    if (pi.resolutions.isEmpty) return;
    timer.cancel();
    _fitToWindow(ffi);
  });
  requestPeerApps(ffi);
}

void exitAppMode(FFI ffi) {
  final state = appModeOf(ffi);
  state.current.value = null;
  state._switchTimer?.cancel();
  state._resizeTimer?.cancel();
  if (state._sizeListener != null) {
    ffi.canvasModel.removeListener(state._sizeListener!);
  }
  _setWindowTitle(getWindowNameWithId(ffi.id));
  // The app's display shows nothing but the app: go back to the main one.
  final pi = ffi.ffiModel.pi;
  final primary = pi.primaryDisplay >= 0 && pi.primaryDisplay < pi.displays.length
      ? pi.primaryDisplay
      : 0;
  if (pi.currentDisplay == state.display &&
      primary != state.display &&
      primary < pi.displays.length) {
    openMonitorInTheSameTab(primary, ffi, pi, recordSelection: false);
  }
}

void _setWindowTitle(String title) {
  if (!isDesktop || stateGlobal.windowId < 0) return;
  WindowController.fromWindowId(stateGlobal.windowId).setTitle(title);
}

void setFollowWindowSize(FFI ffi, bool on) {
  appModeOf(ffi).followSize.value = on;
  if (on) _fitToWindow(ffi);
}

void _onCanvasChanged(FFI ffi) {
  final state = appModeOf(ffi);
  final size = ffi.canvasModel.getSize();
  if (size == state._lastSize) return;
  state._lastSize = size;
  // Wait until the window has stopped changing size.
  state._resizeTimer?.cancel();
  state._resizeTimer =
      Timer(const Duration(milliseconds: 700), () => _fitToWindow(ffi));
}

void _fitToWindow(FFI ffi) {
  final state = appModeOf(ffi);
  final pi = ffi.ffiModel.pi;
  if (state.current.value == null ||
      !state.followSize.value ||
      pi.currentDisplay != state.display) {
    return;
  }
  // In logical pixels, so the app looks as big as on a screen of this size.
  final size = ffi.canvasModel.getSize();
  final best = closestResolution(pi.resolutions, size.width, size.height);
  if (best == null) return;
  final rect = ffi.ffiModel.rect;
  if (rect != null &&
      rect.width.round() == best.width &&
      rect.height.round() == best.height) {
    return;
  }
  bind.sessionChangeResolution(
      sessionId: ffi.sessionId,
      display: state.display,
      width: best.width,
      height: best.height);
}

/// The resolution nearest to `width` × `height` in both directions.
Resolution? closestResolution(
    List<Resolution> resolutions, double width, double height) {
  if (width <= 0 || height <= 0) return null;
  Resolution? best;
  var bestScore = double.infinity;
  for (final r in resolutions) {
    if (r.width <= 0 || r.height <= 0) continue;
    final score = (math.log(r.width / width)).abs() +
        (math.log(r.height / height)).abs();
    if (score < bestScore) {
      best = r;
      bestScore = score;
    }
  }
  return best;
}

// ---------------------------------------------------------------- pinning

class PinnedApp {
  final String peerId;
  final String peerLabel;
  final PeerAppInfo app;
  const PinnedApp(this.peerId, this.peerLabel, this.app);
}

List<PinnedApp> pinnedApps() {
  try {
    final list =
        jsonDecode(bind.mainGetLocalOption(key: _kPinnedApps)) as List<dynamic>;
    return [
      for (final e in list)
        PinnedApp(e['id'] as String, e['label'] as String? ?? '',
            PeerAppInfo.fromJson(e['app'] as Map<String, dynamic>))
    ];
  } catch (_) {
    return [];
  }
}

void _savePinned(List<PinnedApp> list) {
  bind.mainSetLocalOption(
      key: _kPinnedApps,
      value: jsonEncode([
        for (final p in list)
          {
            'id': p.peerId,
            'label': p.peerLabel,
            'app': {...p.app.toJson(), 'window': 0, 'title': ''},
          }
      ]));
}

bool isAppPinned(String peerId, String path) => pinnedApps().any(
    (p) => p.peerId == peerId && p.app.path.toLowerCase() == path.toLowerCase());

void setAppPinned(FFI ffi, PeerAppInfo app, bool pinned) {
  final list = pinnedApps()
      .where((p) => !(p.peerId == ffi.id &&
          p.app.path.toLowerCase() == app.path.toLowerCase()))
      .toList();
  if (pinned) list.add(PinnedApp(ffi.id, _peerLabel(ffi), app));
  _savePinned(list);
}

void _unpin(PinnedApp app) {
  _savePinned(pinnedApps()
      .where((p) => !(p.peerId == app.peerId && p.app.path == app.app.path))
      .toList());
}

Widget _appAvatar(String name, double size) {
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

/// The "Pinned apps" row of the home page; nothing when none are pinned.
class PinnedAppsRow extends StatefulWidget {
  const PinnedAppsRow({Key? key}) : super(key: key);

  @override
  State<PinnedAppsRow> createState() => _PinnedAppsRowState();
}

class _PinnedAppsRowState extends State<PinnedAppsRow> {
  String _raw = '';
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _raw = bind.mainGetLocalOption(key: _kPinnedApps);
    // Sessions pin apps from their own windows.
    _timer = Timer.periodic(const Duration(seconds: 2), (_) {
      final raw = bind.mainGetLocalOption(key: _kPinnedApps);
      if (raw != _raw && mounted) setState(() => _raw = raw);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final apps = pinnedApps();
    if (apps.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(right: 24, bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(translate('Pinned apps'),
              style: theme.textTheme.titleSmall
                  ?.copyWith(fontWeight: FontWeight.bold)),
          const SizedBox(height: 10),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [for (final a in apps) _tile(context, a)],
          ),
        ],
      ),
    );
  }

  Widget _tile(BuildContext context, PinnedApp a) {
    final theme = Theme.of(context);
    return GestureDetector(
      onSecondaryTapUp: (d) async {
        final v = await showMenu<int>(
          context: context,
          position: RelativeRect.fromLTRB(d.globalPosition.dx,
              d.globalPosition.dy, d.globalPosition.dx, d.globalPosition.dy),
          items: [PopupMenuItem(value: 1, child: Text(translate('Unpin')))],
        );
        if (v == 1) {
          _unpin(a);
          setState(() => _raw = bind.mainGetLocalOption(key: _kPinnedApps));
        }
      },
      child: Material(
        color: theme.cardColor,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: theme.dividerColor),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => openAppOnPeer(a.peerId,
              app: a.app, connect: () => connect(context, a.peerId)),
          child: Container(
            width: 180,
            padding: const EdgeInsets.all(10),
            child: Row(children: [
              _appAvatar(a.app.name, 36),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(a.app.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.bold)),
                    Text(a.peerLabel.isEmpty ? a.peerId : a.peerLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style:
                            TextStyle(fontSize: 12, color: theme.hintColor)),
                  ],
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- picker

void showAppPicker(FFI ffi) {
  requestPeerApps(ffi);
  final search = TextEditingController();
  PeerAppInfo? selected;
  var pin = false;
  final title =
      translate('Open app on {${_peerLabel(ffi)}}');
  ffi.dialogManager.show((setState, close, context) {
    void open(PeerAppInfo app) {
      close();
      if (pin) setAppPinned(ffi, app, true);
      openApp(ffi, app);
    }

    Widget header(String text) => Padding(
          padding: const EdgeInsets.fromLTRB(4, 10, 4, 4),
          child: Text(translate(text),
              style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: Theme.of(context).hintColor)),
        );

    Widget row(PeerAppInfo a) {
      final isSelected = identical(a, selected);
      return ListTile(
        dense: true,
        selected: isSelected,
        selectedTileColor:
            Theme.of(context).colorScheme.primary.withOpacity(0.12),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        leading: _appAvatar(a.name, 30),
        title: Text(a.name, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: a.running && a.title.isNotEmpty && a.title != a.name
            ? Text(a.title, maxLines: 1, overflow: TextOverflow.ellipsis)
            : null,
        onTap: () => setState(() => selected = a),
        trailing: isSelected
            ? TextButton(
                onPressed: () => open(a), child: Text(translate('Open')))
            : null,
      );
    }

    return CustomAlertDialog(
      title: Text(title),
      contentBoxConstraints: const BoxConstraints(maxWidth: 560),
      content: SizedBox(
        width: 560,
        height: (MediaQuery.of(context).size.height - 200).clamp(160.0, 420.0),
        child: Column(children: [
          TextField(
            controller: search,
            autofocus: true,
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              isDense: true,
              prefixIcon: const Icon(Icons.search, size: 18),
              hintText: translate('Search apps'),
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 10),
          Expanded(
            child: ValueListenableBuilder<List<PeerAppInfo>?>(
              valueListenable: appModeOf(ffi).apps,
              builder: (context, apps, _) {
                if (apps == null) {
                  return const Center(child: CircularProgressIndicator());
                }
                final q = search.text.trim().toLowerCase();
                final shown = apps
                    .where((a) =>
                        q.isEmpty ||
                        a.name.toLowerCase().contains(q) ||
                        a.title.toLowerCase().contains(q))
                    .toList();
                if (shown.isEmpty) {
                  return Center(child: Text(translate('No apps found')));
                }
                final running = shown.where((a) => a.running).toList();
                final menu = shown.where((a) => !a.running).toList();
                return ListView(children: [
                  if (running.isNotEmpty) header('Running'),
                  for (final a in running) row(a),
                  if (menu.isNotEmpty) header('Start menu'),
                  for (final a in menu) row(a),
                ]);
              },
            ),
          ),
          Row(children: [
            Checkbox(
                value: pin, onChanged: (v) => setState(() => pin = v == true)),
            Text(translate('Pin to home')),
          ]),
        ]),
      ),
      actions: [
        dialogButton('Cancel', onPressed: close, isOutline: true),
        dialogButton('Open',
            onPressed: selected == null ? null : () => open(selected!)),
      ],
      onCancel: close,
      onSubmit: selected == null ? null : () => open(selected!),
    );
  });
}

// ---------------------------------------------------------------- draft

/// A text box for this computer's input method: the text is composed here
/// and sent to the remote computer in one go. It stays open for the next one.
void showDesktopDraft(FFI ffi) {
  final controller = TextEditingController();
  final focus = FocusNode();
  Future<void> send({bool enter = false}) async {
    final text = controller.text;
    controller.clear();
    focus.requestFocus();
    if (text.isNotEmpty) {
      await bind.sessionInputString(sessionId: ffi.sessionId, value: text);
    }
    if (enter) ffi.inputModel.inputKey('VK_RETURN');
  }

  ffi.dialogManager.show((setState, close, context) {
    return CustomAlertDialog(
      title: Text(translate('Draft')),
      contentBoxConstraints: const BoxConstraints(maxWidth: 520),
      content: SizedBox(
        width: 520,
        child: CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.enter, meta: true): () =>
                send(enter: true),
            const SingleActivator(LogicalKeyboardKey.enter, control: true):
                () => send(enter: true),
          },
          child: TextField(
            controller: controller,
            focusNode: focus,
            autofocus: true,
            minLines: 4,
            maxLines: 8,
            keyboardType: TextInputType.multiline,
            decoration: InputDecoration(
              hintText: translate('draft_desktop_tip'),
              border: const OutlineInputBorder(),
            ),
          ),
        ),
      ),
      actions: [
        dialogButton('Close', onPressed: close, isOutline: true),
        dialogButton('Send', onPressed: () => send(), isOutline: true),
        dialogButton('Send and press Enter', onPressed: () => send(enter: true)),
      ],
      onCancel: close,
    );
  }, tag: 'app-mode-draft').whenComplete(focus.dispose);
}
