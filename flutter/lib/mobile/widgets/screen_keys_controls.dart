// Adapted from OpenRemote (GPL-3.0-only), Copyright (c) 2026 pepedd864
// https://github.com/pepedd864/open-remote
// (packages/openremote_ui/lib/src/components/virtual_controls.dart)
//
// Not in upstream RustDesk. The faces of pride7's on-screen keys: dark and see
// through with a faint rim, in the accent color while pressed. They listen to
// raw pointers, so several can be held at once and none waits for a gesture.
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';

import 'screen_keys_layout.dart';

const _face = Color(0xB31E2127);
const _rim = Color(0x33FFFFFF);
const _ink = Color(0xF7FFFFFF);
const _fast = Duration(milliseconds: 90);

/// Draws [data] and tells what a touch on it asks for. Without the callbacks,
/// as in the editor, it is only a picture.
class ScreenKeyFace extends StatelessWidget {
  final ScreenKey data;
  final Size size;
  final bool mac;

  /// A toggle key that is down.
  final bool latched;

  /// A key, combination or mouse button is touched or let go.
  final ValueChanged<bool>? onPressed;

  /// The keys a stick asks for, whenever they change.
  final ValueChanged<List<String>>? onStick;

  /// Notches to scroll; positive is up.
  final ValueChanged<int>? onScroll;

  const ScreenKeyFace({
    Key? key,
    required this.data,
    required this.size,
    required this.mac,
    this.latched = false,
    this.onPressed,
    this.onStick,
    this.onScroll,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    switch (data.type) {
      case ScreenKeyType.key:
      case ScreenKeyType.combo:
      case ScreenKeyType.mouse:
        return _Button(
          caption: screenKeyCaption(data, mac: mac),
          mouse: data.type == ScreenKeyType.mouse && data.label == null
              ? data.inputs.single
              : null,
          size: size,
          latched: latched,
          onPressed: onPressed,
        );
      case ScreenKeyType.wheel:
        return _Wheel(size: size, onScroll: onScroll);
      case ScreenKeyType.stick:
        return _Stick(size: size.width, keys: data.stick, onChanged: onStick);
    }
  }
}

TextStyle _captionStyle(double size, [Color color = _ink]) => TextStyle(
      color: color,
      fontSize: size,
      height: 1.1,
      fontWeight: FontWeight.w600,
      shadows: const [Shadow(color: Color(0x66000000), blurRadius: 4)],
    );

class _Button extends StatefulWidget {
  final String caption;

  /// Draws a mouse with this button lit instead of [caption].
  final String? mouse;
  final Size size;
  final bool latched;
  final ValueChanged<bool>? onPressed;

  const _Button({
    Key? key,
    required this.caption,
    required this.mouse,
    required this.size,
    required this.latched,
    required this.onPressed,
  }) : super(key: key);

  @override
  State<_Button> createState() => _ButtonState();
}

class _ButtonState extends State<_Button> {
  int? _pointer;

  void _onDown(PointerDownEvent event) {
    if (_pointer != null) return;
    setState(() => _pointer = event.pointer);
    HapticFeedback.selectionClick();
    widget.onPressed!(true);
  }

  void _onUp(PointerEvent event) {
    if (event.pointer != _pointer) return;
    setState(() => _pointer = null);
    widget.onPressed!(false);
  }

