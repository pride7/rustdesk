// Adapted from OpenRemote (GPL-3.0-only), Copyright (c) 2026 pepedd864
// https://github.com/pepedd864/open-remote
// (apps/openremote/lib/pages/phone_keys_editor.dart)
//
// Not in upstream RustDesk. Arranges pride7's on-screen keys over the dimmed
// remote picture. It is a page of its own, so nothing touched or typed here
// reaches the remote computer.
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';

import 'screen_keys_controller.dart';
import 'screen_keys_controls.dart';
import 'screen_keys_layout.dart';

const _surface = Color(0xF2181B21);
const _raised = Color(0x14FFFFFF);
const _border = Color(0x24FFFFFF);
const _foreground = Color(0xFFE6E8EB);
const _muted = Color(0xFF9BA2AD);
const _accentText = Color(0xFF6FB1FF);
const _danger = Color(0xFFFF6B6B);

/// The part of the page that controls may cover. The strip on the right is
/// for the handle that brings the side toolbar back.
Size screenKeysArea(Size page) =>
    Size(math.max(0, page.width - 24), page.height);

/// Opens the editor on [draft]. It closes on save, on cancel, or to try the
/// draft on the remote computer, see [ScreenKeysController.trying].
Future<void> editScreenKeys(BuildContext context,
    ScreenKeysController controller, ScreenKeyDraft draft) async {
  controller.startEditing(draft);
  final tryOut = await Navigator.of(context).push<bool>(PageRouteBuilder(
    opaque: false,
    pageBuilder: (context, _, __) => Theme(
      data: MyTheme.darkTheme,
      child: ScreenKeysEditor(controller: controller, draft: draft),
    ),
    transitionsBuilder: (context, animation, _, child) =>
        FadeTransition(opacity: animation, child: child),
  ));
  controller.stopEditing(tryOut: tryOut == true);
}

String screenKeyTypeName(ScreenKeyType type) {
  switch (type) {
    case ScreenKeyType.key:
      return translate('Single key');
    case ScreenKeyType.combo:
      return translate('Key combination');
    case ScreenKeyType.mouse:
      return translate('Mouse button');
    case ScreenKeyType.wheel:
      return translate('Mouse Wheel');
    case ScreenKeyType.stick:
      return translate('Direction pad');
  }
}

/// Asks for a line of text. The remote page keeps Android's soft keyboard off
/// unless asked for.
Future<String?> askScreenKeyText(BuildContext context, String title,
    {required String initial, required int maxLength, String? hint}) async {
  if (isAndroid) await gFFI.invokeMethod('enable_soft_keyboard', true);
  if (!context.mounted) return null;
  final controller = TextEditingController(text: initial);
  final text = await showDialog<String>(
    context: context,
    builder: (context) {
      void submit() => Navigator.of(context).pop(controller.text.trim());
      return AlertDialog(
        title: Text(title),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLength: maxLength,
          decoration: InputDecoration(hintText: hint),
          onSubmitted: (_) => submit(),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: Text(translate('Cancel'))),
          TextButton(onPressed: submit, child: Text(translate('OK'))),
        ],
      );
    },
  );
  if (isAndroid) await gFFI.invokeMethod('enable_soft_keyboard', false);
  return text;
}

Future<bool> confirmScreenKeys(BuildContext context, String title,
    {String? content, required String yes, required String no}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: content == null ? null : Text(content),
      actions: [
        TextButton(
            onPressed: () => Navigator.of(context).pop(false), child: Text(no)),
        TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(yes, style: const TextStyle(color: _danger))),
      ],
    ),
  );
  return ok == true;
}

enum _Panel { add, selection }

class ScreenKeysEditor extends StatefulWidget {
  final ScreenKeysController controller;
  final ScreenKeyDraft draft;
  const ScreenKeysEditor(
      {Key? key, required this.controller, required this.draft})
      : super(key: key);

  @override
  State<ScreenKeysEditor> createState() => _ScreenKeysEditorState();
}

