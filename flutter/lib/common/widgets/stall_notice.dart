// Not in upstream RustDesk. A small card in the session that says why the
// remote picture got choppy or froze. See StallDetector for how it is decided.
import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:flutter_hbb/models/stall_detector.dart';
import 'package:get/get.dart';

const _kOptionStallNotice = 'stallNotice';

bool stallNoticesEnabled() =>
    bind.getLocalFlutterOption(k: _kOptionStallNotice) != 'N';

Future<void> setStallNoticesEnabled(FFI ffi, bool enabled) async {
  await bind.setLocalFlutterOption(
      k: _kOptionStallNotice, v: enabled ? 'Y' : 'N');
  if (!enabled) stallNotice(ffi).value = null;
}

class StallNoticeModel extends ValueNotifier<StallCause?> {
  StallNoticeModel(this._ffi) : super(null);

  final FFI _ffi;
  var _detector = StallDetector();
  String _peerId = '';
  bool _onScreen = false;
  String _imageQuality = '';

  // The page is built again on a reconnect, which must not forget what was
  // dismissed. Phones use one FFI for every peer.
  void _start() {
    if (_peerId != _ffi.id) {
      _peerId = _ffi.id;
      _detector = StallDetector();
    }
    _onScreen = true;
    reset();
  }

  void _setOnScreen(bool v) {
    if (_onScreen == v) return;
    _onScreen = v;
    reset();
  }

  /// For a connection that is lost or being made again: a dialog tells.
  void reset() {
    _detector.reset();
    value = null;
  }

  /// Handles the `update_quality_status` session event. The connection loop
  /// sends one with the speed every second and one with each delay probe.
  void onQualityStatus(Map<String, dynamic> evt) {
    if (!_onScreen) return;
    if (_ffi.ffiModel.waitForFirstImage.isTrue) {
      reset();
      return;
    }
    final delay = int.tryParse(evt['delay'] ?? '');
    if (delay != null) _detector.onProbe(delay);
    final String speed = evt['speed'] ?? '';
    if (speed.isNotEmpty) {
      final String fps = evt['fps'] ?? '';
      _detector.onTick(
          received: !speed.startsWith('0.00'),
          // Frames decoded per display, such as {"0":30}.
          decoded: RegExp(r':\s*[1-9]').hasMatch(fps));
    }
    _refresh();
  }

  Future<void> _refresh() async {
    final cause = _detector.notice;
    if (cause == value) return;
    if (cause != null && !stallNoticesEnabled()) return;
    if (cause == StallCause.slowNetwork) {
      _imageQuality =
          await bind.sessionGetImageQuality(sessionId: _ffi.sessionId) ?? '';
    }
    value = _detector.notice;
  }

  void _dismiss() {
    _detector.dismiss();
    value = null;
  }

  // The same choice as in the image quality menu, where it can be undone.
  void _lowerImageQuality() {
    bind.sessionSetImageQuality(
        sessionId: _ffi.sessionId, value: kRemoteImageQualityLow);
    _dismiss();
  }
}

final _models = Expando<StallNoticeModel>();

StallNoticeModel stallNotice(FFI ffi) => _models[ffi] ??= StallNoticeModel(ffi);

/// Place it in a [Stack] over the remote picture. Only the card itself takes
/// clicks.
class StallNotice extends StatefulWidget {
  final FFI ffi;
  const StallNotice({Key? key, required this.ffi}) : super(key: key);

  @override
  State<StallNotice> createState() => _StallNoticeState();
}

