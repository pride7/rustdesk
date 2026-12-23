// Not in upstream RustDesk. pride7's session controls on phones: a labeled
// toolbar on the right edge, like 网易UU远程, whose buttons open side panels.
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/common/widgets/peer_extras.dart';
import 'package:flutter_hbb/common/widgets/toolbar.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/mobile/widgets/custom_scale_widget.dart';
import 'package:flutter_hbb/mobile/widgets/gesture_help.dart';
import 'package:flutter_hbb/models/chat_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';

// The toolbar reads the same over any remote wallpaper, as the desktop one.
class _BarStyle {
  static const Color background = Color(0xF2181B21);
  static const Color border = Color(0x24FFFFFF);
  static const Color foreground = Color(0xFFE6E8EB);
  static const Color muted = Color(0xFF9BA2AD);
  static const Color danger = Color(0xFFFF6B6B);
  static const Color good = Color(0xFF2FBF71);
  static const Color fair = Color(0xFFF5A524);
}

class SideToolbarItem {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool danger;
  const SideToolbarItem(this.icon, this.label, this.onTap,
      {this.danger = false});
}

class SideToolbar extends StatefulWidget {
  final List<SideToolbarItem> items;
  final Widget? header;

  /// Folds the toolbar when this turns true, and unfolds it again after.
  final bool makeRoom;
  const SideToolbar(
      {Key? key, required this.items, this.header, this.makeRoom = false})
      : super(key: key);

  @override
  State<SideToolbar> createState() => _SideToolbarState();
}

class _SideToolbarState extends State<SideToolbar> {
  late bool _collapsed = widget.makeRoom;

  @override
  void didUpdateWidget(SideToolbar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.makeRoom != oldWidget.makeRoom) _collapsed = widget.makeRoom;
  }

  @override
  Widget build(BuildContext context) {
    return Positioned(
      top: 0,
      bottom: 0,
      right: _collapsed ? 0 : 6,
      child: Center(child: _collapsed ? _handle() : _bar()),
    );
  }

  Widget _handle() => Tooltip(
        message: translate('Collapse toolbar'),
        child: InkWell(
          onTap: () => setState(() => _collapsed = false),
          borderRadius:
              const BorderRadius.horizontal(left: Radius.circular(10)),
          child: Container(
            width: 22,
            height: 64,
            decoration: const BoxDecoration(
              color: _BarStyle.background,
              borderRadius: BorderRadius.horizontal(left: Radius.circular(10)),
            ),
            child: const Icon(Icons.chevron_left,
                size: 20, color: _BarStyle.foreground),
          ),
        ),
      );

  Widget _bar() => Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          color: _BarStyle.background,
          border: Border.all(color: _BarStyle.border),
          borderRadius: BorderRadius.circular(14),
          boxShadow: const [
            BoxShadow(
                color: Colors.black38, blurRadius: 16, offset: Offset(0, 6)),
          ],
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (widget.header != null) ...[
                widget.header!,
                Container(
                    width: 36,
                    height: 1,
                    margin: const EdgeInsets.symmetric(vertical: 2),
                    color: _BarStyle.border),
              ],
              ...widget.items.map((e) => _button(e, _itemHeight())),
              Container(
                  width: 36,
                  height: 1,
                  margin: const EdgeInsets.symmetric(vertical: 2),
                  color: _BarStyle.border),
              InkWell(
                onTap: () => setState(() => _collapsed = true),
                borderRadius: BorderRadius.circular(8),
                child: const SizedBox(
                  width: 60,
                  height: 28,
                  child: Icon(Icons.chevron_right,
                      size: 20, color: _BarStyle.muted),
                ),
              ),
            ],
          ),
        ),
      );

  // Buttons get shorter, down to 36, so that the bar fits a phone held
  // sideways without scrolling.
  double _itemHeight() {
    final mq = MediaQuery.of(context);
    final available = mq.size.height - mq.padding.vertical - 12;
    final fixed = 43.0 + (widget.header != null ? 49 : 0);
    if (widget.items.isEmpty) return 50;
    return ((available - fixed) / widget.items.length).clamp(36.0, 50.0);
  }

  Widget _button(SideToolbarItem item, double height) {
    final color = item.danger ? _BarStyle.danger : _BarStyle.foreground;
    return InkWell(
      onTap: item.onTap,
      borderRadius: BorderRadius.circular(8),
      child: SizedBox(
        width: 60,
        height: height,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(item.icon, size: 21, color: color),
            SizedBox(height: height < 46 ? 2 : 4),
            Text(
              item.label,
              maxLines: 1,
              overflow: TextOverflow.fade,
              softWrap: false,
              style: TextStyle(color: color, fontSize: 10.5, height: 1.0),
            ),
          ],
        ),
      ),
    );
  }
}

