// Adapted from OpenRemote (GPL-3.0-only), Copyright (c) 2026 pepedd864
// https://github.com/pepedd864/open-remote (apps/openremote/lib/virtual_keys.dart)
//
// Not in upstream RustDesk. The layouts of pride7's on-screen keys: what each
// control does, where it sits in portrait and in landscape, and how layouts are
// stored on the phone.
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_hbb/models/input_model.dart';

/// What a control does when touched.
enum ScreenKeyType {
  /// One keyboard key.
  key,

  /// Two to four keys or mouse buttons, pressed in order.
  combo,

  /// One mouse button.
  mouse,

  /// A strip that scrolls.
  wheel,

  /// A stick that holds W/A/S/D or the arrow keys.
  stick;

  /// Whether [ScreenKey.inputs] says what it sends.
  bool get bindable => this == key || this == combo || this == mouse;
}

enum ScreenStickKeys {
  wasd(['KeyW', 'KeyA', 'KeyS', 'KeyD']),
  arrows(['ArrowUp', 'ArrowLeft', 'ArrowDown', 'ArrowRight']);

  /// Up, left, down, right.
  final List<String> codes;
  const ScreenStickKeys(this.codes);
}

/// Where a control sits and how big it is in one orientation.
class ScreenKeyPlace {
  static const minScale = 0.6, maxScale = 2.0;

  /// The center, as a fraction of the area the controls float over.
  final double cx, cy;
  final double scale;
  const ScreenKeyPlace(this.cx, this.cy, [this.scale = 1]);

  ScreenKeyPlace copyWith({double? cx, double? cy, double? scale}) =>
      ScreenKeyPlace(cx ?? this.cx, cy ?? this.cy, scale ?? this.scale);

  Map<String, Object?> toJson() => {
        'cx': _round(cx),
        'cy': _round(cy),
        if (scale != 1) 'scale': _round(scale),
      };

  static ScreenKeyPlace? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final cx = raw['cx'], cy = raw['cy'], scale = raw['scale'];
    if (cx is! num || cy is! num || !_unit(cx) || !_unit(cy)) return null;
    return ScreenKeyPlace(
      cx.toDouble(),
      cy.toDouble(),
      scale is num && scale.isFinite
          ? scale.toDouble().clamp(minScale, maxScale)
          : 1,
    );
  }
}

class ScreenKey {
  final String id;
  final ScreenKeyType type;

  /// Key codes and mouse buttons, see [screenKeyHid] and [screenMouseButtons].
  final List<String> inputs;

  /// One touch presses and the next releases, instead of holding.
  final bool toggle;
  final ScreenStickKeys stick;

  /// Shown instead of the key's own name.
  final String? label;

  /// An orientation that was never arranged follows the other one.
  final ScreenKeyPlace? landscape, portrait;

  const ScreenKey({
    required this.id,
    required this.type,
    this.inputs = const [],
    this.toggle = false,
    this.stick = ScreenStickKeys.wasd,
    this.label,
    this.landscape,
    this.portrait,
  }) : assert(landscape != null || portrait != null);

  ScreenKeyPlace place(bool isPortrait) =>
      (isPortrait ? portrait ?? landscape : landscape ?? portrait)!;

  ScreenKey withPlace(ScreenKeyPlace place, bool isPortrait) =>
      isPortrait ? copyWith(portrait: place) : copyWith(landscape: place);

  /// The size at scale 1, in logical pixels.
  Size get baseSize {
    switch (type) {
      case ScreenKeyType.stick:
        return const Size(132, 132);
      case ScreenKeyType.wheel:
        return const Size(40, 116);
      case ScreenKeyType.combo:
        return const Size(76, 52);
      case ScreenKeyType.mouse:
        return const Size(52, 52);
      case ScreenKeyType.key:
        return const Size(56, 56);
    }
  }

  /// The control's place in [area], moved in where it would leave the screen.
  Rect rectIn(Size area, bool isPortrait) {
    final at = place(isPortrait);
    final size = baseSize * at.scale;
    return Rect.fromLTWH(
      (at.cx * area.width - size.width / 2)
          .clamp(0.0, math.max(0.0, area.width - size.width)),
      (at.cy * area.height - size.height / 2)
          .clamp(0.0, math.max(0.0, area.height - size.height)),
      size.width,
      size.height,
    );
  }