class _StallNoticeState extends State<StallNotice>
    with MultiWindowListener, WidgetsBindingObserver {
  late final StallNoticeModel _model = stallNotice(widget.ffi);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _model._start();
    });
    if (isDesktop) {
      DesktopMultiWindow.addListener(this);
    } else {
      WidgetsBinding.instance.addObserver(this);
    }
  }

  @override
  void dispose() {
    if (isDesktop) {
      DesktopMultiWindow.removeListener(this);
    } else {
      WidgetsBinding.instance.removeObserver(this);
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive) return;
    _model._setOnScreen(state == AppLifecycleState.resumed);
  }

  @override
  void onWindowMinimize() => _model._setOnScreen(false);

  // Which one of these follows a minimized window depends on its state before.
  @override
  void onWindowRestore() => _model._setOnScreen(true);

  @override
  void onWindowMaximize() => _model._setOnScreen(true);

  @override
  void onWindowFocus() => _model._setOnScreen(true);

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: SafeArea(
        child: AnimatedBuilder(
          animation: Listenable.merge([_model, widget.ffi.qualityMonitorModel]),
          builder: (context, _) {
            final cause = _model.value;
            return Container(
              alignment:
                  isMobile ? Alignment.topCenter : Alignment.bottomCenter,
              padding: _margin(context),
              // The pointer is locked to the remote picture in that mode.
              child: Obx(() => IgnorePointer(
                    ignoring: widget.ffi.inputModel.relativeMouseMode.value,
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 200),
                      child: cause == null
                          ? const SizedBox.shrink()
                          : StallNoticeCard(
                              key: ValueKey(cause),
                              cause: cause,
                              imageQuality: _model._imageQuality,
                              onLowerImageQuality: _model._lowerImageQuality,
                              onClose: _model._dismiss,
                            ),
                    ),
                  )),
            );
          },
        ),
      ),
    );
  }

  // Desktop: above a toolbar docked at the bottom and the remote taskbar.
  // Phone: left of the side toolbar, and below the quality monitor in the top
  // right corner unless there is room beside it.
  EdgeInsets _margin(BuildContext context) {
    if (!isMobile) return const EdgeInsets.fromLTRB(16, 16, 16, 72);
    final belowMonitor = widget.ffi.qualityMonitorModel.show &&
        MediaQuery.of(context).size.width < 760;
    return EdgeInsets.fromLTRB(12, belowMonitor ? 156 : 12, 84, 12);
  }
}

class StallNoticeCard extends StatelessWidget {
  final StallCause cause;
  final String imageQuality;
  final VoidCallback onLowerImageQuality;
  final VoidCallback onClose;

  const StallNoticeCard({
    Key? key,
    required this.cause,
    required this.imageQuality,
    required this.onLowerImageQuality,
    required this.onClose,
  }) : super(key: key);

  // The colors of the session toolbar.
  static const _background = Color(0xF2181B21);
  static const _border = Color(0x24FFFFFF);
  static const _foreground = Color(0xFFE6E8EB);
  static const _muted = Color(0xFF9BA2AD);
  static const _button = Color(0x1FFFFFFF);
  static const _danger = Color(0xFFFF6B6B);
  static const _fair = Color(0xFFF5A524);

  @override
  Widget build(BuildContext context) {
    final slow = cause == StallCause.slowNetwork;
    // A custom quality may already be below the lowest preset.
    final canLower = slow &&
        (imageQuality == kRemoteImageQualityBest ||
            imageQuality == kRemoteImageQualityBalanced);
    final hint = !slow
        ? 'No data is arriving, check the network on both sides'
        : imageQuality == kRemoteImageQualityLow
            ? 'Check the network on both sides'
            : 'A lower image quality may help';
    return Semantics(
      liveRegion: true,
      container: true,
      child: Container(
        constraints: BoxConstraints(maxWidth: isMobile ? 360 : 460),
        decoration: BoxDecoration(
          color: _background,
          border: Border.all(color: _border),
          borderRadius: BorderRadius.circular(12),
          boxShadow: const [
            BoxShadow(
                color: Colors.black38, blurRadius: 16, offset: Offset(0, 6)),
          ],
        ),
        child: Material(
          type: MaterialType.transparency,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(width: 14),
              Icon(slow ? Icons.network_check : Icons.link_off,
                  size: 20, color: slow ? _fair : _danger),
              const SizedBox(width: 12),
              Flexible(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  // On a narrow phone the button goes below the text.
                  child: Wrap(
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 12,
                    runSpacing: 8,
                    children: [
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            translate(slow
                                ? 'The network is slow'
                                : 'The connection may be interrupted'),
                            style: const TextStyle(
                                color: _foreground,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(height: 3),
                          Text(translate(hint),
                              style:
                                  const TextStyle(color: _muted, fontSize: 12)),
                        ],
                      ),
                      if (canLower) _lowerButton(),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Tooltip(
                message: translate('Close'),
                child: InkWell(
                  onTap: onClose,
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding: EdgeInsets.all(isMobile ? 12 : 8),
                    child: const Icon(Icons.close, size: 16, color: _muted),
                  ),
                ),
              ),
              const SizedBox(width: 6),
            ],
          ),
        ),
      ),
    );
  }

  // Named as the entry of the image quality menu that it chooses.
  Widget _lowerButton() => InkWell(
        onTap: onLowerImageQuality,
        borderRadius: BorderRadius.circular(8),
        child: Ink(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: _button,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(
            translate('Optimize reaction time'),
            style: const TextStyle(color: _foreground, fontSize: 12),
          ),
        ),
      );
}
