part of 'remote_toolbar.dart';

// Not in upstream RustDesk: the bar in app mode, see `app_mode.dart`. It keeps
// what a single program needs; "Whole desktop" brings the full bar back.
List<Widget> _appModeToolbarItems(_RemoteToolbarState s, bool isHorizontal) {
  final ffi = s.widget.ffi;
  final id = s.widget.id;
  return [
    _QualityStatusChip(ffi: ffi, isHorizontal: isHorizontal),
    _BarDivider(isHorizontal: isHorizontal),
    _AppMenu(ffi: ffi),
    if (ffi.connType == ConnType.defaultConn) _KeyboardMenu(id: id, ffi: ffi),
    _IconMenuButton(
      label: translate('Draft'),
      iconData: Icons.edit_note,
      tooltip: 'Draft',
      onPressed: () => showDesktopDraft(ffi),
      color: _ToolbarTheme.blueColor,
      hoverColor: _ToolbarTheme.hoverBlueColor,
    ),
    Obx(() {
      final fullscreen = stateGlobal.fullscreen.isTrue;
      return _IconMenuButton(
        label: translate(fullscreen ? 'Exit Fullscreen' : 'Fullscreen'),
        iconData: fullscreen ? Icons.fullscreen_exit : Icons.fullscreen,
        tooltip: fullscreen ? 'Exit Fullscreen' : 'Fullscreen',
        onPressed: () => s._setFullscreen(!fullscreen),
        color: _ToolbarTheme.blueColor,
        hoverColor: _ToolbarTheme.hoverBlueColor,
      );
    }),
    _IconMenuButton(
      label: translate('Whole desktop'),
      iconData: Icons.desktop_windows_outlined,
      tooltip: 'Whole desktop',
      onPressed: () => exitAppMode(ffi),
      color: _ToolbarTheme.blueColor,
      hoverColor: _ToolbarTheme.hoverBlueColor,
    ),
    _BarDivider(isHorizontal: isHorizontal),
    _CloseMenu(id: id, ffi: ffi),
    _PinMenu(state: s.widget.state),
  ];
}

class _AppMenu extends StatelessWidget {
  final FFI ffi;
  const _AppMenu({Key? key, required this.ffi}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final state = appModeOf(ffi);
    final current = state.current.value;
    return _IconSubmenuButton(
      tooltip: 'App',
      label: current?.name ?? '',
      iconData: Icons.apps,
      ffi: ffi,
      color: _ToolbarTheme.blueColor,
      hoverColor: _ToolbarTheme.hoverBlueColor,
      menuChildrenGetter: (_) {
        final others = (state.apps.value ?? [])
            .where((a) =>
                a.running &&
                a.path.toLowerCase() != current?.path.toLowerCase())
            .toList();
        return [
          if (current != null)
            CkbMenuButton(
              value: true,
              onChanged: null,
              ffi: ffi,
              child: Text(current.name),
            ),
          for (final a in others)
            MenuButton(
              ffi: ffi,
              onPressed: () => openApp(ffi, a),
              child: Text(a.title.isEmpty || a.title == a.name
                  ? a.name
                  : '${a.name} — ${a.title}'),
            ),
          MenuButton(
            ffi: ffi,
            onPressed: () => showAppPicker(ffi),
            child: Text(translate('Open another app...')),
          ),
          Divider(),
          CkbMenuButton(
            value: state.followSize.value,
            onChanged: (v) => setFollowWindowSize(ffi, v == true),
            ffi: ffi,
            child: Text(translate('Follow window size')),
          ),
          if (current != null)
            CkbMenuButton(
              value: isAppPinned(ffi.id, current.path),
              onChanged: (v) => setAppPinned(ffi, current, v == true),
              ffi: ffi,
              child: Text(translate('Pin to home')),
            ),
          Divider(),
          MenuButton(
            ffi: ffi,
            onPressed: () => exitAppMode(ffi),
            child: Text(translate('Whole desktop')),
          ),
        ];
      },
    );
  }
}