class _ScreenKeysEditorState extends State<ScreenKeysEditor> {
  // A touch that moves less than this is a tap.
  static const _slop = 6.0;

  Size _area = Size.zero;
  bool _portrait = true;
  late _Panel? _panel = widget.draft.layout.keys.isEmpty ? _Panel.add : null;

  int? _pointer;
  bool _moved = false;
  Offset _from = Offset.zero;
  Rect _startRect = Rect.zero;
  double _startScale = 1;
  bool _sliding = false;

  /// Where the user moved the bar to, once it covered a control.
  bool? _barOnTop;

  ScreenKeyDraft get draft => widget.draft;
  bool get _mac => widget.controller.mac;

  /// Changes the selected control as one step to undo.
  void _edit(ScreenKey next) => setState(() {
        draft.checkpoint();
        draft.replace(next);
      });

  void _setPlace(ScreenKey key, ScreenKeyPlace place) =>
      setState(() => draft.replace(key.withPlace(place, _portrait)));

  void _onKeyDown(ScreenKey key, PointerDownEvent event) {
    if (_pointer != null) return;
    setState(() {
      _pointer = event.pointer;
      _moved = false;
      _from = event.position;
      _startRect = key.rectIn(_area, _portrait);
      _startScale = key.place(_portrait).scale;
      draft.selected = key.id;
      if (_panel == _Panel.add) _panel = null;
    });
  }

  /// Whether [event] belongs to the drag under way, past the slop.
  bool _drags(PointerMoveEvent event) {
    if (event.pointer != _pointer) return false;
    if (!_moved) {
      if ((event.position - _from).distance < _slop) return false;
      _moved = true;
      draft.checkpoint();
    }
    return true;
  }

  void _onKeyMove(PointerMoveEvent event) {
    final key = draft.selection;
    if (key == null || !_drags(event)) return;
    final center = _startRect.center + (event.position - _from);
    double at(double v, double extent, double size) {
      final half = math.min(0.5, size / 2 / extent);
      return (v / extent).clamp(half, 1 - half);
    }

    _setPlace(
        key,
        key.place(_portrait).copyWith(
              cx: at(center.dx, _area.width, _startRect.width),
              cy: at(center.dy, _area.height, _startRect.height),
            ));
  }

  void _onResizeMove(PointerMoveEvent event) {
    final key = draft.selection;
    if (key == null || !_drags(event)) return;
    final delta = event.position - _from;
    final base = key.baseSize;
    _setPlace(
        key,
        key.place(_portrait).copyWith(
            scale: (_startScale +
                    2 * (delta.dx + delta.dy) / (base.width + base.height))
                .clamp(ScreenKeyPlace.minScale, ScreenKeyPlace.maxScale)));
  }

  void _onPointerEnd(PointerEvent event, {bool resize = false}) {
    if (event.pointer != _pointer) return;
    setState(() {
      _pointer = null;
      if (!_moved && !resize) _panel = _Panel.selection;
    });
  }

  Future<void> _add(ScreenKeyType type) async {
    var inputs = const <String>[];
    if (type == ScreenKeyType.mouse) inputs = const ['MouseLeft'];
    if (type == ScreenKeyType.key || type == ScreenKeyType.combo) {
      final picked = await _pick(type, const []);
      if (picked == null || !mounted) return;
      inputs = picked;
    }
    // Start near the middle and step aside from what is there already.
    bool taken(Offset at) => draft.layout.keys.any((e) {
          final place = e.place(_portrait);
          return (Offset(place.cx, place.cy) - at).distance < .08;
        });
    final spots = [
      for (final dy in [.5, .34, .66, .2, .8])
        for (final dx in [.5, .34, .66, .18, .82]) Offset(dx, dy),
    ];
    final at = spots.firstWhere((e) => !taken(e), orElse: () => spots.first);
    final key = ScreenKey(
      id: draft.layout.nextKeyId(),
      type: type,
      inputs: inputs,
      landscape: _portrait ? null : ScreenKeyPlace(at.dx, at.dy),
      portrait: _portrait ? ScreenKeyPlace(at.dx, at.dy) : null,
    );
    setState(() {
      draft.add(key);
      _panel = _Panel.selection;
    });
  }