/// Slides a panel in from the right edge, next to the toolbar.
Future<void> showSidePanel(BuildContext context,
    {String title = '', required WidgetBuilder builder}) {
  return showGeneralDialog(
    context: context,
    barrierDismissible: true,
    barrierLabel: title,
    barrierColor: Colors.black38,
    transitionDuration: const Duration(milliseconds: 220),
    pageBuilder: (context, _, __) {
      final size = MediaQuery.of(context).size;
      final theme = Theme.of(context);
      return Align(
        alignment: Alignment.centerRight,
        child: Material(
          color: theme.dialogBackgroundColor,
          elevation: 12,
          borderRadius: const BorderRadius.horizontal(left: Radius.circular(16)),
          clipBehavior: Clip.antiAlias,
          child: SizedBox(
            width: math.min(360.0, size.width * 0.86),
            height: size.height,
            // The panel hugs the right edge, so a cutout on the left must not
            // indent its list tiles.
            child: MediaQuery.removePadding(
              context: context,
              removeLeft: true,
              child: SafeArea(
                left: false,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 6, 4, 0),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(title,
                                style: theme.textTheme.titleMedium
                                    ?.copyWith(fontWeight: FontWeight.w600)),
                          ),
                          IconButton(
                            tooltip: translate('Close'),
                            icon: const Icon(Icons.close),
                            onPressed: () => Navigator.of(context).pop(),
                          ),
                        ],
                      ),
                    ),
                    Expanded(child: builder(context)),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    },
    transitionBuilder: (context, animation, _, child) => SlideTransition(
      position: Tween(begin: const Offset(1, 0), end: Offset.zero).animate(
          CurvedAnimation(parent: animation, curve: Curves.easeOutCubic)),
      child: child,
    ),
  );
}

/// Lists menus in groups, as the bottom bar's popup menus did. The panel
/// closes before a menu runs, so the dialogs it opens are not under it.
Future<void> showMenuPanel(
    BuildContext context, String title, List<List<TTextMenu>> groups) {
  final nonEmpty = groups.where((e) => e.isNotEmpty).toList();
  return showSidePanel(context,
      title: title,
      builder: (context) => ListView(
            children: [
              for (var i = 0; i < nonEmpty.length; i++) ...[
                if (i > 0) const Divider(),
                for (final menu in nonEmpty[i])
                  ListTile(
                    title: menu.getChild(),
                    onTap: () {
                      Navigator.of(context).pop();
                      menu.onPressed?.call();
                    },
                  ),
              ],
            ],
          ));
}

/// Text chat and voice call, as the bottom bar's chat menu.
Future<void> showChatPanel(BuildContext context, FFI ffi,
    {required VoidCallback onTextChat}) {
  final isInVoice = [
    VoiceCallStatus.waitingForResponse,
    VoiceCallStatus.connected
  ].contains(ffi.chatModel.voiceCallStatus.value);
  if (!isInVoice &&
      bind.mainGetBuildinOption(key: kOptionHideToolbarVoiceCall) == 'Y') {
    onTextChat();
    return Future.value();
  }
  return showMenuPanel(context, translate('Chat'), [
    [
      TTextMenu(child: Text(translate('Text chat')), onPressed: onTextChat),
      isInVoice
          ? TTextMenu(
              child: Text(translate('End voice call'),
                  style: const TextStyle(color: Colors.redAccent)),
              onPressed: () =>
                  bind.sessionCloseVoiceCall(sessionId: ffi.sessionId))
          : TTextMenu(
              child: Text(translate('Voice call')),
              onPressed: () =>
                  bind.sessionRequestVoiceCall(sessionId: ffi.sessionId)),
    ]
  ]);
}

