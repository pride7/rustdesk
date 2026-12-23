// Not in upstream RustDesk. A window that shows one app of a Windows peer,
// see `app_window_model.dart`.
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/common/widgets/app_window.dart';
import 'package:flutter_hbb/common/widgets/dialog.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/desktop/pages/remote_page.dart';
import 'package:flutter_hbb/desktop/widgets/remote_toolbar.dart';
import 'package:flutter_hbb/desktop/widgets/tabbar_widget.dart';
import 'package:flutter_hbb/models/app_window_model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/state_model.dart';
import 'package:flutter_hbb/utils/multi_window_manager.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';
import 'package:window_size/window_size.dart' as window_size;

// Local option: where the window of each app was, by `_frameKey`.
const _kFramesOption = 'pride7-app-window-frames';
const _kMaxFrames = 60;

String _frameKey(String id, PeerAppInfo app) => '$id/${app.key}';

Map<String, dynamic> _frames() {
  try {
    return jsonDecode(bind.mainGetLocalOption(key: _kFramesOption))
        as Map<String, dynamic>;
  } catch (_) {
    return {};
  }
}

/// Puts the window where the app was last time, or near the app window used
/// last.
Future<void> restoreAppWindowFrame(
    int windowId, Map<String, dynamic> params) async {
  final window = WindowController.fromWindowId(windowId);
  if (params['app'] != null) {
    final app = PeerAppInfo.fromJson(params['app'] as Map<String, dynamic>);
    final saved = _frames()[_frameKey(params['id'] as String, app)];
    if (saved is List && saved.length == 5) {
      final v = [for (final e in saved) (e as num).toDouble()];
      final frame = Rect.fromLTWH(v[0], v[1], v[2], v[3]);
      final screens = await window_size.getScreenList();
      if (screens.any((s) {
        final part = frame.intersect(s.visibleFrame);
        return part.width >= 100 && part.height >= 40;
      })) {
        if (await window.isMaximized()) await window.unmaximize();
        await window.setFrame(frame);
        // Without a delay it goes back to normal.
        if (v[4] != 0) {
          Future.delayed(const Duration(milliseconds: 300), window.maximize);
        }
        return;
      }
    }
  }
  if (bind
      .getLocalFlutterOption(k: windowFramePrefix + WindowType.AppWindow.name)
      .isEmpty) {
    await _setFirstFrame(window);
  } else {
    await restoreWindowPosition(WindowType.AppWindow, windowId: windowId);
  }
  final others = params['others'] as int? ?? 0;
  if (others > 0 && !await window.isMaximized()) {
    final frame = await window.getFrame();
    await window.setFrame(frame.shift(Offset(30.0 * others, 30.0 * others)));
  }
}

/// The usual first size of a window is in pixels, too small for most apps on a
/// scaled screen.
Future<void> _setFirstFrame(WindowController window) async {
  final center = (await window.getFrame()).center;
  final screens = await window_size.getScreenList();
  if (screens.isEmpty) return;
  final screen = screens.firstWhere((s) => s.frame.contains(center),
      orElse: () => screens.first);
  final scale = isWindows ? screen.scaleFactor : 1.0;
  final area = screen.visibleFrame;
  await window.setFrame(Rect.fromCenter(
      center: area.center,
      width: min(1120 * scale, area.width * 0.9),
      height: min(760 * scale, area.height * 0.9)));
}

class DesktopAppWindowScreen extends StatelessWidget {
  final Map<String, dynamic> params;

  DesktopAppWindowScreen({Key? key, required this.params}) : super(key: key) {
    bind.mainInitInputSource();
    stateGlobal.getInputSource(force: true);
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: gFFI.ffiModel),
          ChangeNotifierProvider.value(value: gFFI.imageModel),
          ChangeNotifierProvider.value(value: gFFI.cursorModel),
          ChangeNotifierProvider.value(value: gFFI.canvasModel),
        ],
        child: Scaffold(
          backgroundColor: isLinux ? Colors.transparent : null,
          body: AppWindowPage(params: params),
        ));
  }
}