  ScreenKey copyWith({
    String? id,
    List<String>? inputs,
    bool? toggle,
    ScreenStickKeys? stick,
    String? label,
    ScreenKeyPlace? landscape,
    ScreenKeyPlace? portrait,
  }) =>
      ScreenKey(
        id: id ?? this.id,
        type: type,
        inputs: inputs ?? this.inputs,
        toggle: toggle ?? this.toggle,
        stick: stick ?? this.stick,
        // An empty label brings the key's own name back.
        label: label == null ? this.label : (label.isEmpty ? null : label),
        landscape: landscape ?? this.landscape,
        portrait: portrait ?? this.portrait,
      );

  Map<String, Object?> toJson() => {
        'id': id,
        'type': type.name,
        if (inputs.isNotEmpty) 'inputs': inputs,
        if (toggle) 'toggle': true,
        if (type == ScreenKeyType.stick) 'stick': stick.name,
        if (label != null) 'label': label,
        if (landscape != null) 'landscape': landscape!.toJson(),
        if (portrait != null) 'portrait': portrait!.toJson(),
      };

  static ScreenKey? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'], inputs = raw['inputs'] ?? const [];
    final type = _enum(ScreenKeyType.values, raw['type']);
    if (id is! String || id.isEmpty || type == null) return null;
    if (inputs is! List || inputs.any((e) => e is! String)) return null;
    final codes = List<String>.unmodifiable(inputs.cast<String>());
    if (!screenKeyInputsValid(type, codes)) return null;
    final landscape = ScreenKeyPlace.fromJson(raw['landscape']);
    final portrait = ScreenKeyPlace.fromJson(raw['portrait']);
    if (landscape == null && portrait == null) return null;
    final label = raw['label'];
    return ScreenKey(
      id: id,
      type: type,
      inputs: codes,
      toggle: raw['toggle'] == true,
      stick:
          _enum(ScreenStickKeys.values, raw['stick']) ?? ScreenStickKeys.wasd,
      label: label is String && label.trim().isNotEmpty ? label.trim() : null,
      landscape: landscape,
      portrait: portrait,
    );
  }
}

bool screenKeyInputsValid(ScreenKeyType type, List<String> inputs) {
  final isKey = screenKeyHid.containsKey,
      isMouse = screenMouseButtons.containsKey;
  switch (type) {
    case ScreenKeyType.key:
      return inputs.length == 1 && isKey(inputs.single);
    case ScreenKeyType.mouse:
      return inputs.length == 1 && isMouse(inputs.single);
    case ScreenKeyType.combo:
      return inputs.length >= 2 &&
          inputs.length <= 4 &&
          inputs.toSet().length == inputs.length &&
          inputs.every((e) => isKey(e) || isMouse(e));
    case ScreenKeyType.wheel:
    case ScreenKeyType.stick:
      return inputs.isEmpty;
  }
}

class ScreenKeyLayout {
  static const maxKeys = 60;

  final String id, name;
  final bool builtIn;
  final List<ScreenKey> keys;

  ScreenKeyLayout({
    required this.id,
    required this.name,
    required List<ScreenKey> keys,
    this.builtIn = false,
  }) : keys = List.unmodifiable(keys);

  ScreenKeyLayout copyWith(
          {String? id, String? name, bool? builtIn, List<ScreenKey>? keys}) =>
      ScreenKeyLayout(
        id: id ?? this.id,
        name: name ?? this.name,
        builtIn: builtIn ?? this.builtIn,
        keys: keys ?? this.keys,
      );

  /// An id for a control added to this layout.
  String nextKeyId() {
    var n = keys.length;
    while (keys.any((e) => e.id == 'c$n')) {
      n++;
    }
    return 'c$n';
  }

  static String newId() =>
      'u${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';

  Map<String, Object?> toJson() => {
        'v': 1,
        'id': id,
        'name': name,
        'keys': [for (final key in keys) key.toJson()],
      };

  static ScreenKeyLayout? fromJson(Object? raw) {
    if (raw is! Map || raw['v'] != 1) return null;
    final id = raw['id'], name = raw['name'], list = raw['keys'];
    if (id is! String || id.isEmpty) return null;
    if (name is! String || name.trim().isEmpty) return null;
    if (list is! List || list.length > maxKeys) return null;
    final keys = <ScreenKey>[];
    for (final item in list) {
      final key = ScreenKey.fromJson(item);
      if (key == null || keys.any((e) => e.id == key.id)) return null;
      keys.add(key);
    }
    return ScreenKeyLayout(id: id, name: name.trim(), keys: keys);
  }
}