/// Touch or mouse mode and the gestures of each, as the bottom bar's
/// gesture help.
Future<void> showGesturePanel(BuildContext context, FFI ffi) {
  return showSidePanel(context,
      builder: (context) => LayoutBuilder(
            // GestureHelp lays out its cards for the screen width; give it
            // the panel's.
            builder: (context, constraints) => MediaQuery(
              data: MediaQuery.of(context).copyWith(
                  size: Size(constraints.maxWidth, constraints.maxHeight)),
              child: SingleChildScrollView(
                child: GestureHelp(
                  touchMode: ffi.ffiModel.touchMode,
                  onTouchModeChange: (t) {
                    ffi.ffiModel.toggleTouchMode();
                    final v = ffi.ffiModel.touchMode ? 'Y' : 'N';
                    bind.mainSetLocalOption(key: kOptionTouchMode, value: v);
                  },
                  virtualMouseMode: ffi.ffiModel.virtualMouseMode,
                  inputModel: ffi.inputModel,
                ),
              ),
            ),
          ));
}

/// Displays, the display shown on connect, remote display scale, view style
/// and image quality. [onMore] opens the full display settings dialog.
Future<void> showDisplayPanel(BuildContext context, FFI ffi, String id,
    {required VoidCallback onMore}) {
  return showSidePanel(context,
      title: translate('Display Settings'),
      builder: (context) => _DisplayPanel(ffi: ffi, id: id, onMore: onMore));
}

class _DisplayPanel extends StatefulWidget {
  final FFI ffi;
  final String id;
  final VoidCallback onMore;
  const _DisplayPanel(
      {Key? key, required this.ffi, required this.id, required this.onMore})
      : super(key: key);

  @override
  State<_DisplayPanel> createState() => _DisplayPanelState();
}

class _DisplayPanelState extends State<_DisplayPanel> {
  static const List<int> _percents = [100, 125, 150, 175, 200, 225, 250, 300];

  FFI get ffi => widget.ffi;
  PeerInfo get pi => ffi.ffiModel.pi;

  List<TRadioMenu<String>> _viewStyles = [];
  List<TRadioMenu<String>> _qualities = [];
  List<TRadioMenu<String>> _fpsList = [];
  String _viewStyle = '';
  String _quality = '';
  String _fps = '';
  late String _openOnConnect;
  late int _scale;
  String? _expanded;

  @override
  void initState() {
    super.initState();
    final mode =
        bind.mainGetPeerOptionSync(id: ffi.id, key: kOptionDefaultDisplay);
    _openOnConnect = mode == 'last' ? '' : mode;
    _scale = ffi.ffiModel.rememberedDisplayScales(ffi.id)[pi.currentDisplay] ??
        0;
    _load();
    if (_canPullWindows) requestPeerWindows(ffi);
    if (supportsSpeakerVolume(ffi)) requestSpeakerVolume(ffi);
  }

  Future<void> _load() async {
    final viewStyles = await toolbarViewStyle(context, widget.id, ffi);
    final qualities = await toolbarImageQuality(context, widget.id, ffi);
    final fpsList = await toolbarFps(context, widget.id, ffi);
    if (!mounted) return;
    setState(() {
      _viewStyles = viewStyles;
      _qualities = qualities;
      _fpsList = fpsList;
      _fps = fpsList.isNotEmpty ? fpsList[0].groupValue : '';
      _viewStyle = viewStyles.isNotEmpty ? viewStyles[0].groupValue : '';
      _quality = qualities.isNotEmpty ? qualities[0].groupValue : '';
    });
  }

  bool get _canSwitchDisplay {
    final privacyModeState = PrivacyModeState.find(widget.id);
    return pi.displays.length > 1 &&
        pi.currentDisplay != kAllDisplayValue &&
        (privacyModeState.value.isEmpty ||
            allowDisplaySwitchInPrivacyMode(pi, privacyModeState.value));
  }

  // The same conditions as the desktop toolbar's menu.
  bool get _canScaleDisplay =>
      !isWeb &&
      pi.platform == kPeerPlatformWindows &&
      pi.platformAdditions[kPlatformAdditionsSupportDisplayScale] == true &&
      ffi.ffiModel.keyboard &&
      pi.currentDisplay != kAllDisplayValue;

  bool get _canPullWindows =>
      supportsWindowPull(ffi) &&
      pi.displays.length > 1 &&
      pi.currentDisplay != kAllDisplayValue;

  void _close() => Navigator.of(context).pop();

  void _switchDisplay(int i) {
    _close();
    if (i != pi.currentDisplay) openMonitorInTheSameTab(i, ffi, pi);
  }

  void _setOpenOnConnect(String? v) {
    if (v == null) return;
    if (v == '') {
      bind.sessionPeerOption(
          sessionId: ffi.sessionId,
          name: kOptionLastDisplay,
          value: '${pi.currentDisplay}');
    }
    bind.sessionPeerOption(
        sessionId: ffi.sessionId, name: kOptionDefaultDisplay, value: v);
    setState(() => _openOnConnect = v);
  }