class AppWindowPage extends StatefulWidget {
  final Map<String, dynamic> params;
  const AppWindowPage({Key? key, required this.params}) : super(key: key);

  @override
  State<AppWindowPage> createState() => _AppWindowPageState();
}

class _AppWindowPageState extends State<AppWindowPage>
    with MultiWindowListener {
  final _tabController =
      Get.put(DesktopTabController(tabType: DesktopTabType.remoteScreen));
  final _contentKey = UniqueKey();
  Timer? _saveTimer;

  int get _windowId => widget.params['windowId'];

  AppWindowModel? get _model {
    final tabs = _tabController.state.value.tabs;
    if (tabs.isEmpty) return null;
    try {
      return appWindowOf((tabs.first.page as RemotePage).ffi);
    } catch (_) {
      // Not built yet.
      return null;
    }
  }

  @override
  void initState() {
    super.initState();
    RemoteCountState.init();
    _tabController.onSelected = (id) {
      final page = _tabController.widget(id);
      if (page is RemotePage) {
        bind.setCurSessionId(sessionId: page.ffi.sessionId);
      }
    };
    _tabController.onRemoved = (_, id) => _onRemoved(id);
    rustDeskWinManager.setMethodHandler(_onMethodCall);
    DesktopMultiWindow.addListener(this);
    _connect(widget.params);
  }

  @override
  void dispose() {
    DesktopMultiWindow.removeListener(this);
    _saveTimer?.cancel();
    super.dispose();
  }

  void _connect(Map<String, dynamic> params) {
    final id = params['id'] as String;
    final app = params['app'] == null
        ? null
        : PeerAppInfo.fromJson(params['app'] as Map<String, dynamic>);
    ConnectionTypeState.init(id);
    _tabController.add(TabInfo(
      key: id,
      label: id,
      closable: false,
      page: RemotePage(
        key: ValueKey(id),
        id: id,
        password: params['password'],
        toolbarState: ToolbarState(),
        tabController: _tabController,
        forceRelay: params['forceRelay'],
        isSharedPassword: params['isSharedPassword'],
        isAppWindow: true,
        app: app,
      ),
    ));
    RemoteCountState.find().value = _tabController.length;
    // The title is built before the page, which has the model.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
  }

  // Closing fails while a message box is being closed.
  Future<void> _closeEmpty() async {
    final window = WindowController.fromWindowId(_windowId);
    for (var i = 0;
        i < 20 && _tabController.length == 0 && !await window.isHidden();
        i++) {
      await window.close();
      await Future.delayed(const Duration(milliseconds: 100));
    }
  }

  void _onRemoved(String id) {
    if (_tabController.length == 0) _closeEmpty();
    ConnectionTypeState.delete(id);
    RemoteCountState.find().value = _tabController.length;
  }

  Future<bool> _onCloseButton() async {
    if (_tabController.length > 0 &&
        await desktopTryShowTabAuditDialogCloseCancelled(
          id: _tabController.state.value.tabs[0].key,
          tabController: _tabController,
        )) {
      return false;
    }
    _tabController.clear();
    // Closed from the taskbar, the window is shown and then hidden, but Windows
    // may show it last.
    Future.delayed(const Duration(milliseconds: 300), _closeEmpty);
    return true;
  }

  Future<dynamic> _onMethodCall(call, fromWindowId) async {
    if (call.method == kWindowEventNewAppWindow) {
      // The window was closed before, and is used again.
      if (stateGlobal.fullscreen.isTrue) {
        await WindowController.fromWindowId(_windowId).setFullscreen(false);
        stateGlobal.setFullscreen(false, procWnd: false);
      }
      final params = jsonDecode(call.arguments) as Map<String, dynamic>;
      await restoreAppWindowFrame(_windowId, params);
      _connect(params);
      unawaited(windowOnTop(_windowId));
    } else if (call.method == kWindowEventActiveSession) {
      final args = jsonDecode(call.arguments);
      final model = _model;
      if (model == null || model.ffi.id != args['id']) return false;
      final app = args['app'] == null
          ? null
          : PeerAppInfo.fromJson(args['app'] as Map<String, dynamic>);
      if (model.current.value?.key != app?.key) return false;
      unawaited(windowOnTop(_windowId));
      return true;
    } else if (call.method == 'onDestroy') {
      _tabController.clear();
    } else if (call.method == kWindowActionRebuild) {
      reloadCurrentWindow();
    } else if (call.method == kWindowEventSetFullscreen) {
      stateGlobal.setFullscreen(call.arguments == 'true');
    }
    return null;
  }

  // ------------------------------------------------------------- the frame

  Future<void> _saveFrame() async {
    final model = _model;
    final app = model?.current.value;
    if (model == null || app == null) return;
    if (stateGlobal.isMinimized || stateGlobal.fullscreen.isTrue) return;
    final frames = _frames();
    final key = _frameKey(model.ffi.id, app);
    final window = WindowController.fromWindowId(_windowId);
    if (await window.isMaximized()) {
      final old = frames[key];
      if (old is! List || old.length != 5) return;
      frames[key] = [...old.take(4), 1];
    } else {
      final f = await window.getFrame();
      if (f.left < -10000 || f.top < -10000 || f.width < 100) return;
      // The app used last goes last.
      frames.remove(key);
      frames[key] = [f.left, f.top, f.width, f.height, 0];
    }
    while (frames.length > _kMaxFrames) {
      frames.remove(frames.keys.first);
    }
    await bind.mainSetLocalOption(
        key: _kFramesOption, value: jsonEncode(frames));
  }

  void _frameChanged() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 1), () async {
      try {
        await _saveFrame();
      } catch (e) {
        debugPrint('Failed to save the frame of an app: $e');
      }
    });
  }

  @override
  void onWindowMoved() => _frameChanged();
  @override
  void onWindowResized() => _frameChanged();
  @override
  void onWindowMaximize() => _frameChanged();
  @override
  void onWindowUnmaximize() => _frameChanged();

  // ------------------------------------------------------------- the look

  @override
  Widget build(BuildContext context) {
    final child = Scaffold(
      backgroundColor: Theme.of(context).colorScheme.background,
      body: DesktopTab(
        controller: _tabController,
        onWindowCloseButton: _onCloseButton,
        showLogo: false,
        pageViewBuilder: (pageView) => pageView,
        labelGetter: DesktopTab.tablabelGetter,
        selectedTabBackgroundColor: Colors.transparent,
        tabBuilder: (key, icon, label, themeConf) => _title(context, label),
      ),
    );
    final page = isLinux
        ? buildVirtualWindowFrame(context, child)
        : workaroundWindowBorder(
            context,
            Obx(() => Container(
                  decoration: BoxDecoration(
                    border: Border.all(
                        color: MyTheme.color(context).border!,
                        width: stateGlobal.windowBorderWidth.value),
                  ),
                  child: child,
                )));
    return isMacOS || kUseCompatibleUiMode
        ? page
        : Obx(() => SubWindowDragToResizeArea(
              key: _contentKey,
              child: page,
              childPadding: kDragToResizeAreaPadding,
              resizeEdgeSize: stateGlobal.resizeEdgeSize.value,
              enableResizeEdges: subWindowManagerEnableResizeEdges,
              windowId: stateGlobal.windowId,
            ));
  }

  // The app and its window's title, then the computer it runs on.
  Widget _title(BuildContext context, Widget peer) {
    final model = _model;
    if (model == null) return peer;
    // The bar takes drags of the window only next to its tabs.
    return GestureDetector(
      onPanStart: (_) => startDragging(false),
      child: Obx(() {
        final app = model.current.value;
        final title = model.title.value;
        // The peer's name is known when these change.
        model.phase.value;
        model.picking.value;
        return Row(children: [
          if (app != null) ...[
            appIcon(app, 16),
            const SizedBox(width: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: Text(title.isEmpty ? app.name : title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 13)),
            ),
            const SizedBox(width: 10),
          ],
          DefaultTextStyle.merge(
              style:
                  TextStyle(fontSize: 12, color: Theme.of(context).hintColor),
              child: Text(model.peerLabel)),
        ]);
      }),
    );
  }
}
