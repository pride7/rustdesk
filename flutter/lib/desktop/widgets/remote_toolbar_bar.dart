part of 'remote_toolbar.dart';

// Look of the session toolbar: a dark bar of labelled buttons that reads the
// same over any remote wallpaper, whatever the local light/dark theme is.
class _BarStyle {
  static const Color background = Color(0xF2181B21);
  static const Color border = Color(0x24FFFFFF);
  static const Color foreground = Color(0xFFE6E8EB);
  static const Color muted = Color(0xFF9BA2AD);
  static const Color hover = Color(0x1AFFFFFF);
  static const Color track = Color(0x12FFFFFF);
  static const Color danger = Color(0xFFFF6B6B);
  static const Color accent = MyTheme.accent;
  static const Color good = Color(0xFF2FBF71);
  static const Color fair = Color(0xFFF5A524);

  static const double radius = 12;
  static const double buttonHeight = 46;
  static const double buttonMinWidth = 48;
  static const double iconSize = 20;
  static const double labelSize = 11;
  static const double dividerLength = 28;

  static const ButtonStyle buttonStyle = ButtonStyle(
    backgroundColor: MaterialStatePropertyAll(Colors.transparent),
    overlayColor: MaterialStatePropertyAll(Colors.transparent),
    padding: MaterialStatePropertyAll(EdgeInsets.zero),
    minimumSize: MaterialStatePropertyAll(Size.zero),
  );

  static const Color menuBackground = Color(0xFF23272E);
  static const Color menuBorder = Color(0x1FFFFFFF);
  static const Color menuDivider = Color(0x17FFFFFF);
  static const Color menuHover = Color(0x14FFFFFF);
  static const Color menuPressed = Color(0x24FFFFFF);

  static const MenuStyle menuStyle = MenuStyle(
    backgroundColor: MaterialStatePropertyAll(menuBackground),
    surfaceTintColor: MaterialStatePropertyAll(Colors.transparent),
    shadowColor: MaterialStatePropertyAll(Colors.black54),
    elevation: MaterialStatePropertyAll(8),
    side: MaterialStatePropertyAll(BorderSide(color: menuBorder)),
    shape: MaterialStatePropertyAll(RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(10)))),
    padding: MaterialStatePropertyAll(EdgeInsets.all(6)),
  );

  static Color _dimmedIf(Set<MaterialState> states, Color color) =>
      states.contains(MaterialState.disabled) ? color.withOpacity(0.4) : color;

  static final ButtonStyle menuItemStyle = ButtonStyle(
    minimumSize: const MaterialStatePropertyAll(Size(64, 34)),
    padding: const MaterialStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 10)),
    textStyle: const MaterialStatePropertyAll(
        TextStyle(fontSize: 13.5, fontWeight: FontWeight.normal)),
    backgroundColor: const MaterialStatePropertyAll(Colors.transparent),
    foregroundColor:
        MaterialStateProperty.resolveWith((s) => _dimmedIf(s, foreground)),
    iconColor: MaterialStateProperty.resolveWith((s) => _dimmedIf(s, muted)),
    overlayColor: MaterialStateProperty.resolveWith((s) {
      if (s.contains(MaterialState.pressed)) return menuPressed;
      if (s.contains(MaterialState.hovered) ||
          s.contains(MaterialState.focused)) {
        return menuHover;
      }
      return null;
    }),
    shape: const MaterialStatePropertyAll(RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(6)))),
  );

  // The bar and the menus it opens use the app's dark theme whatever the
  // local theme is, so they read the same over any remote screen.
  static ThemeData theme() {
    final base = MyTheme.darkTheme;
    return base.copyWith(
      colorScheme: base.colorScheme.copyWith(primary: accent),
      menuTheme: const MenuThemeData(style: menuStyle),
      menuButtonTheme: MenuButtonThemeData(style: menuItemStyle),
      menuBarTheme: const MenuBarThemeData(
        style: MenuStyle(
          padding: MaterialStatePropertyAll(EdgeInsets.zero),
          elevation: MaterialStatePropertyAll(0),
          shape: MaterialStatePropertyAll(BeveledRectangleBorder()),
          backgroundColor: MaterialStatePropertyAll(Colors.transparent),
        ),
      ),
      dividerTheme: DividerThemeData(
        space: _ToolbarTheme.dividerSpaceToAction,
        thickness: 1,
        color: menuDivider,
      ),
      radioTheme: RadioThemeData(
        fillColor: MaterialStateProperty.resolveWith((s) => _dimmedIf(
            s, s.contains(MaterialState.selected) ? accent : muted)),
        overlayColor: const MaterialStatePropertyAll(Colors.transparent),
      ),
      checkboxTheme: CheckboxThemeData(
        fillColor: MaterialStateProperty.resolveWith((s) =>
            s.contains(MaterialState.selected)
                ? _dimmedIf(s, accent)
                : Colors.transparent),
        checkColor: MaterialStateProperty.resolveWith(
            (s) => _dimmedIf(s, Colors.white)),
        side: MaterialStateBorderSide.resolveWith((s) => BorderSide(
            color: _dimmedIf(
                s, s.contains(MaterialState.selected) ? accent : muted),
            width: 1.5)),
        shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(3))),
        overlayColor: const MaterialStatePropertyAll(Colors.transparent),
      ),
    );
  }

  // Callers still pass the colors of the old filled buttons; map them to a
  // foreground color on the dark bar.
  static Color foregroundFor(Color stateColor) {
    if (stateColor == _ToolbarTheme.redColor ||
        stateColor == _ToolbarTheme.hoverRedColor) {
      return danger;
    }
    if (stateColor == _ToolbarTheme.inactiveColor ||
        stateColor == _ToolbarTheme.hoverInactiveColor) {
      return muted;
    }
    return foreground;
  }
}