  void _setScale(int? percent) {
    if (percent == null) return;
    final display = pi.currentDisplay;
    ffi.ffiModel.rememberDisplayScale(ffi.id, display, percent);
    bind.sessionChangeDisplayScale(
        sessionId: ffi.sessionId, display: display, percent: percent);
    setState(() => _scale = percent);
  }

  String _openOnConnectLabel(String v) {
    if (v == '') return translate('Last used display');
    if (v == 'primary') return translate('Primary display');
    final i = int.tryParse(v);
    return i == null ? v : '${translate('Monitor')} ${i + 1}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hintStyle = theme.textTheme.bodySmall?.copyWith(
        color: theme.hintColor, fontSize: 12.5, fontWeight: FontWeight.w500);
    Widget label(String text) => Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
          child: Text(text, style: hintStyle),
        );
    Widget chips(List<TRadioMenu<String>> items, String groupValue,
            void Function(TRadioMenu<String>) onSelected) =>
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Wrap(
            spacing: 8,
            runSpacing: 4,
            children: items.map((e) {
              final selected = e.value == groupValue;
              return ChoiceChip(
                label: e.child,
                selected: selected,
                showCheckmark: false,
                selectedColor: MyTheme.accent.withOpacity(0.14),
                side: BorderSide(
                    color: selected
                        ? MyTheme.accent
                        : theme.dividerColor.withOpacity(0.4)),
                labelStyle: TextStyle(
                    color: selected ? MyTheme.accent : null,
                    fontWeight: selected ? FontWeight.w600 : null),
                onSelected: e.onChanged == null ? null : (_) => onSelected(e),
              );
            }).toList(),
          ),
        );

    final count = pi.displays.length;
    return ListView(
      padding: const EdgeInsets.only(bottom: 16),
      children: [
        if (_canSwitchDisplay) ...[
          label(translate('Switch display')),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: LayoutBuilder(
              builder: (context, constraints) => _DisplayMap(
                ffi: ffi,
                maxWidth: constraints.maxWidth,
                onSelect: _switchDisplay,
              ),
            ),
          ),
          const SizedBox(height: 8),
        ],
        if (count > 1)
          _expandable(
            key: 'open',
            title: translate('Open on connect'),
            value: _openOnConnectLabel(_openOnConnect),
            children: [
              for (final v in [
                '',
                'primary',
                for (var i = 0; i < count; i++) '$i',
              ])
                RadioListTile<String>(
                  dense: true,
                  value: v,
                  groupValue: _openOnConnect,
                  onChanged: _setOpenOnConnect,
                  title: Text(_openOnConnectLabel(v)),
                ),
            ],
          ),
        if (_canPullWindows)
          ValueListenableBuilder<List<PeerWindowInfo>?>(
            valueListenable: peerExtras(ffi).windows,
            builder: (context, windows, _) {
              final others = (windows ?? [])
                  .where((w) => w.display >= 0 && w.display != pi.currentDisplay)
                  .toList();
              return _expandable(
                key: 'windows',
                title: translate('Windows on other displays'),
                value: windows == null ? '' : '${others.length}',
                children: [
                  if (windows != null && others.isEmpty)
                    ListTile(
                        dense: true,
                        title: Text(translate('No windows on other displays'))),
                  for (final w in others)
                    ListTile(
                      dense: true,
                      title: Text(w.title,
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text('${translate('Monitor')} ${w.display + 1}'),
                      trailing: const Icon(Icons.move_down),
                      onTap: () {
                        moveWindowToDisplay(ffi, w, pi.currentDisplay);
                        _close();
                      },
                    ),
                ],
              );
            },
          ),
        if (_canScaleDisplay)
          _expandable(
            key: 'scale',
            title: translate('Remote display scale'),
            value: _scale == 0 ? translate('Original scale') : '$_scale%',
            children: [
              for (final p in [0, ..._percents])
                RadioListTile<int>(
                  dense: true,
                  value: p,
                  groupValue: _scale,
                  onChanged: _setScale,
                  title: Text(p == 0 ? translate('Original scale') : '$p%'),
                ),
            ],
          ),
        if (_viewStyles.isNotEmpty) ...[
          label(translate('Display')),
          chips(_viewStyles, _viewStyle, (e) {
            e.onChanged?.call(e.value);
            setState(() => _viewStyle = e.value);
          }),
          if (_viewStyle == kRemoteViewStyleCustom)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: MobileCustomScaleControls(ffi: ffi),
            ),
        ],
        if (_qualities.isNotEmpty) ...[
          label(translate('Image Quality')),
          chips(_qualities, _quality, (e) {
            // Custom quality opens a dialog, which must not be under the panel.
            if (e.value == kRemoteImageQualityCustom) _close();
            e.onChanged?.call(e.value);
            if (mounted) setState(() => _quality = e.value);
          }),
        ],
        if (_fpsList.isNotEmpty) ...[
          label(translate('FPS')),
          chips(_fpsList, _fps, (e) {
            e.onChanged?.call(e.value);
            setState(() => _fps = e.value);
          }),
        ],
        if (supportsSpeakerVolume(ffi)) ...[
          label(translate('Remote speakers')),
          ValueListenableBuilder<SpeakerState?>(
            valueListenable: peerExtras(ffi).speaker,
            builder: (context, s, _) => s == null
                ? const SizedBox(height: 48)
                : s.volume < 0
                    ? ListTile(
                        dense: true,
                        title: Text(translate('No speakers found')))
                    : Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Row(
                      children: [
                        IconButton(
                          tooltip: translate('Mute'),
                          icon: Icon(
                              s.muted ? Icons.volume_off : Icons.volume_up),
                          onPressed: () =>
                              setSpeakerVolume(ffi, s.volume, !s.muted),
                        ),
                        Expanded(
                          child: Slider(
                            value: s.volume.toDouble().clamp(0, 100),
                            max: 100,
                            divisions: 20,
                            onChanged: (v) => peerExtras(ffi).speaker.value =
                                SpeakerState(v.round(), s.muted),
                            onChangeEnd: (v) =>
                                setSpeakerVolume(ffi, v.round(), s.muted),
                          ),
                        ),
                        SizedBox(width: 36, child: Text('${s.volume}')),
                      ],
                    ),
                  ),
          ),
        ],
        const SizedBox(height: 8),
        const Divider(),
        ListTile(
          title: Text(translate('More')),
          trailing: const Icon(Icons.chevron_right),
          onTap: () {
            _close();
            widget.onMore();
          },
        ),
      ],
    );
  }

  Widget _expandable(
      {required String key,
      required String title,
      required String value,
      required List<Widget> children}) {
    final open = _expanded == key;
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ListTile(
          title: Text(title),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(value, style: TextStyle(color: theme.hintColor)),
              Icon(open ? Icons.expand_less : Icons.expand_more,
                  color: theme.hintColor),
            ],
          ),
          onTap: () => setState(() => _expanded = open ? null : key),
        ),
        if (open) ...children,
      ],
    );
  }
}