String encodeScreenKeyLayouts(List<ScreenKeyLayout> layouts) =>
    jsonEncode([for (final e in layouts) e.toJson()]);

/// Reads what [encodeScreenKeyLayouts] wrote, skipping layouts it cannot read.
List<ScreenKeyLayout> decodeScreenKeyLayouts(String raw) {
  if (raw.isEmpty) return [];
  try {
    final list = jsonDecode(raw);
    if (list is! List) return [];
    return list
        .map(ScreenKeyLayout.fromJson)
        .whereType<ScreenKeyLayout>()
        .toList();
  } on FormatException {
    return [];
  }
}

const kScreenKeysStandard = 'builtin-standard';

/// The layouts that come with the app. In portrait the controls gather in the
/// free space under the picture.
List<ScreenKeyLayout> builtInScreenKeyLayouts(
    String Function(String) translate) {
  ScreenKey control(String id, ScreenKeyType type, ScreenKeyPlace land,
          ScreenKeyPlace port,
          [ScreenStickKeys stick = ScreenStickKeys.wasd]) =>
      ScreenKey(
        id: id,
        type: type,
        inputs: type.bindable ? [id] : const [],
        stick: stick,
        landscape: land,
        portrait: port,
      );
  const key = ScreenKeyType.key, mouse = ScreenKeyType.mouse;
  const stick = ScreenKeyType.stick, wheel = ScreenKeyType.wheel;
  const at = ScreenKeyPlace.new;
  return [
    ScreenKeyLayout(
      id: kScreenKeysStandard,
      name: translate('Standard'),
      builtIn: true,
      keys: [
        control('Escape', key, at(.06, .84), at(.12, .76)),
        control('MouseLeft', mouse, at(.44, .86), at(.12, .88)),
        control('MouseRight', mouse, at(.53, .86), at(.33, .88)),
        control('wheel', wheel, at(.93, .46), at(.90, .74)),
        control('Enter', key, at(.92, .84), at(.86, .88)),
      ],
    ),
    ScreenKeyLayout(
      id: 'builtin-wasd',
      name: 'WASD',
      builtIn: true,
      keys: [
        control('stick', stick, at(.14, .66), at(.21, .82)),
        control('Space', key, at(.86, .80, 1.15), at(.86, .875, 1.15)),
        control('ShiftLeft', key, at(.72, .86), at(.50, .93)),
        control('KeyE', key, at(.90, .58), at(.87, .77)),
        control('KeyR', key, at(.76, .66), at(.66, .85)),
        control('KeyQ', key, at(.88, .38), at(.87, .68)),
        control('MouseLeft', mouse, at(.40, .86), at(.50, .74)),
        control('MouseRight', mouse, at(.48, .86), at(.67, .74)),
      ],
    ),
    ScreenKeyLayout(
      id: 'builtin-arrows',
      name: translate('Arrow keys'),
      builtIn: true,
      keys: [
        control(
            'stick', stick, at(.14, .66), at(.21, .82), ScreenStickKeys.arrows),
        control('Enter', key, at(.88, .78, 1.2), at(.85, .86, 1.2)),
        control('Space', key, at(.76, .86), at(.61, .92)),
        control('Escape', key, at(.88, .52), at(.87, .72)),
      ],
    ),
  ];
}

double _round(double value) => (value * 10000).roundToDouble() / 10000;
bool _unit(num value) => value.isFinite && value >= 0 && value <= 1;
T? _enum<T extends Enum>(List<T> values, Object? name) =>
    values.where((e) => e.name == name).firstOrNull;

/// Mouse buttons use these names in [ScreenKey.inputs], next to key codes.
const screenMouseButtons = {
  'MouseLeft': MouseButtons.left,
  'MouseRight': MouseButtons.right,
  'MouseMiddle': MouseButtons.wheel,
};

