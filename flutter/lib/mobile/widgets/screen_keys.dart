// Adapted from OpenRemote (GPL-3.0-only), Copyright (c) 2026 pepedd864
// https://github.com/pepedd864/open-remote
// (apps/openremote/lib/pages/phone_keys.dart)
//
// Not in upstream RustDesk. pride7's on-screen keys in a phone session: the
// controls over the remote picture, and the side panel that chooses them.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:get/get.dart';

import 'screen_keys_controller.dart';
import 'screen_keys_controls.dart';
import 'screen_keys_editor.dart';
import 'screen_keys_input.dart';
import 'screen_keys_layout.dart';
import 'side_toolbar.dart';

export 'screen_keys_controller.dart' show ScreenKeysController;

/// Lies over the remote picture. Without a layout to show it is empty, and
/// touches beside the controls go through to the picture.
class ScreenKeysLayer extends StatelessWidget {
  final ScreenKeysController controller;

  /// The soft keyboard leaves no room for the controls.
  final bool softKeyboardVisible;

  const ScreenKeysLayer(
      {Key? key, required this.controller, required this.softKeyboardVisible})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    final ffiModel = controller.ffi.ffiModel;
    return Positioned.fill(
      child: Obx(() {
        final hasPicture = ffiModel.waitForFirstImage.isFalse &&
            ffiModel.pi.displays.isNotEmpty;
        return AnimatedBuilder(
          animation: Listenable.merge([controller, ffiModel]),
          builder: (context, _) {
            final layout = controller.active;
            if (layout == null ||
                !hasPicture ||
                softKeyboardVisible ||
                ffiModel.viewOnly ||
                !ffiModel.keyboard) {
              return const SizedBox.shrink();
            }
            final trying = controller.trying;
            return Stack(
              children: [
                // A new layout gets new state, which lets go of the old keys.
                Positioned.fill(
                  child: ScreenKeyPad(
                      key: ObjectKey(layout),
                      controller: controller,
                      layout: layout),
                ),
                if (trying != null)
                  Align(
                    alignment: Alignment.topCenter,
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: FilledButton.icon(
                        onPressed: () =>
                            editScreenKeys(context, controller, trying),
                        style: FilledButton.styleFrom(
                            backgroundColor: MyTheme.accent),
                        icon: const Icon(Icons.edit_outlined, size: 18),
                        label: Text(translate('Keep editing')),
                      ),
                    ),
                  ),
              ],
            );
          },
        );
      }),
    );
  }
}

/// The controls of one layout. Whatever they hold goes up when this leaves the
/// screen, whether hidden, changed or with the session, and when the app does.
class ScreenKeyPad extends StatefulWidget {
  final ScreenKeysController controller;
  final ScreenKeyLayout layout;
  const ScreenKeyPad({Key? key, required this.controller, required this.layout})
      : super(key: key);

  @override
  State<ScreenKeyPad> createState() => _ScreenKeyPadState();
}

class _ScreenKeyPadState extends State<ScreenKeyPad>
    with WidgetsBindingObserver {
  late final _input = ScreenKeyInput(widget.controller.ffi);

  @override
  void initState() {
    super.initState();
    _input;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _input.releaseAll();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_input.refreshMode());
    } else {
      setState(_input.releaseAll);
    }
  }

  void _onPressed(ScreenKey key, bool down) {
    if (!key.toggle) {
      _input.hold(key.id, down ? key.inputs : const []);
    } else if (down) {
      setState(() =>
          _input.hold(key.id, _input.holds(key.id) ? const [] : key.inputs));
    }
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final page = constraints.biggest;
      final area = screenKeysArea(page);
      final portrait = page.height > page.width;
      return Stack(
        children: [
          for (final key in widget.layout.keys)
            Positioned.fromRect(
              key: ValueKey('screen-key-${key.id}'),
              rect: key.rectIn(area, portrait),
              child: Opacity(
                opacity: widget.controller.opacity,
                child: ScreenKeyFace(
                  data: key,
                  size: key.rectIn(area, portrait).size,
                  mac: widget.controller.mac,
                  latched: key.toggle && _input.holds(key.id),
                  onPressed: (down) => _onPressed(key, down),
                  onStick: (codes) => _input.hold(key.id, codes),
                  onScroll: _input.scroll,
                ),
              ),
            ),
        ],
      );
    });
  }
}

/// Shows or hides the keys, sets their opacity and chooses or edits a layout.
/// While a draft is tried out, goes back to editing it instead.
Future<void> showScreenKeysPanel(
    BuildContext context, ScreenKeysController controller) async {
  controller.setPanelOpen(true);
  final trying = controller.trying;
  if (trying != null) return editScreenKeys(context, controller, trying);
  await showSidePanel(context,
      title: translate('Screen keys'),
      builder: (_) => _ScreenKeysPanel(controller: controller, page: context));
  controller.setPanelOpen(false);
}