/// The peer's displays drawn at their real positions; a tap switches to one.
class _DisplayMap extends StatelessWidget {
  final FFI ffi;
  final double maxWidth;
  final void Function(int) onSelect;
  const _DisplayMap(
      {Key? key,
      required this.ffi,
      required this.maxWidth,
      required this.onSelect})
      : super(key: key);

  static const double maxHeight = 130;

  @override
  Widget build(BuildContext context) {
    final pi = ffi.ffiModel.pi;
    final rect = ffi.ffiModel.globalDisplaysRect();
    if (rect == null || rect.width <= 0 || rect.height <= 0) {
      return const SizedBox.shrink();
    }
    final scale = math.min(maxWidth / rect.width, maxHeight / rect.height);
    final current = pi.currentDisplay;
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final tiles = <Widget>[];
    for (var i = 0; i < pi.displays.length; i++) {
      final d = pi.displays[i];
      final w = (d.width.toDouble() ~/ d.scale) * scale;
      final h = (d.height.toDouble() ~/ d.scale) * scale;
      final selected = current == i;
      final textColor = selected ? Colors.white : onSurface;
      final numberSize = (math.min(w, h) * 0.32).clamp(11.0, 22.0);
      tiles.add(Positioned(
        left: (d.x - rect.left) * scale,
        top: (d.y - rect.top) * scale,
        width: w,
        height: h,
        child: Padding(
          padding: const EdgeInsets.all(2),
          child: Material(
            color: selected
                ? MyTheme.accent.withOpacity(0.85)
                : onSurface.withOpacity(0.06),
            shape: RoundedRectangleBorder(
              side: BorderSide(
                  color: selected
                      ? MyTheme.accent
                      : onSurface.withOpacity(0.3),
                  width: 1.5),
              borderRadius: BorderRadius.circular(5),
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(5),
              onTap: () => onSelect(i),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('${i + 1}',
                        style: TextStyle(
                            color: textColor,
                            fontSize: numberSize,
                            fontWeight: FontWeight.bold,
                            height: 1.0)),
                    if (h >= 46 && w >= 74) ...[
                      const SizedBox(height: 3),
                      Text('${d.width}×${d.height}',
                          maxLines: 1,
                          softWrap: false,
                          style: TextStyle(
                              color: textColor.withOpacity(0.8),
                              fontSize: 10,
                              height: 1.0)),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ));
    }
    return Center(
      child: SizedBox(
        width: rect.width * scale,
        height: rect.height * scale,
        child: Stack(children: tiles),
      ),
    );
  }
}

/// The route and latency of the connection, at the top of the toolbar.
class ConnectionStatusButton extends StatelessWidget {
  final FFI ffi;
  final VoidCallback onTap;
  const ConnectionStatusButton(
      {Key? key, required this.ffi, required this.onTap})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    final model = ffi.qualityMonitorModel;
    return AnimatedBuilder(
      animation: Listenable.merge([model, ffi.ffiModel]),
      builder: (context, _) {
        final delay = int.tryParse(model.data.delay ?? '');
        final color = delay == null
            ? _BarStyle.muted
            : delay <= 100
                ? _BarStyle.good
                : delay <= 250
                    ? _BarStyle.fair
                    : _BarStyle.danger;
        return InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          child: SizedBox(
            width: 60,
            height: 44,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Container(
                      width: 6,
                      height: 6,
                      decoration:
                          BoxDecoration(color: color, shape: BoxShape.circle),
                    ),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        routeLabel(ffi) ?? '-',
                        maxLines: 1,
                        overflow: TextOverflow.fade,
                        softWrap: false,
                        style: const TextStyle(
                            color: _BarStyle.foreground,
                            fontSize: 10.5,
                            height: 1.0),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 5),
                Text(
                  '${delay ?? '-'} ms',
                  maxLines: 1,
                  softWrap: false,
                  style: const TextStyle(
                      color: _BarStyle.muted, fontSize: 10.5, height: 1.0),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// The connection's route, latency and frame rate, and the route to use.
Future<void> showConnectionPanel(BuildContext context, FFI ffi) {
  return showSidePanel(context,
      title: translate('Connection'),
      builder: (context) => _ConnectionPanel(ffi: ffi));
}

class _ConnectionPanel extends StatefulWidget {
  final FFI ffi;
  const _ConnectionPanel({Key? key, required this.ffi}) : super(key: key);

  @override
  State<_ConnectionPanel> createState() => _ConnectionPanelState();
}

class _ConnectionPanelState extends State<_ConnectionPanel> {
  List<TRadioMenu<String>> _route = [];

  @override
  void initState() {
    super.initState();
    toolbarRoute(widget.ffi).then((v) {
      if (mounted) setState(() => _route = v);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hintStyle = theme.textTheme.bodySmall?.copyWith(
        color: theme.hintColor, fontSize: 12.5, fontWeight: FontWeight.w500);
    final model = widget.ffi.qualityMonitorModel;
    return AnimatedBuilder(
      animation: Listenable.merge([model, widget.ffi.ffiModel]),
      builder: (context, _) {
        final data = model.data;
        final codec = [data.codecFormat, data.chroma]
            .where((e) => e != null && e.isNotEmpty && e != '-')
            .join(' ');
        Widget row(String title, String? value) => ListTile(
              dense: true,
              title: Text(title),
              trailing: Text(value == null || value.isEmpty ? '-' : value,
                  style: theme.textTheme.bodyMedium),
            );
        final groupValue = _route.isEmpty ? '' : _route.first.groupValue;
        return ListView(
          padding: const EdgeInsets.only(bottom: 16),
          children: [
            row(translate('Connection'), routeLabel(widget.ffi)),
            row(translate('Latency'),
                data.delay == null ? null : '${data.delay} ms'),
            row(translate('FPS'), data.fps),
            row(translate('Speed'), data.speed),
            row(translate('Codec'), codec),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
              child: Text(translate('Route'), style: hintStyle),
            ),
            for (final e in _route)
              RadioListTile<String>(
                dense: true,
                value: e.value,
                groupValue: groupValue,
                title: e.child,
                onChanged: e.onChanged == null
                    ? null
                    : (v) {
                        Navigator.of(context).pop();
                        e.onChanged!(v);
                      },
              ),
          ],
        );
      },
    );
  }
}