/// The keyboard as the key picker draws it, in W3C key codes.
const screenKeyMainRows = <List<String>>[
  [
    'Escape', 'F1', 'F2', 'F3', 'F4', 'F5', 'F6', 'F7', 'F8', 'F9', 'F10', //
    'F11', 'F12',
  ],
  [
    'Backquote', 'Digit1', 'Digit2', 'Digit3', 'Digit4', 'Digit5', 'Digit6', //
    'Digit7', 'Digit8', 'Digit9', 'Digit0', 'Minus', 'Equal', 'Backspace',
  ],
  [
    'Tab', 'KeyQ', 'KeyW', 'KeyE', 'KeyR', 'KeyT', 'KeyY', 'KeyU', 'KeyI', //
    'KeyO', 'KeyP', 'BracketLeft', 'BracketRight', 'Backslash',
  ],
  [
    'CapsLock', 'KeyA', 'KeyS', 'KeyD', 'KeyF', 'KeyG', 'KeyH', 'KeyJ', //
    'KeyK', 'KeyL', 'Semicolon', 'Quote', 'Enter',
  ],
  [
    'ShiftLeft', 'KeyZ', 'KeyX', 'KeyC', 'KeyV', 'KeyB', 'KeyN', 'KeyM', //
    'Comma', 'Period', 'Slash', 'ShiftRight',
  ],
  [
    'ControlLeft', 'MetaLeft', 'AltLeft', 'Space', 'AltRight', 'MetaRight', //
    'ControlRight',
  ],
];

const screenKeyNavigationRows = <List<String>>[
  ['PrintScreen', 'ScrollLock', 'Pause', 'Insert', 'Home', 'PageUp', 'ArrowUp'],
  [
    'ContextMenu', 'Delete', 'End', 'PageDown', 'ArrowLeft', 'ArrowDown', //
    'ArrowRight',
  ],
];

const screenKeyNumpadRows = <List<String>>[
  ['Numpad7', 'Numpad8', 'Numpad9', 'NumpadDivide', 'NumLock'],
  ['Numpad4', 'Numpad5', 'Numpad6', 'NumpadMultiply', 'NumpadSubtract'],
  ['Numpad1', 'Numpad2', 'Numpad3', 'NumpadAdd', 'NumpadEnter'],
  ['Numpad0', 'NumpadDecimal'],
];

/// Keys a Mac has no equivalent for.
const screenKeysNotOnMac = {
  'ContextMenu', 'PrintScreen', 'ScrollLock', 'Pause', 'Insert', //
};

const _codePageKeyboard = 0x00070000;

/// Every key a control can press, by its W3C code.
final screenKeyHid = <String, PhysicalKeyboardKey>{
  for (var i = 0; i < 26; i++)
    'Key${String.fromCharCode(0x41 + i)}': _hid(0x04 + i),
  for (var i = 1; i <= 9; i++) 'Digit$i': _hid(0x1d + i),
  'Digit0': PhysicalKeyboardKey.digit0,
  for (var i = 1; i <= 12; i++) 'F$i': _hid(0x39 + i),
  for (var i = 1; i <= 9; i++) 'Numpad$i': _hid(0x58 + i),
  'Numpad0': PhysicalKeyboardKey.numpad0,
  'Enter': PhysicalKeyboardKey.enter,
  'Escape': PhysicalKeyboardKey.escape,
  'Backspace': PhysicalKeyboardKey.backspace,
  'Tab': PhysicalKeyboardKey.tab,
  'Space': PhysicalKeyboardKey.space,
  'Minus': PhysicalKeyboardKey.minus,
  'Equal': PhysicalKeyboardKey.equal,
  'BracketLeft': PhysicalKeyboardKey.bracketLeft,
  'BracketRight': PhysicalKeyboardKey.bracketRight,
  'Backslash': PhysicalKeyboardKey.backslash,
  'Semicolon': PhysicalKeyboardKey.semicolon,
  'Quote': PhysicalKeyboardKey.quote,
  'Backquote': PhysicalKeyboardKey.backquote,
  'Comma': PhysicalKeyboardKey.comma,
  'Period': PhysicalKeyboardKey.period,
  'Slash': PhysicalKeyboardKey.slash,
  'CapsLock': PhysicalKeyboardKey.capsLock,
  'PrintScreen': PhysicalKeyboardKey.printScreen,
  'ScrollLock': PhysicalKeyboardKey.scrollLock,
  'Pause': PhysicalKeyboardKey.pause,
  'Insert': PhysicalKeyboardKey.insert,
  'Home': PhysicalKeyboardKey.home,
  'PageUp': PhysicalKeyboardKey.pageUp,
  'Delete': PhysicalKeyboardKey.delete,
  'End': PhysicalKeyboardKey.end,
  'PageDown': PhysicalKeyboardKey.pageDown,
  'ArrowRight': PhysicalKeyboardKey.arrowRight,
  'ArrowLeft': PhysicalKeyboardKey.arrowLeft,
  'ArrowDown': PhysicalKeyboardKey.arrowDown,
  'ArrowUp': PhysicalKeyboardKey.arrowUp,
  'NumLock': PhysicalKeyboardKey.numLock,
  'NumpadDivide': PhysicalKeyboardKey.numpadDivide,
  'NumpadMultiply': PhysicalKeyboardKey.numpadMultiply,
  'NumpadSubtract': PhysicalKeyboardKey.numpadSubtract,
  'NumpadAdd': PhysicalKeyboardKey.numpadAdd,
  'NumpadEnter': PhysicalKeyboardKey.numpadEnter,
  'NumpadDecimal': PhysicalKeyboardKey.numpadDecimal,
  'ContextMenu': PhysicalKeyboardKey.contextMenu,
  'ControlLeft': PhysicalKeyboardKey.controlLeft,
  'ShiftLeft': PhysicalKeyboardKey.shiftLeft,
  'AltLeft': PhysicalKeyboardKey.altLeft,
  'MetaLeft': PhysicalKeyboardKey.metaLeft,
  'ControlRight': PhysicalKeyboardKey.controlRight,
  'ShiftRight': PhysicalKeyboardKey.shiftRight,
  'AltRight': PhysicalKeyboardKey.altRight,
  'MetaRight': PhysicalKeyboardKey.metaRight,
};