enum _Action { edit, duplicate, rename, delete }

class _ScreenKeysPanel extends StatelessWidget {
  final ScreenKeysController controller;

  /// The editor opens from the session's page, as this panel closes first.
  final BuildContext page;

  const _ScreenKeysPanel(
      {Key? key, required this.controller, required this.page})
      : super(key: key);

  void _edit(BuildContext context, ScreenKeyDraft draft) {
    Navigator.of(context).pop();
    editScreenKeys(page, controller, draft);
  }

  Future<void> _act(
      BuildContext context, ScreenKeyLayout layout, _Action action) async {
    switch (action) {
      case _Action.edit:
        _edit(context, ScreenKeyDraft(layout));
        break;
      case _Action.duplicate:
        controller.put(controller.copyOf(layout));
        break;
      case _Action.rename:
        final name = await askScreenKeyText(context, translate('Rename'),
            initial: layout.name, maxLength: 24);
        if (name != null && name.isNotEmpty) {
          controller.put(layout.copyWith(name: name));
        }
        break;
      case _Action.delete:
        if (await confirmScreenKeys(context, translate('Delete'),
            content: layout.name,
            yes: translate('Delete'),
            no: translate('Cancel'))) {
          controller.remove(layout);
        }
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final portrait = MediaQuery.of(page).orientation == Orientation.portrait;
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) => ListView(
        padding: const EdgeInsets.only(bottom: 16),
        children: [
          SwitchListTile(
            title: Text(translate('Show screen keys')),
            value: controller.shown,
            onChanged: controller.setShown,
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Text(translate('Opacity'), style: theme.textTheme.bodyLarge),
                Expanded(
                  child: Slider(
                    value: controller.opacity,
                    min: ScreenKeysController.minOpacity,
                    onChanged: (v) => controller.setOpacity(v, save: false),
                    onChangeEnd: (v) => controller.setOpacity(v, save: true),
                  ),
                ),
                SizedBox(
                  width: 44,
                  child: Text('${(controller.opacity * 100).round()}%',
                      textAlign: TextAlign.end),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
            child: Text(translate('Key layouts'),
                style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.hintColor,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500)),
          ),
          for (final layout in controller.layouts)
            _tile(context, layout, portrait),
          ListTile(
            leading: const SizedBox(width: 76, child: Icon(Icons.add)),
            title: Text(translate('New layout')),
            onTap: () => _edit(
                context,
                ScreenKeyDraft(
                    ScreenKeyLayout(
                        id: ScreenKeyLayout.newId(),
                        name: translate('New layout'),
                        keys: const []),
                    isNew: true)),
          ),
        ],
      ),
    );
  }

  Widget _tile(BuildContext context, ScreenKeyLayout layout, bool portrait) {
    final current = layout.id == controller.current.id;
    return ListTile(
      contentPadding: const EdgeInsets.only(left: 16, right: 4),
      leading: SizedBox(
        width: 76,
        child: Center(child: _Thumbnail(layout: layout, portrait: portrait)),
      ),
      title: Text(layout.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: layout.builtIn ? Text(translate('Built-in')) : null,
      selected: current,
      selectedColor: MyTheme.accent,
      onTap: () {
        Navigator.of(context).pop();
        controller.use(layout);
      },
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (current) const Icon(Icons.check, color: MyTheme.accent),
          PopupMenuButton<_Action>(
            onSelected: (v) => _act(context, layout, v),
            itemBuilder: (_) => [
              PopupMenuItem(
                  value: _Action.edit, child: Text(translate('Edit'))),
              PopupMenuItem(
                  value: _Action.duplicate,
                  child: Text(translate('Duplicate'))),
              if (!layout.builtIn) ...[
                PopupMenuItem(
                    value: _Action.rename, child: Text(translate('Rename'))),
                PopupMenuItem(
                    value: _Action.delete, child: Text(translate('Delete'))),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

/// A phone screen with the layout's controls, in small.
class _Thumbnail extends StatelessWidget {
  final ScreenKeyLayout layout;
  final bool portrait;
  const _Thumbnail({Key? key, required this.layout, required this.portrait})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    const long = 780.0, short = 370.0;
    final page = portrait ? const Size(short, long) : const Size(long, short);
    return Container(
      width: portrait ? 25 : 76,
      height: portrait ? 52 : 36,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: const Color(0xFF2A2F38),
        borderRadius: BorderRadius.circular(5),
      ),
      child: FittedBox(
        child: SizedBox.fromSize(
          size: page,
          child: Stack(
            children: [
              for (final key in layout.keys)
                Positioned.fromRect(
                  rect: key.rectIn(page, portrait),
                  child: Container(
                    decoration: BoxDecoration(
                      color: const Color(0xB3FFFFFF),
                      borderRadius: BorderRadius.circular(
                          key.rectIn(page, portrait).shortestSide / 2),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