  void _duplicate(ScreenKey key) {
    ScreenKeyPlace? aside(ScreenKeyPlace? p) => p?.copyWith(
        cx: p.cx > .8 ? p.cx - .1 : p.cx + .1,
        cy: p.cy > .8 ? p.cy - .1 : p.cy + .1);
    setState(() => draft.add(key.copyWith(
          id: draft.layout.nextKeyId(),
          landscape: aside(key.landscape),
          portrait: aside(key.portrait),
        )));
  }

  Future<List<String>?> _pick(ScreenKeyType type, List<String> initial) {
    final height = MediaQuery.of(context).size.height;
    return showModalBottomSheet<List<String>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF181B21),
      constraints: BoxConstraints(maxWidth: 900, maxHeight: height * 0.9),
      builder: (context) => _KeyPicker(
          combo: type == ScreenKeyType.combo, mac: _mac, initial: initial),
    );
  }

  Future<void> _rebind(ScreenKey key) async {
    final picked = await _pick(key.type, key.inputs);
    if (picked == null || !mounted) return;
    _edit(key.copyWith(inputs: picked));
  }

  Future<void> _relabel(ScreenKey key) async {
    final text = await askScreenKeyText(context, translate('Label'),
        initial: key.label ?? '',
        maxLength: 12,
        hint: screenKeyCaption(key.copyWith(label: ''), mac: _mac));
    if (text == null || !mounted) return;
    _edit(key.copyWith(label: text));
  }

  Future<void> _rename() async {
    final name = await askScreenKeyText(context, translate('Name'),
        initial: draft.layout.name, maxLength: 24);
    if (name == null || name.isEmpty || !mounted) return;
    setState(() {
      draft.checkpoint();
      draft.layout = draft.layout.copyWith(name: name);
    });
  }

  Future<void> _cancel() async {
    if (draft.changed &&
        !await confirmScreenKeys(context, translate('Discard changes?'),
            yes: translate('Discard'), no: translate('Keep editing'))) {
      return;
    }
    if (mounted) Navigator.of(context).pop(false);
  }

  void _save() {
    widget.controller.saveDraft(draft);
    Navigator.of(context).pop(false);
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _cancel();
      },
      child: Material(
        color: const Color(0x66000000),
        // As the remote page lays out its body.
        child: SafeArea(
          bottom: false,
          child: LayoutBuilder(builder: (context, constraints) {
            final page = constraints.biggest;
            _portrait = page.height > page.width;
            _area = screenKeysArea(page);
            return _buildPage(page);
          }),
        ),
      ),
    );
  }

  Widget _buildPage(Size page) {
    final selection = draft.selection;
    final wide = page.width >= 560;
    final barHeight = wide ? 54.0 : 92.0;
    // The bar takes the end where it covers fewer controls. Everything but the
    // controls steps aside while one is dragged, so that none is out of reach.
    var inTop = 0, inBottom = 0;
    for (final key in draft.layout.keys) {
      final rect = key.rectIn(_area, _portrait);
      if (rect.top < barHeight) inTop++;
      if (rect.bottom > page.height - barHeight) inBottom++;
    }
    final barOnTop = _barOnTop ?? inTop <= inBottom;
    final dragging = _pointer != null && _moved;

    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => setState(() {
              draft.selected = null;
              _panel = null;
            }),
          ),
        ),
        if (draft.layout.keys.isEmpty && _panel == null)
          Center(
            child: Text(translate('Add control'),
                style: const TextStyle(color: _muted)),
          ),
        for (final key in draft.layout.keys) _editable(key),
        if (selection != null) _resizeHandle(selection),
        Positioned.fill(
          child: IgnorePointer(
            ignoring: dragging,
            child: AnimatedOpacity(
              duration: const Duration(milliseconds: 120),
              opacity: dragging ? 0 : 1,
              child: Padding(
                padding: const EdgeInsets.all(8),
                child: Column(
                  verticalDirection:
                      barOnTop ? VerticalDirection.down : VerticalDirection.up,
                  children: [
                    _bar(wide, barHeight - 8,
                        onMove: (barOnTop ? inTop : inBottom) == 0
                            ? null
                            : () => setState(() => _barOnTop = !barOnTop)),
                    const SizedBox(height: 8),
                    Expanded(child: _panelSlot(wide, selection)),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _editable(ScreenKey key) {
    const ring = 5.0;
    final rect = key.rectIn(_area, _portrait);
    final selected = key.id == draft.selected;
    return Positioned.fromRect(
      key: ValueKey('screen-key-${key.id}'),
      rect: rect.inflate(ring),
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (event) => _onKeyDown(key, event),
        onPointerMove: _onKeyMove,
        onPointerUp: _onPointerEnd,
        onPointerCancel: _onPointerEnd,
        child: Container(
          padding: const EdgeInsets.all(ring - 2),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(rect.shortestSide / 2 + ring),
            color: selected ? MyTheme.accent.withOpacity(0.2) : null,
            border: Border.all(
                width: 2,
                color: selected ? MyTheme.accent : Colors.transparent),
          ),
          child: IgnorePointer(
            child: ScreenKeyFace(data: key, size: rect.size, mac: _mac),
          ),
        ),
      ),
    );
  }

  Widget _resizeHandle(ScreenKey key) {
    const touch = 40.0;
    final corner = key.rectIn(_area, _portrait).bottomRight;
    return Positioned(
      left: math.min(corner.dx - touch / 2 + 2, _area.width + 24 - touch),
      top: math.min(corner.dy - touch / 2 + 2, _area.height - touch),
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: (event) => _onKeyDown(key, event),
        onPointerMove: _onResizeMove,
        onPointerUp: (event) => _onPointerEnd(event, resize: true),
        onPointerCancel: (event) => _onPointerEnd(event, resize: true),
        child: SizedBox(
          width: touch,
          height: touch,
          child: Center(
            child: Container(
              width: 24,
              height: 24,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: MyTheme.accent,
                border: Border.all(color: Colors.white, width: 2),
              ),
              child:
                  const Icon(Icons.open_in_full, size: 12, color: Colors.white),
            ),
          ),
        ),
      ),
    );
  }

  Widget _bar(bool wide, double height, {VoidCallback? onMove}) {
    final title = InkWell(
      onTap: _rename,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Row(
          children: [
            Flexible(
              child: Text(draft.layout.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      color: _foreground,
                      fontSize: 15,
                      height: 1.2,
                      fontWeight: FontWeight.w600)),
            ),
            const SizedBox(width: 6),
            const Icon(Icons.edit_outlined, size: 15, color: _muted),
            const SizedBox(width: 10),
            Text(translate(_portrait ? 'Portrait' : 'Landscape'),
                style: const TextStyle(color: _muted, fontSize: 12)),
          ],
        ),
      ),
    );
    final move = InkWell(
      onTap: onMove,
      borderRadius: BorderRadius.circular(8),
      child: const SizedBox(
        width: 48,
        height: 34,
        child: Icon(Icons.swap_vert, size: 21, color: _foreground),
      ),
    );
    final canSave = draft.isNew || draft.changed;
    final buttons = [
      _barButton(Icons.close, 'Cancel', _cancel),
      _barButton(
          Icons.add_circle_outline,
          'Add',
          draft.layout.keys.length >= ScreenKeyLayout.maxKeys
              ? null
              : () => setState(() {
                    draft.selected = null;
                    _panel = _panel == _Panel.add ? null : _Panel.add;
                  })),
      _barButton(Icons.undo, 'Undo',
          draft.canUndo ? () => setState(draft.undo) : null),
      _barButton(Icons.redo, 'Redo',
          draft.canRedo ? () => setState(draft.redo) : null),
      _barButton(Icons.play_arrow_outlined, 'Try out',
          () => Navigator.of(context).pop(true)),
      _barButton(Icons.check, 'Save', canSave ? _save : null, strong: true),
    ];
    return Material(
      color: _surface,
      shape: RoundedRectangleBorder(
        side: const BorderSide(color: _border),
        borderRadius: BorderRadius.circular(14),
      ),
      child: SizedBox(
        height: height,
        child: wide
            ? Row(children: [
                Expanded(child: title),
                if (onMove != null) move,
                for (final e in buttons) SizedBox(width: 62, child: e),
                const SizedBox(width: 4),
              ])
            : Column(children: [
                SizedBox(
                  height: 34,
                  child: Row(children: [
                    Expanded(child: title),
                    if (onMove != null) move,
                  ]),
                ),
                Expanded(
                    child: Row(children: [
                  for (final e in buttons) Expanded(child: e)
                ])),
              ]),
      ),
    );
  }

  Widget _barButton(IconData icon, String label, VoidCallback? onTap,
      {bool strong = false}) {
    final color = onTap == null
        ? _muted.withOpacity(0.45)
        : (strong ? _accentText : _foreground);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, size: 21, color: color),
          const SizedBox(height: 3),
          Text(translate(label),
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.fade,
              style: TextStyle(color: color, fontSize: 10.5, height: 1.1)),
        ],
      ),
    );
  }

  /// Beside the selected control on a wide page, else at the other end of it.
  Widget _panelSlot(bool wide, ScreenKey? selection) {
    final Widget panel;
    var x = 1.0, y = 1.0;
    if (_panel == _Panel.add) {
      panel = _sheet(translate('Add control'), _addTiles());
    } else if (_panel == _Panel.selection && selection != null) {
      panel = _sheet(screenKeyTypeName(selection.type), _settings(selection));
      final at = selection.place(_portrait);
      if (at.cx > 0.5) x = -1;
      if (at.cy > 0.5) y = -1;
    } else {
      return const SizedBox.shrink();
    }
    return LayoutBuilder(
      builder: (context, box) => Align(
        alignment: wide ? Alignment(x, -1) : Alignment(0, y),
        child: ConstrainedBox(
          constraints: wide
              ? const BoxConstraints(maxWidth: 300)
              : BoxConstraints(maxHeight: math.max(312, box.maxHeight * 0.5)),
          child: panel,
        ),
      ),
    );
  }

  Widget _sheet(String title, List<Widget> children) => Material(
        color: _surface,
        shape: RoundedRectangleBorder(
          side: const BorderSide(color: _border),
          borderRadius: BorderRadius.circular(16),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.only(left: 16, right: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                            color: _foreground,
                            fontSize: 15,
                            fontWeight: FontWeight.w600)),
                  ),
                  IconButton(
                    tooltip: translate('Close'),
                    icon: const Icon(Icons.close, size: 20, color: _muted),
                    onPressed: () => setState(() => _panel = null),
                  ),
                ],
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: children,
                ),
              ),
            ),
          ],
        ),
      );

  List<Widget> _addTiles() {
    const icons = {
      ScreenKeyType.key: Icons.keyboard_outlined,
      ScreenKeyType.combo: Icons.keyboard_command_key,
      ScreenKeyType.mouse: Icons.mouse_outlined,
      ScreenKeyType.wheel: Icons.unfold_more,
      ScreenKeyType.stick: Icons.gamepad_outlined,
    };
    return [
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final type in ScreenKeyType.values)
            Material(
              color: _raised,
              borderRadius: BorderRadius.circular(12),
              child: InkWell(
                onTap: () => _add(type),
                borderRadius: BorderRadius.circular(12),
                child: SizedBox(
                  width: 84,
                  height: 68,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(icons[type], size: 24, color: _foreground),
                      const SizedBox(height: 6),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Text(screenKeyTypeName(type),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                                color: _foreground, fontSize: 12, height: 1.1)),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    ];
  }

  List<Widget> _settings(ScreenKey key) {
    final place = key.place(_portrait);
    Widget label(String text) =>
        Text(translate(text), style: const TextStyle(color: _foreground));
    Widget row(String title, String value, VoidCallback onTap) => Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Material(
            color: _raised,
            borderRadius: BorderRadius.circular(10),
            child: InkWell(
              onTap: onTap,
              borderRadius: BorderRadius.circular(10),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
                child: Row(
                  children: [
                    Text(translate(title),
                        style: const TextStyle(color: _foreground)),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(value,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.end,
                          style: const TextStyle(color: _muted)),
                    ),
                    const Icon(Icons.chevron_right, size: 20, color: _muted),
                  ],
                ),
              ),
            ),
          ),
        );
    Widget choices<T>(
            T value, Map<T, String> items, void Function(T) onSelect) =>
        Wrap(
          spacing: 8,
          children: [
            for (final e in items.entries)
              ChoiceChip(
                label: Text(e.value),
                selected: e.key == value,
                showCheckmark: false,
                selectedColor: MyTheme.accent.withOpacity(0.3),
                backgroundColor: Colors.transparent,
                side: BorderSide(
                    color: e.key == value ? MyTheme.accent : _border),
                labelStyle: TextStyle(
                    color: e.key == value ? _accentText : _foreground),
                onSelected: (_) => onSelect(e.key),
              ),
          ],
        );

    return [
      if (key.type == ScreenKeyType.mouse)
        choices(
            key.inputs.single,
            {
              'MouseLeft': translate('Left Mouse'),
              'MouseMiddle': translate('Middle Mouse'),
              'MouseRight': translate('Right Mouse'),
            },
            (v) => _edit(key.copyWith(inputs: [v])))
      else if (key.type.bindable)
        row('Keys', screenKeyCaption(key.copyWith(label: ''), mac: _mac),
            () => _rebind(key)),
      if (key.type == ScreenKeyType.stick)
        choices(
            key.stick,
            {
              ScreenStickKeys.wasd: 'WASD',
              ScreenStickKeys.arrows: translate('Arrow keys'),
            },
            (v) => _edit(key.copyWith(stick: v))),
      if (key.type.bindable)
        row('Label', key.label ?? translate('Default'), () => _relabel(key)),
      if (key.type.bindable)
        Padding(
          padding: const EdgeInsets.only(left: 12, top: 8),
          child: Wrap(
            spacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              label('Press mode'),
              choices(
                  key.toggle,
                  {false: translate('Hold'), true: translate('Tap to lock')},
                  (v) => _edit(key.copyWith(toggle: v))),
            ],
          ),
        ),
      Row(
        children: [
          const SizedBox(width: 12),
          label('Size'),
          Expanded(
            child: Slider(
              value: place.scale,
              min: ScreenKeyPlace.minScale,
              max: ScreenKeyPlace.maxScale,
              onChangeEnd: (_) => _sliding = false,
              onChanged: (v) {
                if (!_sliding) draft.checkpoint();
                _sliding = true;
                _setPlace(key, place.copyWith(scale: v));
              },
            ),
          ),
          SizedBox(
            width: 44,
            child: Text('${(place.scale * 100).round()}%',
                textAlign: TextAlign.end,
                style: const TextStyle(color: _muted)),
          ),
        ],
      ),
      Row(
        children: [
          Expanded(
            child: TextButton.icon(
              onPressed: draft.layout.keys.length >= ScreenKeyLayout.maxKeys
                  ? null
                  : () => _duplicate(key),
              icon: const Icon(Icons.copy, size: 18),
              label: Text(translate('Duplicate')),
            ),
          ),
          Expanded(
            child: TextButton.icon(
              onPressed: () => setState(() {
                draft.removeSelected();
                _panel = null;
              }),
              style: TextButton.styleFrom(foregroundColor: _danger),
              icon: const Icon(Icons.delete_outline, size: 18),
              label: Text(translate('Delete')),
            ),
          ),
        ],
      ),
    ];
  }
}

