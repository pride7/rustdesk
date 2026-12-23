part of 'remote_toolbar.dart';

// Not in upstream RustDesk: the bar of an app window, see
// `app_window_model.dart`. It leaves out what acts on a whole desktop.
List<Widget> _appWindowToolbarItems(
    _RemoteToolbarState s, AppWindowModel model, bool isHorizontal) {
  final ffi = s.widget.ffi;
  final id = s.widget.id;
  return [
    _QualityStatusChip(ffi: ffi, isHorizontal: isHorizontal),
    _BarDivider(isHorizontal: isHorizontal),
    _AppMenu(ffi: ffi, model: model),
    if (model.supportsBackground)
      Obx(() {
        final on = model.background.isTrue;
        return _IconMenuButton(
          label: translate('Background mode'),
          icon: Icon(Icons.flip_to_back,
              size: _BarStyle.iconSize,
              color: on ? _BarStyle.accent : _BarStyle.foreground),
          tooltip: on ? 'app_background_on_tip' : 'app_background_off_tip',
          onPressed: () => model.setBackground(!on),
          color: _ToolbarTheme.blueColor,
          hoverColor: _ToolbarTheme.hoverBlueColor,
        );
      }),
    _QualityMenu(id: id, ffi: ffi),
    _KeyboardMenu(id: id, ffi: ffi),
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
      final text = fullscreen ? 'Exit Fullscreen' : 'Fullscreen';
      return _IconMenuButton(
        label: translate(text),
        iconData: fullscreen ? Icons.fullscreen_exit : Icons.fullscreen,
        tooltip: text,
        onPressed: () => s._setFullscreen(!fullscreen),
        color: _ToolbarTheme.blueColor,
        hoverColor: _ToolbarTheme.hoverBlueColor,
      );
    }),
    _BarDivider(isHorizontal: isHorizontal),
    _CloseMenu(id: id, ffi: ffi),
    _PinMenu(state: s.widget.state),
  ];
}

class _AppMenu extends StatelessWidget {
  final FFI ffi;
  final AppWindowModel model;
  const _AppMenu({Key? key, required this.ffi, required this.model})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    return _IconSubmenuButton(
      tooltip: 'App',
      label: translate('App'),
      iconData: Icons.apps,
      ffi: ffi,
      color: _ToolbarTheme.blueColor,
      hoverColor: _ToolbarTheme.hoverBlueColor,
      menuChildrenGetter: (_) {
        final app = model.current.value;
        return [
          MenuButton(
            ffi: ffi,
            onPressed: model.pick,
            child: Text(translate('Open another app...')),
          ),
          if (app != null)
            CkbMenuButton(
              value: isAppPinned(ffi.id, app),
              onChanged: (v) => setAppPinned(ffi.id, app, v == true),
              ffi: ffi,
              child: Text(translate('Pin to home')),
            ),
          Divider(),
          MenuButton(
            ffi: ffi,
            onPressed: () => model.openDesktop(context),
            child: Text(translate('Whole desktop')),
          ),
        ];
      },
    );
  }
}