  @override
  Widget build(BuildContext context) {
    final size = widget.size, short = size.shortestSide;
    final pressed = _pointer != null, live = widget.onPressed != null;
    final length = widget.caption.characters.length;
    final fontSize = short *
        (length > 4 ? 0.22 : (length > 2 ? 0.26 : (length > 1 ? 0.32 : 0.38)));
    return Semantics(
      button: true,
      label: widget.caption,
      excludeSemantics: true,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: live ? _onDown : null,
        onPointerUp: live ? _onUp : null,
        onPointerCancel: live ? _onUp : null,
        child: AnimatedScale(
          scale: pressed ? 0.93 : 1,
          duration: _fast,
          child: AnimatedContainer(
            duration: _fast,
            width: size.width,
            height: size.height,
            padding: const EdgeInsets.symmetric(horizontal: 4),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: pressed
                  ? MyTheme.accent.withOpacity(0.85)
                  : widget.latched
                      ? MyTheme.accent.withOpacity(0.55)
                      : _face,
              borderRadius: BorderRadius.circular(
                  size.width > size.height * 1.15 ? short * 0.32 : short / 2),
              border: Border.all(
                  color: pressed || widget.latched ? MyTheme.accent : _rim),
            ),
            child: widget.mouse != null
                ? CustomPaint(
                    size: Size(short * 0.4, short * 0.52),
                    painter: _MousePainter(widget.mouse!),
                  )
                : FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(widget.caption, style: _captionStyle(fontSize)),
                  ),
          ),
        ),
      ),
    );
  }
}

/// A mouse with one button or its wheel lit.
class _MousePainter extends CustomPainter {
  final String button;
  const _MousePainter(this.button);

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final body = RRect.fromRectAndRadius(
        Offset.zero & size, Radius.circular(math.min(w, h) / 2));
    final split = h * 0.42;
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = math.max(1.4, w * 0.075)
      ..color = _ink;
    final lit = Paint()..color = const Color(0xFF6FB1FF);
    canvas.save();
    canvas.clipRRect(body);
    if (button == 'MouseLeft') {
      canvas.drawRect(Rect.fromLTRB(0, 0, w / 2, split), lit);
    } else if (button == 'MouseRight') {
      canvas.drawRect(Rect.fromLTRB(w / 2, 0, w, split), lit);
    }
    canvas.drawLine(Offset(0, split), Offset(w, split), line);
    canvas.drawLine(Offset(w / 2, 0), Offset(w / 2, split), line);
    canvas.restore();
    canvas.drawRRect(body, line);
    if (button == 'MouseMiddle') {
      canvas.drawRRect(
          RRect.fromRectAndRadius(
              Rect.fromCenter(
                  center: Offset(w / 2, split * 0.55),
                  width: w * 0.26,
                  height: split * 0.7),
              Radius.circular(w * 0.13)),
          lit);
    }
  }

  @override
  bool shouldRepaint(_MousePainter old) => old.button != button;
}

/// The grip follows the finger, also past the ends, and springs back.
class _Wheel extends StatefulWidget {
  final Size size;
  final ValueChanged<int>? onScroll;
  const _Wheel({Key? key, required this.size, required this.onScroll})
      : super(key: key);

  @override
  State<_Wheel> createState() => _WheelState();
}

class _WheelState extends State<_Wheel> {
  static const _notch = 16.0;

  int? _pointer;
  double _offset = 0;
  double _unsent = 0;

  void _onDown(PointerDownEvent event) {
    if (_pointer != null) return;
    setState(() => _pointer = event.pointer);
    HapticFeedback.selectionClick();
  }

  void _onMove(PointerMoveEvent event) {
    if (event.pointer != _pointer) return;
    setState(() => _offset += event.delta.dy);
    _unsent += event.delta.dy;
    final notches = (_unsent / _notch).truncate();
    if (notches == 0) return;
    _unsent -= notches * _notch;
    widget.onScroll!(-notches);
  }

  void _onUp(PointerEvent event) {
    if (event.pointer != _pointer) return;
    setState(() {
      _pointer = null;
      _offset = _unsent = 0;
    });
  }