PhysicalKeyboardKey _hid(int usage) =>
    PhysicalKeyboardKey(_codePageKeyboard | usage);

const _keyNames = {
  'Escape': 'Esc',
  'Backquote': '`',
  'Minus': '-',
  'Equal': '=',
  'Backspace': 'Bksp',
  'BracketLeft': '[',
  'BracketRight': ']',
  'Backslash': r'\',
  'CapsLock': 'Caps',
  'Semicolon': ';',
  'Quote': "'",
  'Comma': ',',
  'Period': '.',
  'Slash': '/',
  'ShiftLeft': 'Shift',
  'ShiftRight': 'R Shift',
  'ControlLeft': 'Ctrl',
  'ControlRight': 'R Ctrl',
  'AltLeft': 'Alt',
  'AltRight': 'R Alt',
  'MetaLeft': 'Win',
  'MetaRight': 'R Win',
  'ContextMenu': 'Menu',
  'PrintScreen': 'PrtSc',
  'ScrollLock': 'ScrLk',
  'PageUp': 'PgUp',
  'PageDown': 'PgDn',
  'ArrowLeft': '←',
  'ArrowUp': '↑',
  'ArrowDown': '↓',
  'ArrowRight': '→',
  'NumpadDivide': 'Num /',
  'NumpadMultiply': 'Num *',
  'NumpadSubtract': 'Num -',
  'NumpadAdd': 'Num +',
  'NumpadEnter': 'Num Enter',
  'NumpadDecimal': 'Num .',
  'NumLock': 'NumLk',
  'Insert': 'Ins',
  'Delete': 'Del',
  'MouseLeft': 'LMB',
  'MouseRight': 'RMB',
  'MouseMiddle': 'MMB',
};

const _macKeyNames = {
  'MetaLeft': '⌘',
  'MetaRight': 'R ⌘',
  'AltLeft': '⌥',
  'AltRight': 'R ⌥',
  'NumLock': 'Clear',
};

/// A short name for a key or mouse button, with a Mac's symbols for a Mac.
String screenKeyName(String input, {required bool mac}) {
  final name = (mac ? _macKeyNames[input] : null) ?? _keyNames[input];
  if (name != null) return name;
  if (input.startsWith('Key') || input.startsWith('Digit')) {
    return input.substring(input.length - 1);
  }
  if (input.startsWith('Numpad')) return 'Num ${input.substring(6)}';
  return input;
}

/// The text on a control's face.
String screenKeyCaption(ScreenKey key, {required bool mac}) =>
    key.label ?? key.inputs.map((e) => screenKeyName(e, mac: mac)).join('+');
