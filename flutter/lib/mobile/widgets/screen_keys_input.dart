// Not in upstream RustDesk. Sends what pride7's on-screen keys hold down on the
// remote computer, as separate down and up events.
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';

import 'screen_keys_layout.dart';

class ScreenKeyInput {
  static const _repeatDelay = Duration(milliseconds: 500);
  static const _repeatInterval = Duration(milliseconds: 50);
  static const _numLockMode = 1 << 2;
  static const _neverRepeat = {
    'ControlLeft', 'ControlRight', 'ShiftLeft', 'ShiftRight', //
    'AltLeft', 'AltRight', 'MetaLeft', 'MetaRight',
    'CapsLock', 'NumLock', 'ScrollLock',
  };

  // Keys that physicalKeyMap has no name for.
  static final _names = {
    PhysicalKeyboardKey.backquote: '`',
    PhysicalKeyboardKey.backslash: 'VK_BACKSLASH',
    PhysicalKeyboardKey.period: '.',
    PhysicalKeyboardKey.printScreen: 'VK_SNAPSHOT',
    PhysicalKeyboardKey.scrollLock: 'VK_SCROLL',
    PhysicalKeyboardKey.pause: 'VK_PAUSE',
    PhysicalKeyboardKey.contextMenu: 'Apps',
  };

  final FFI ffi;
  ScreenKeyInput(this.ffi) {
    unawaited(refreshMode());
  }

  /// The controls that hold each key or mouse button.
  final _holders = <String, Set<Object>>{};

  /// What went down on the remote, and whether it went by name.
  final _down = <String, bool>{};
  final _queue = <(String, bool)>[];
  bool _sending = false;
  bool _byName = false;
  final _repeats = <String, Timer>{};

  InputModel get _model => ffi.inputModel;

  bool get allowed =>
      ffi.ffiModel.keyboard && !ffi.ffiModel.viewOnly && !_model.isViewCamera;

  /// Key codes only reach the remote in map and translate mode. A peer in
  /// legacy mode, as Android always is, gets key names.
  Future<void> refreshMode() async {
    if (ffi.ffiModel.isPeerAndroid) {
      _byName = true;
      return;
    }
    final mode = await bind.sessionGetKeyboardMode(sessionId: ffi.sessionId);
    _byName = mode == kKeyLegacyMode;
  }

  bool holds(Object source) => _holders.values.any((e) => e.contains(source));

  /// Makes [inputs] all that [source] holds: the others it held go up, and the
  /// new ones go down unless another control holds them already.
  void hold(Object source, List<String> inputs) {
    final wanted = allowed ? inputs : const <String>[];
    for (final input in _holders.keys.toList().reversed) {
      final holders = _holders[input]!;
      if (wanted.contains(input) || !holders.remove(source)) continue;
      if (holders.isEmpty) {
        _holders.remove(input);
        _queue.add((input, false));
        _repeats.remove(input)?.cancel();
      }
    }
    for (final input in wanted) {
      final holders = _holders.putIfAbsent(input, () => {});
      if (holders.isEmpty) {
        _queue.add((input, true));
        _startRepeat(input);
      }
      holders.add(source);
    }
    unawaited(_drain());
  }

  void scroll(int notches) {
    if (allowed) unawaited(_model.scroll(notches));
  }

  /// Lets go of everything, at once: this also runs while the session closes.
  void releaseAll() {
    for (final timer in _repeats.values) {
      timer.cancel();
    }
    _repeats.clear();
    _queue.clear();
    _holders.clear();
    for (final input in _down.keys.toList().reversed) {
      unawaited(_send(input, false));
    }
  }

  // Only a real keyboard makes the remote system repeat a held key, so the
  // repeats are sent from here, as InputModel sends a real keyboard's. Linux
  // peers need them most: they turn each down into a press.
  void _startRepeat(String input) {
    if (_neverRepeat.contains(input) || screenMouseButtons.containsKey(input)) {
      return;
    }
    _repeats[input] = Timer(_repeatDelay, () {
      _repeats[input] = Timer.periodic(_repeatInterval, (_) {
        if (_queue.contains((input, true))) return;
        _queue.add((input, true));
        unawaited(_drain());
      });
    });
  }

  // The bridge runs calls on several threads, so each waits for the one before
  // it, or a combination's keys could arrive out of order.
  Future<void> _drain() async {
    if (_sending) return;
    _sending = true;
    try {
      while (_queue.isNotEmpty) {
        final (input, down) = _queue.removeAt(0);
        await _send(input, down);
      }
    } finally {
      _sending = false;
    }
  }

  Future<void> _send(String input, bool down) async {
    final byName = down
        ? _down.putIfAbsent(input, () => _byName)
        : _down.remove(input) ?? _byName;
    try {
      final button = screenMouseButtons[input];
      if (button != null) {
        await (down ? _model.tapDown(button) : _model.tapUp(button));
        return;
      }
      final key = screenKeyHid[input];
      if (key == null) return;
      await (byName ? _sendName(key, down) : _sendCode(input, key, down));
    } catch (e) {
      debugPrint('Failed to send the screen key $input: $e');
    }
  }

  // As InputModel.newKeyboardMode, which returns nothing to wait for. A phone
  // has no NumLock, without which the peer takes numpad digits for arrows.
  Future<void> _sendCode(String input, PhysicalKeyboardKey key, bool down) =>
      bind.sessionHandleFlutterKeyEvent(
        sessionId: _model.sessionId,
        character: '',
        usbHid: key.usbHidUsage & 0xFFFF,
        lockModes: input.startsWith('Numpad') ? _numLockMode : 0,
        downOrUp: down,
      );

  // As InputModel.inputKey. The peer lets go of modifiers a down does not name.
  Future<void> _sendName(PhysicalKeyboardKey key, bool down) async {
    final name = _names[key] ?? physicalKeyMap[key.usbHidUsage];
    if (name == null) return;
    bool held(String modifier) =>
        _down.containsKey('${modifier}Left') ||
        _down.containsKey('${modifier}Right');
    await bind.sessionInputKey(
      sessionId: _model.sessionId,
      name: name,
      down: down,
      press: false,
      alt: _model.alt || held('Alt'),
      ctrl: _model.ctrl || held('Control'),
      shift: _model.shift || held('Shift'),
      command: _model.command || held('Meta'),
    );
  }
}