  @override
  Widget build(BuildContext context) {
    final w = widget.size.width, h = widget.size.height;
    final live = widget.onScroll != null, dragging = _pointer != null;
    final grip = math.min(h * 0.42, w * 1.25);
    final travel = (h - grip) / 2 - 3;
    return Semantics(
      label: translate('Mouse Wheel'),
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: live ? _onDown : null,
        onPointerMove: live ? _onMove : null,
        onPointerUp: live ? _onUp : null,
        onPointerCancel: live ? _onUp : null,
        child: Container(
          width: w,
          height: h,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: _face,
            borderRadius: BorderRadius.circular(w / 2),
            border: Border.all(color: dragging ? MyTheme.accent : _rim),
          ),
          child: AnimatedSlide(
            duration:
                dragging ? Duration.zero : const Duration(milliseconds: 160),
            curve: Curves.easeOut,
            offset: Offset(0, _offset.clamp(-travel, travel) / grip),
            child: Container(
              width: w - 8,
              height: grip,
              decoration: BoxDecoration(
                color: dragging ? MyTheme.accent : const Color(0xE64A4F59),
                borderRadius: BorderRadius.circular(w / 2),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.keyboard_arrow_up, color: _ink, size: grip * 0.42),
                  Icon(Icons.keyboard_arrow_down,
                      color: _ink, size: grip * 0.42),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Stick extends StatefulWidget {
  final double size;
  final ScreenStickKeys keys;
  final ValueChanged<List<String>>? onChanged;
  const _Stick(
      {Key? key,
      required this.size,
      required this.keys,
      required this.onChanged})
      : super(key: key);

  @override
  State<_Stick> createState() => _StickState();
}

class _StickState extends State<_Stick> {
  static const _deadZone = 0.35;

  int? _pointer;
  Offset _knob = Offset.zero;
  List<String> _held = const [];

  double get _reach => widget.size * 0.25;

  void _move(Offset position) {
    var v = position - Offset(widget.size / 2, widget.size / 2);
    if (v.distance > _reach) v = v / v.distance * _reach;
    setState(() => _knob = v);
    final x = v.dx / _reach, y = v.dy / _reach;
    final codes = widget.keys.codes;
    _hold([
      if (y < -_deadZone) codes[0],
      if (x < -_deadZone) codes[1],
      if (y > _deadZone) codes[2],
      if (x > _deadZone) codes[3],
    ]);
  }

  void _hold(List<String> codes) {
    if (codes.join() == _held.join()) return;
    if (codes.length >= _held.length) HapticFeedback.selectionClick();
    _held = codes;
    widget.onChanged!(codes);
  }

  void _onDown(PointerDownEvent event) {
    if (_pointer != null) return;
    _pointer = event.pointer;
    _move(event.localPosition);
  }

  void _onMove(PointerMoveEvent event) {
    if (event.pointer == _pointer) _move(event.localPosition);
  }

  void _onUp(PointerEvent event) {
    if (event.pointer != _pointer) return;
    setState(() {
      _pointer = null;
      _knob = Offset.zero;
    });
    _hold(const []);
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.size, live = widget.onChanged != null;
    Widget caption(int i, Alignment alignment) {
      final code = widget.keys.codes[i];
      return Align(
        alignment: alignment,
        child: Text(screenKeyName(code, mac: false),
            style: _captionStyle(s * 0.12,
                _held.contains(code) ? _ink : const Color(0xB3FFFFFF))),
      );
    }

    return Semantics(
      label: translate('Direction pad'),
      excludeSemantics: true,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: live ? _onDown : null,
        onPointerMove: live ? _onMove : null,
        onPointerUp: live ? _onUp : null,
        onPointerCancel: live ? _onUp : null,
        child: Container(
          width: s,
          height: s,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: _face,
            border: Border.all(color: _held.isEmpty ? _rim : MyTheme.accent),
          ),
          child: Stack(
            alignment: Alignment.center,
            children: [
              caption(0, const Alignment(0, -0.82)),
              caption(1, const Alignment(-0.82, 0)),
              caption(2, const Alignment(0, 0.82)),
              caption(3, const Alignment(0.82, 0)),
              Container(
                width: s * 0.62,
                height: s * 0.62,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(color: const Color(0x1FFFFFFF)),
                ),
              ),
              Transform.translate(
                offset: _knob,
                child: Container(
                  width: s * 0.36,
                  height: s * 0.36,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: _pointer != null
                        ? MyTheme.accent
                        : const Color(0xF24A4F59),
                    boxShadow: const [
                      BoxShadow(
                          color: Color(0x59000000),
                          blurRadius: 8,
                          offset: Offset(0, 2)),
                    ],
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