/// A whole keyboard to choose from. One key is taken at once; a combination
/// collects up to four, in the order they are pressed.
class _KeyPicker extends StatefulWidget {
  final bool combo;
  final bool mac;
  final List<String> initial;
  const _KeyPicker(
      {Key? key, required this.combo, required this.mac, required this.initial})
      : super(key: key);

  @override
  State<_KeyPicker> createState() => _KeyPickerState();
}

class _KeyPickerState extends State<_KeyPicker> {
  late final _chosen = [...widget.initial];

  void _choose(String input) {
    if (!widget.combo) {
      Navigator.of(context).pop([input]);
      return;
    }
    setState(() {
      if (!_chosen.remove(input) && _chosen.length < 4) _chosen.add(input);
    });
  }

  String _name(String input) {
    switch (input) {
      case 'MouseLeft':
        return translate('Left Mouse');
      case 'MouseRight':
        return translate('Right Mouse');
      case 'MouseMiddle':
        return translate('Middle Mouse');
    }
    return screenKeyName(input, mac: widget.mac);
  }

  static int _flex(String code) {
    switch (code) {
      case 'Space':
        return 50;
      case 'ShiftLeft':
      case 'ShiftRight':
        return 20;
      case 'Backspace':
      case 'Enter':
      case 'CapsLock':
        return 16;
      case 'Tab':
      case 'Backslash':
        return 13;
    }
    return 10;
  }

