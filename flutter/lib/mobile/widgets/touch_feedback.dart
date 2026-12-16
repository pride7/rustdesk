// Not in upstream RustDesk. pride7 shows where a touch acts on the remote
// screen: a white ring for a left click, a filling amber ring while a long
// press builds up, an amber ring and a buzz for the right click it gives, and a
// blue ring while one finger drags in touch mode.
//
// It only listens to the pointers that reach the canvas and works out the
// gesture on its own, so the input code is left as it is.
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/model.dart';

enum _Kind { left, right }

class _Ripple {
  final Offset pos;
  final _Kind kind;
  final Duration start;
  _Ripple(this.pos, this.kind, this.start);
}

class TouchFeedback extends StatefulWidget {
  final FFI ffi;
  final Widget child;
  const TouchFeedback({Key? key, required this.ffi, required this.child})
      : super(key: key);

  @override
  State<TouchFeedback> createState() => _TouchFeedbackState();
}

class _TouchFeedbackState extends State<TouchFeedback>
    with SingleTickerProviderStateMixin {
  static const _rippleTime = Duration(milliseconds: 380);
  // The press ring shows only once a touch is clearly not a quick tap.
  static const _pressDelay = Duration(milliseconds: 150);

  late final Ticker _ticker;
  final _clock = Stopwatch()..start();
  Duration get _now => _clock.elapsed;

  final _down = <int, Offset>{};
  final _ripples = <_Ripple>[];
  Offset _start = Offset.zero;
  Duration _startAt = Duration.zero;
  int _maxPointers = 0;
  bool _moved = false;
  bool _longFired = false;
  bool _pressing = false;
  Offset? _drag;
  Timer? _longPress;

  bool get _touchMode => widget.ffi.ffiModel.touchMode;

  @override
  void initState() {
    super.initState();
    _ticker = createTicker((_) {
      _ripples.removeWhere((r) => _now - r.start > _rippleTime);
      if (_ripples.isEmpty && !_pressing && _drag == null) _ticker.stop();
      setState(() {});
    });
  }

  @override
  void dispose() {
    _longPress?.cancel();
    _ticker.dispose();
    super.dispose();
  }

  void _animate() {
    if (!_ticker.isActive) _ticker.start();
  }

  // Where the click lands: under the finger in touch mode, at the cursor in
  // mouse (touchpad) mode.
  Offset _clickPos(Offset finger) {
    if (_touchMode) return finger;
    final c = widget.ffi.canvasModel;
    final m = widget.ffi.cursorModel;
    return Offset(
        m.x * c.scale + c.x, m.y * c.scale + c.y + c.getAdjustY());
  }

  void _ripple(Offset pos, _Kind kind) {
    _animate();
    _ripples.add(_Ripple(pos, kind, _now));
  }

  void _cancelPress() {
    _longPress?.cancel();
    _longPress = null;
    _pressing = false;
  }

  void _onDown(PointerDownEvent e) {
    if (!kTouchBasedDeviceKinds.contains(e.kind)) return;
    _down[e.pointer] = e.localPosition;
    if (_down.length == 1) {
      _animate();
      _start = e.localPosition;
      _startAt = _now;
      _maxPointers = 1;
      _moved = false;
      _longFired = false;
      _pressing = true;
      _longPress?.cancel();
      _longPress = Timer(kLongPressTimeout, () {
        _pressing = false;
        if (_down.length != 1 || _moved) return;
        _longFired = true;
        HapticFeedback.mediumImpact();
        _ripple(_clickPos(_start), _Kind.right);
      });
    } else {
      _maxPointers = math.max(_maxPointers, _down.length);
      _cancelPress();
    }
  }

  void _onMove(PointerMoveEvent e) {
    if (!_down.containsKey(e.pointer)) return;
    _down[e.pointer] = e.localPosition;
    if (!_moved && (e.localPosition - _start).distance > kTouchSlop) {
      _moved = true;
      _cancelPress();
    }
    if (_moved && _touchMode && _maxPointers == 1 && !_longFired) {
      _drag = e.localPosition;
      _animate();
    }
  }

  void _onUp(PointerEvent e) {
    if (_down.remove(e.pointer) == null || _down.isNotEmpty) return;
    final quick = _now - _startAt < kLongPressTimeout;
    if (e is PointerUpEvent && !_moved && !_longFired && quick) {
      if (_maxPointers == 1) {
        _ripple(_clickPos(_start), _Kind.left);
      } else if (_maxPointers == 2 && !_touchMode) {
        _ripple(_clickPos(_start), _Kind.right);
      }
    }
    _cancelPress();
    _drag = null;
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onDown,
      onPointerMove: _onMove,
      onPointerUp: _onUp,
      onPointerCancel: _onUp,
      child: Stack(
        children: [
          Positioned.fill(child: widget.child),
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(
                painter: _FeedbackPainter(
                  ripples: _ripples,
                  now: _now,
                  rippleTime: _rippleTime,
                  press: _pressing ? _start : null,
                  pressProgress: ((_now - _startAt - _pressDelay)
                              .inMilliseconds /
                          (kLongPressTimeout - _pressDelay).inMilliseconds)
                      .clamp(0.0, 1.0),
                  drag: _drag,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FeedbackPainter extends CustomPainter {
  static const white = Color(0xFFFFFFFF);
  static const amber = Color(0xFFF5B83D);
  static const blue = Color(0xFF4C8DF6);

  final List<_Ripple> ripples;
  final Duration now;
  final Duration rippleTime;
  final Offset? press;
  final double pressProgress;
  final Offset? drag;

  _FeedbackPainter({
    required this.ripples,
    required this.now,
    required this.rippleTime,
    required this.press,
    required this.pressProgress,
    required this.drag,
  });

  void _ring(Canvas canvas, Offset c, double r, Color color, double opacity,
      double width) {
    // A dark halo keeps the ring visible over a white remote screen.
    canvas.drawCircle(
        c,
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = width + 2
          ..color = Colors.black.withOpacity(0.25 * opacity));
    canvas.drawCircle(
        c,
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = width
          ..color = color.withOpacity(opacity));
  }

  @override
  void paint(Canvas canvas, Size size) {
    for (final r in ripples) {
      final t = ((now - r.start).inMicroseconds / rippleTime.inMicroseconds)
          .clamp(0.0, 1.0);
      final eased = Curves.easeOutCubic.transform(t);
      final color = r.kind == _Kind.left ? white : amber;
      canvas.drawCircle(r.pos, 6 + 18 * eased,
          Paint()..color = color.withOpacity(0.22 * (1 - t)));
      _ring(canvas, r.pos, 8 + 22 * eased, color, 0.95 * (1 - t), 2.5);
    }
    final p = press;
    if (p != null && pressProgress > 0) {
      _ring(canvas, p, 26, amber, 0.35, 3);
      canvas.drawArc(
          Rect.fromCircle(center: p, radius: 26),
          -math.pi / 2,
          2 * math.pi * pressProgress,
          false,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeCap = StrokeCap.round
            ..strokeWidth = 3
            ..color = amber);
    }
    final d = drag;
    if (d != null) {
      _ring(canvas, d, 22, blue, 0.9, 2.5);
      canvas.drawCircle(d, 3, Paint()..color = blue);
    }
  }

  @override
  bool shouldRepaint(_FeedbackPainter oldDelegate) => true;
}