// Whether the bar's buttons show their text labels. They are dropped when the
// labelled bar would not fit in the window; the tooltips stay.
class _BarLabels extends InheritedWidget {
  final bool show;
  const _BarLabels({Key? key, required this.show, required Widget child})
      : super(key: key, child: child);

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_BarLabels>()?.show ?? true;

  @override
  bool updateShouldNotify(_BarLabels oldWidget) => show != oldWidget.show;
}

BorderRadius _barBorderRadius(_ToolbarEdge edge) {
  const r = Radius.circular(_BarStyle.radius);
  switch (edge) {
    case _ToolbarEdge.top:
      return const BorderRadius.vertical(bottom: r);
    case _ToolbarEdge.bottom:
      return const BorderRadius.vertical(top: r);
    case _ToolbarEdge.left:
      return const BorderRadius.horizontal(right: r);
    case _ToolbarEdge.right:
      return const BorderRadius.horizontal(left: r);
  }
}

Widget _barButtonFace({
  required Widget icon,
  required String? label,
  required Color color,
  required bool hover,
}) {
  return Material(
    type: MaterialType.transparency,
    child: Ink(
      decoration: BoxDecoration(
        color: hover ? _BarStyle.hover : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: label == null
              ? _ToolbarTheme.buttonSize
              : _BarStyle.buttonMinWidth,
          minHeight: _BarStyle.buttonHeight,
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: label == null ? 0 : 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              icon,
              if (label != null) ...[
                const SizedBox(height: 3),
                Text(
                  label,
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                    color: color,
                    fontSize: _BarStyle.labelSize,
                    height: 1.0,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}

class _BarDivider extends StatelessWidget {
  final bool isHorizontal;
  const _BarDivider({Key? key, required this.isHorizontal}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Container(
      width: isHorizontal ? 1 : _BarStyle.dividerLength,
      height: isHorizontal ? _BarStyle.dividerLength : 1,
      margin: isHorizontal
          ? const EdgeInsets.symmetric(horizontal: 6)
          : const EdgeInsets.symmetric(vertical: 6),
      color: _BarStyle.border,
    );
  }
}

class _QualityStatusChip extends StatefulWidget {
  final FFI ffi;
  final bool isHorizontal;
  const _QualityStatusChip(
      {Key? key, required this.ffi, required this.isHorizontal})
      : super(key: key);

  @override
  State<_QualityStatusChip> createState() => _QualityStatusChipState();
}

class _QualityStatusChipState extends State<_QualityStatusChip> {
  bool hover = false;

  Future<void> _toggleQualityMonitor() async {
    const option = 'show-quality-monitor';
    final sessionId = widget.ffi.sessionId;
    await bind.sessionToggleOption(sessionId: sessionId, value: option);
    widget.ffi.qualityMonitorModel.checkShowQualityMonitor(sessionId);
  }

  @override
  Widget build(BuildContext context) {
    final model = widget.ffi.qualityMonitorModel;
    final ffi = widget.ffi;
    final face = AnimatedBuilder(
      animation: Listenable.merge([model, ffi.ffiModel]),
      builder: (context, _) {
        final data = model.data;
        final delay = int.tryParse(data.delay ?? '');
        final dotColor = delay == null
            ? _BarStyle.muted
            : delay <= 100
                ? _BarStyle.good
                : delay <= 250
                    ? _BarStyle.fair
                    : _BarStyle.danger;
        final codec = [data.codecFormat, data.chroma]
            .where((e) => e != null && e.isNotEmpty && e != '-')
            .join(' ');
        final tooltip = [
          '${translate('Speed')}: ${data.speed ?? '-'}',
          '${translate('Bitrate')}: ${data.targetBitrate ?? '-'}kb',
          '${translate('Codec')}: ${codec.isEmpty ? '-' : codec}',
        ].join('\n');
        final route = routeLabel(ffi);
        final routeText = route == null
            ? null
            : Text(
                route,
                maxLines: 1,
                softWrap: false,
                style: const TextStyle(
                  color: _BarStyle.foreground,
                  fontSize: 11.5,
                  height: 1.0,
                ),
              );
        final dot = Container(
          width: 7,
          height: 7,
          decoration: BoxDecoration(color: dotColor, shape: BoxShape.circle),
        );
        final delayText = Text(
          '${delay ?? '-'} ms',
          maxLines: 1,
          softWrap: false,
          style: const TextStyle(
            color: _BarStyle.foreground,
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            height: 1.0,
          ),
        );
        final fpsText = Text(
          '${data.fps ?? '-'} fps',
          maxLines: 1,
          softWrap: false,
          style: const TextStyle(
            color: _BarStyle.muted,
            fontSize: 11.5,
            height: 1.0,
          ),
        );
        final content = widget.isHorizontal
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  dot,
                  const SizedBox(width: 6),
                  if (routeText != null) ...[
                    routeText,
                    const SizedBox(width: 6),
                  ],
                  delayText,
                  const SizedBox(width: 6),
                  fpsText,
                ],
              )
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  dot,
                  const SizedBox(height: 5),
                  if (routeText != null) ...[
                    routeText,
                    const SizedBox(height: 4),
                  ],
                  delayText,
                  const SizedBox(height: 4),
                  fpsText,
                ],
              );
        return Tooltip(
          message: tooltip,
          child: Container(
            padding: widget.isHorizontal
                ? const EdgeInsets.symmetric(horizontal: 10, vertical: 9)
                : const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
            decoration: BoxDecoration(
              color: hover ? _BarStyle.hover : _BarStyle.track,
              borderRadius: BorderRadius.circular(8),
            ),
            child: content,
          ),
        );
      },
    );
    final menuChildren = <Widget>[
      Padding(
        padding: const EdgeInsets.fromLTRB(10, 4, 10, 2),
        child: Text(translate('Route'),
            style: const TextStyle(color: _BarStyle.muted, fontSize: 12)),
      ),
      futureBuilder(
          future: toolbarRoute(ffi),
          hasData: (data) => Column(
              children: (data as List<TRadioMenu<String>>)
                  .map((e) => RdoMenuButton<String>(
                      value: e.value,
                      groupValue: e.groupValue,
                      onChanged: e.onChanged,
                      child: e.child,
                      ffi: ffi))
                  .toList())),
      const Divider(),
      AnimatedBuilder(
          animation: model,
          builder: (context, _) => CkbMenuButton(
              value: model.show,
              onChanged: (_) => _toggleQualityMonitor(),
              child: Text(translate('Show quality monitor')),
              ffi: ffi)),
    ];
    return MenuBar(children: [
      SubmenuButton(
        menuStyle: _ToolbarTheme.defaultMenuStyle(context),
        style: _BarStyle.buttonStyle,
        onHover: (value) => setState(() => hover = value),
        menuChildren: menuChildren
            .map((e) => _buildPointerTrackWidget(e, ffi))
            .toList(),
        child: face,
      ).marginSymmetric(horizontal: 2, vertical: 3),
    ]);
  }
}

class _MonitorSegment extends StatelessWidget {
  final String id;
  final FFI ffi;
  final bool isHorizontal;
  const _MonitorSegment({
    Key? key,
    required this.id,
    required this.ffi,
    required this.isHorizontal,
  }) : super(key: key);

  PeerInfo get pi => ffi.ffiModel.pi;
  bool get supportIndividualWindows => !isWeb && pi.isSupportMultiDisplay;
  Axis get axis => isHorizontal ? Axis.horizontal : Axis.vertical;

  void _select(int i, {required bool fromMenu}) {
    if (fromMenu) {
      _menuDismissCallback(ffi);
    }
    if (CurrentDisplayState.find(id).value == i) return;
    final asIndividualWindows = pi.isSupportMultiDisplay &&
        bind.sessionGetDisplaysAsIndividualWindows(sessionId: ffi.sessionId) ==
            'Y';
    if (asIndividualWindows) {
      openMonitorInNewTabOrWindow(i, ffi.id, pi);
    } else {
      openMonitorInTheSameTab(i, ffi, pi, updateCursorPos: fromMenu);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      // Rebuild when the peer's displays change.
      pi.displaysCount.value;
      final current = CurrentDisplayState.find(id).value;
      final count = pi.displays.length;
      final chips = <Widget>[
        for (var i = 0; i < count; i++) _chip(i, current),
        if (supportIndividualWindows && count > 1)
          _chip(kAllDisplayValue, current),
        _layoutMenu(context),
      ];
      return Flex(
        direction: axis,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              color: _BarStyle.track,
              borderRadius: BorderRadius.circular(9),
            ),
            child: Flex(
              direction: axis,
              mainAxisSize: MainAxisSize.min,
              children: chips,
            ),
          ),
          _BarDivider(isHorizontal: isHorizontal),
        ],
      );
    });
  }

  Widget _chip(int i, int current) {
    final isAll = i == kAllDisplayValue;
    final selected = i == current;
    final color = selected ? Colors.white : _BarStyle.foreground;
    final Widget icon = isAll
        ? _AllMonitorsIcon(color: color)
        : Icon(Icons.desktop_windows_outlined, size: 15, color: color);
    return Tooltip(
      message: isAll
          ? translate('All monitors')
          : '${translate('Monitor')} ${i + 1}',
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          canRequestFocus: false,
          borderRadius: BorderRadius.circular(7),
          hoverColor: _BarStyle.hover,
          onTap: () => _select(i, fromMenu: false),
          child: Container(
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: 9),
            decoration: selected
                ? BoxDecoration(
                    color: _BarStyle.accent,
                    borderRadius: BorderRadius.circular(7),
                  )
                : null,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                icon,
                if (!isAll) ...[
                  const SizedBox(width: 5),
                  Text(
                    '${i + 1}',
                    style: TextStyle(
                      color: color,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      height: 1.0,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _layoutMenu(BuildContext context) {
    return MenuBar(children: [
      SubmenuButton(
        style: _BarStyle.buttonStyle,
        menuStyle: _ToolbarTheme.defaultMenuStyle(context),
        // The arrow is shorter than the bar; open the panel below the bar
        // rather than over its lower edge.
        alignmentOffset: isHorizontal ? const Offset(0, 14) : Offset.zero,
        menuChildren: [_buildPointerTrackWidget(_layoutPanel(context), ffi)],
        child: Tooltip(
          message: translate('Select Monitor'),
          child: SizedBox(
            width: isHorizontal ? 22 : 32,
            height: isHorizontal ? 32 : 22,
            child: Icon(
              isHorizontal ? Icons.expand_more : Icons.chevron_right,
              size: 18,
              color: _BarStyle.foreground,
            ),
          ),
        ),
      ),
    ]);
  }

  Widget _layoutPanel(BuildContext context) {
    final next = ShortcutDisplay.formatFor(kShortcutActionSwitchDisplayNext);
    final prev = ShortcutDisplay.formatFor(kShortcutActionSwitchDisplayPrev);
    final shortcut = [prev, next].whereType<String>().join(' / ');
    final hintStyle = Theme.of(context)
        .textTheme
        .bodySmall
        ?.copyWith(color: Theme.of(context).hintColor);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          child: Text(translate('Select Monitor'), style: hintStyle),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: _MonitorLayoutMap(
            id: id,
            ffi: ffi,
            onSelect: (i) => _select(i, fromMenu: true),
          ),
        ),
        const SizedBox(height: 8),
        const Divider(),
        _openOnConnectMenu(),
        if (supportsWindowPull(ffi) &&
            pi.displays.length > 1 &&
            CurrentDisplayState.find(id).value != kAllDisplayValue)
          _PullWindowMenu(
              ffi: ffi, current: CurrentDisplayState.find(id).value),
        if (supportIndividualWindows) ...[
          CkbMenuButton(
            value: bind.sessionGetDisplaysAsIndividualWindows(
                    sessionId: ffi.sessionId) ==
                'Y',
            onChanged: (value) async {
              if (value == null) return;
              await bind.sessionSetDisplaysAsIndividualWindows(
                  sessionId: ffi.sessionId, value: value ? 'Y' : 'N');
            },
            ffi: ffi,
            child: Text(translate('Show displays as individual windows')),
          ),
        ],
        if (shortcut.isNotEmpty) ...[
          const Divider(),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(translate('Switch display')),
                const SizedBox(width: 24),
                Text(shortcut, style: hintStyle),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _openOnConnectMenu() {
    final mode =
        bind.mainGetPeerOptionSync(id: ffi.id, key: kOptionDefaultDisplay);
    final value = mode == 'last' ? '' : mode;
    void onChanged(String? v) {
      if (v == null) return;
      if (v == '') {
        bind.sessionPeerOption(
            sessionId: ffi.sessionId,
            name: kOptionLastDisplay,
            value: '${CurrentDisplayState.find(id).value}');
      }
      bind.sessionPeerOption(
          sessionId: ffi.sessionId, name: kOptionDefaultDisplay, value: v);
    }

    Widget item(String v, String label) => RdoMenuButton<String>(
        value: v,
        groupValue: value,
        onChanged: onChanged,
        ffi: ffi,
        child: Text(label));
    final count = pi.displays.length;
    return _SubmenuButton(
      ffi: ffi,
      child: Text(translate('Open on connect')),
      menuChildren: [
        item('', translate('Last used display')),
        item('primary', translate('Primary display')),
        const Divider(),
        for (var i = 0; i < count; i++)
          item('$i', '${translate('Monitor')} ${i + 1}'),
        if (supportIndividualWindows && count > 1)
          item('$kAllDisplayValue', translate('All monitors')),
      ],
    );
  }
}

class _AllMonitorsIcon extends StatelessWidget {
  final Color color;
  const _AllMonitorsIcon({Key? key, required this.color}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final border = Border.all(color: color, width: 1.5);
    return SizedBox(
      width: 20,
      height: 15,
      child: Stack(
        children: [
          Positioned(
            left: 0,
            top: 0,
            width: 12,
            height: 9,
            child: Container(
              decoration: BoxDecoration(
                border: border,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          Positioned(
            left: 7,
            top: 5,
            width: 13,
            height: 10,
            child: Container(
              decoration: BoxDecoration(
                color: _BarStyle.background,
                border: border,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// The peer's monitors drawn at their real positions; a click switches to one.
class _MonitorLayoutMap extends StatelessWidget {
  final String id;
  final FFI ffi;
  final void Function(int) onSelect;
  const _MonitorLayoutMap({
    Key? key,
    required this.id,
    required this.ffi,
    required this.onSelect,
  }) : super(key: key);

  static const double maxWidth = 280;
  static const double maxHeight = 120;

  @override
  Widget build(BuildContext context) {
    final pi = ffi.ffiModel.pi;
    final rect = ffi.ffiModel.globalDisplaysRect();
    if (rect == null || rect.width <= 0 || rect.height <= 0) {
      return const SizedBox.shrink();
    }
    final sx = maxWidth / rect.width;
    final sy = maxHeight / rect.height;
    final scale = sx < sy ? sx : sy;
    final current = CurrentDisplayState.find(id).value;
    final colorScheme = Theme.of(context).colorScheme;
    final tiles = <Widget>[];
    for (var i = 0; i < pi.displays.length; i++) {
      final d = pi.displays[i];
      final w = (d.width.toDouble() ~/ d.scale) * scale;
      final h = (d.height.toDouble() ~/ d.scale) * scale;
      final selected = current == i || current == kAllDisplayValue;
      final shortSide = w < h ? w : h;
      final numberSize = (shortSide * 0.32).clamp(10.0, 20.0);
      final textColor = selected ? Colors.white : colorScheme.onSurface;
      tiles.add(Positioned(
        left: (d.x - rect.left) * scale,
        top: (d.y - rect.top) * scale,
        width: w,
        height: h,
        child: Padding(
          padding: const EdgeInsets.all(2),
          child: MenuItemButton(
            style: ButtonStyle(
              padding: const MaterialStatePropertyAll(EdgeInsets.zero),
              minimumSize: const MaterialStatePropertyAll(Size.zero),
              shape: MaterialStatePropertyAll(RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(4))),
            ),
            onPressed: () => onSelect(i),
            child: Container(
              decoration: BoxDecoration(
                color: selected
                    ? _BarStyle.accent.withOpacity(0.85)
                    : colorScheme.onSurface.withOpacity(0.06),
                border: Border.all(
                  color: selected
                      ? _BarStyle.accent
                      : colorScheme.onSurface.withOpacity(0.3),
                  width: 1.5,
                ),
                borderRadius: BorderRadius.circular(4),
              ),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '${i + 1}',
                      style: TextStyle(
                        color: textColor,
                        fontSize: numberSize,
                        fontWeight: FontWeight.bold,
                        height: 1.0,
                      ),
                    ),
                    if (h >= 44 && w >= 72) ...[
                      const SizedBox(height: 3),
                      Text(
                        '${d.width}×${d.height}',
                        maxLines: 1,
                        softWrap: false,
                        style: TextStyle(
                          color: textColor.withOpacity(0.8),
                          fontSize: 10,
                          height: 1.0,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ));
    }
    return SizedBox(
      width: rect.width * scale,
      height: rect.height * scale,
      child: Stack(children: tiles),
    );
  }
}

class _QualityMenu extends StatelessWidget {
  final String id;
  final FFI ffi;
  const _QualityMenu({Key? key, required this.id, required this.ffi})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    return _IconSubmenuButton(
      tooltip: 'Image Quality',
      label: translate('Image Quality'),
      iconData: Icons.hd_outlined,
      ffi: ffi,
      color: _ToolbarTheme.blueColor,
      hoverColor: _ToolbarTheme.hoverBlueColor,
      menuChildrenGetter: (_) => [
        futureBuilder(
            future: toolbarImageQuality(context, id, ffi),
            hasData: (data) {
              final v = data as List<TRadioMenu<String>>;
              return Column(
                  children: v
                      .map((e) => RdoMenuButton<String>(
                          value: e.value,
                          groupValue: e.groupValue,
                          onChanged: e.onChanged,
                          child: e.child,
                          ffi: ffi))
                      .toList());
            }),
        futureBuilder(
            future: toolbarFps(context, id, ffi),
            hasData: (data) {
              final v = data as List<TRadioMenu<String>>;
              if (v.isEmpty) return const Offstage();
              return Column(children: [
                const Divider(),
                ...v.map((e) => RdoMenuButton<String>(
                    value: e.value,
                    groupValue: e.groupValue,
                    onChanged: e.onChanged,
                    child: e.child,
                    ffi: ffi)),
              ]);
            }),
        futureBuilder(
            future: toolbarCodec(context, id, ffi),
            hasData: (data) {
              final v = data as List<TRadioMenu<String>>;
              if (v.isEmpty) return const Offstage();
              return Column(children: [
                const Divider(),
                _SubmenuButton(
                    ffi: ffi,
                    child: Text(translate('Codec')),
                    menuChildren: v
                        .map((e) => RdoMenuButton(
                            value: e.value,
                            groupValue: e.groupValue,
                            onChanged: e.onChanged,
                            child: e.child,
                            ffi: ffi))
                        .toList()),
              ]);
            }),
      ],
    );
  }
}

Widget _menuProgress() => const Padding(
      padding: EdgeInsets.all(12),
      child: SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(strokeWidth: 2)),
    );

// Not in upstream RustDesk. The windows on the peer's other displays; a click
// pulls one to the display shown.
class _PullWindowMenu extends StatelessWidget {
  final FFI ffi;
  final int current;
  const _PullWindowMenu({Key? key, required this.ffi, required this.current})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    final list = ValueListenableBuilder<List<PeerWindowInfo>?>(
      valueListenable: peerExtras(ffi).windows,
      builder: (context, windows, _) {
        if (windows == null) return _menuProgress();
        final others = windows
            .where((w) => w.display >= 0 && w.display != current)
            .toList();
        if (others.isEmpty) {
          return MenuButton(
              onPressed: null,
              ffi: ffi,
              child: Text(translate('No windows on other displays')));
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final w in others)
              MenuButton(
                onPressed: () => moveWindowToDisplay(ffi, w, current),
                ffi: ffi,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 360),
                  child: Text(
                    '${w.title}  ·  ${translate('Monitor')} ${w.display + 1}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
          ],
        );
      },
    );
    return SubmenuButton(
      menuStyle: _ToolbarTheme.defaultMenuStyle(context),
      onOpen: () => requestPeerWindows(ffi),
      menuChildren: [_buildPointerTrackWidget(list, ffi)],
      child: Text(translate('Windows on other displays')),
    );
  }
}

// Not in upstream RustDesk. The volume of the peer's speakers.
class _SpeakerVolumeMenu extends StatelessWidget {
  final FFI ffi;
  const _SpeakerVolumeMenu({Key? key, required this.ffi}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final speaker = peerExtras(ffi).speaker;
    final panel = ValueListenableBuilder<SpeakerState?>(
      valueListenable: speaker,
      builder: (context, s, _) {
        if (s == null) return _menuProgress();
        if (s.volume < 0) {
          return MenuButton(
              onPressed: null,
              ffi: ffi,
              child: Text(translate('No speakers found')));
        }
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: 260,
              child: Row(
                children: [
                  const SizedBox(width: 10),
                  Icon(s.muted ? Icons.volume_off : Icons.volume_up,
                      size: 18, color: _BarStyle.muted),
                  Expanded(
                    child: Slider(
                      value: s.volume.toDouble().clamp(0, 100),
                      max: 100,
                      divisions: 20,
                      onChanged: (v) =>
                          speaker.value = SpeakerState(v.round(), s.muted),
                      onChangeEnd: (v) =>
                          setSpeakerVolume(ffi, v.round(), s.muted),
                    ),
                  ),
                  SizedBox(
                    width: 34,
                    child: Text('${s.volume}',
                        style: const TextStyle(
                            color: _BarStyle.foreground, fontSize: 13)),
                  ),
                ],
              ),
            ),
            CkbMenuButton(
              value: s.muted,
              onChanged: (m) {
                if (m != null) setSpeakerVolume(ffi, s.volume, m);
              },
              ffi: ffi,
              child: Text(translate('Mute')),
            ),
          ],
        );
      },
    );
    return SubmenuButton(
      menuStyle: _ToolbarTheme.defaultMenuStyle(context),
      onOpen: () => requestSpeakerVolume(ffi),
      menuChildren: [_buildPointerTrackWidget(panel, ffi)],
      child: Text(translate('Remote speakers')),
    );
  }
}