  Widget _key(String input) {
    final order = _chosen.indexOf(input);
    return Expanded(
      flex: _flex(input),
      child: Padding(
        padding: const EdgeInsets.all(2),
        child: Material(
          color: order < 0 ? const Color(0x1FFFFFFF) : MyTheme.accent,
          borderRadius: BorderRadius.circular(6),
          child: InkWell(
            onTap: () => _choose(input),
            borderRadius: BorderRadius.circular(6),
            child: SizedBox(
              height: 36,
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: Text(
                        widget.combo && order >= 0
                            ? '${order + 1}·${_name(input)}'
                            : _name(input),
                        style:
                            const TextStyle(color: _foreground, fontSize: 13)),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _section(String title, List<List<String>> rows) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 4),
            child: Text(translate(title),
                style: const TextStyle(color: _muted, fontSize: 12)),
          ),
          for (final row in rows)
            Row(children: [
              for (final code in row)
                if (!widget.mac || !screenKeysNotOnMac.contains(code))
                  _key(code),
            ]),
        ],
      );

  Widget _action(String label, VoidCallback? onPressed) => TextButton(
        onPressed: onPressed,
        style: TextButton.styleFrom(
            foregroundColor: _accentText,
            disabledForegroundColor: _muted.withOpacity(0.45)),
        child: Text(translate(label)),
      );

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                      _chosen.isNotEmpty && widget.combo
                          ? _chosen.map(_name).join(' + ')
                          : translate(widget.combo
                              ? 'Choose 2 to 4 keys'
                              : 'Choose a key'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          color: _foreground,
                          fontSize: 15,
                          fontWeight: FontWeight.w600)),
                ),
                if (widget.combo)
                  _action('Clear',
                      _chosen.isEmpty ? null : () => setState(_chosen.clear)),
                _action('Cancel', () => Navigator.of(context).pop()),
                if (widget.combo)
                  _action(
                      'OK',
                      _chosen.length < 2
                          ? null
                          : () => Navigator.of(context).pop([..._chosen])),
              ],
            ),
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  children: [
                    if (widget.combo)
                      _section('Mouse button', [
                        ['MouseLeft', 'MouseMiddle', 'MouseRight']
                      ]),
                    _section('Keyboard', screenKeyMainRows),
                    _section('Navigation keys', screenKeyNavigationRows),
                    _section('Numpad', screenKeyNumpadRows),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
