// Adapted from OpenRemote (GPL-3.0-only), Copyright (c) 2026 pepedd864
// https://github.com/pepedd864/open-remote
// (apps/openremote/lib/pages/phone_keys.dart and phone_keys_editor.dart)
//
// Not in upstream RustDesk. Which on-screen keys a session shows, and the draft
// of a layout being edited.
import 'package:flutter/foundation.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:get/get.dart';

import 'screen_keys_layout.dart';

// On this phone, for every computer.
const kOptionScreenKeysLayouts = 'screen-keys-layouts';
const kOptionScreenKeysOpacity = 'screen-keys-opacity';
// For each computer.
const kOptionScreenKeysLayout = 'screen-keys-layout';
const kOptionScreenKeysShown = 'screen-keys-shown';

class ScreenKeysController extends ChangeNotifier {
  static const minOpacity = 0.2;

  final FFI ffi;
  final String id;

  /// Whether controls lie over the picture or are being arranged there, so that
  /// the side toolbar makes room.
  final inUse = false.obs;
  final List<ScreenKeyLayout> builtIns = builtInScreenKeyLayouts(translate);
  List<ScreenKeyLayout> _own = [];
  String _layoutId = '';
  bool _shown = false;
  double _opacity = 0.8;
  ScreenKeyDraft? _draft;
  bool _editing = false;

  ScreenKeysController({required this.ffi, required this.id}) {
    _own = decodeScreenKeyLayouts(
        bind.mainGetLocalOption(key: kOptionScreenKeysLayouts));
    _opacity = (double.tryParse(
                bind.mainGetLocalOption(key: kOptionScreenKeysOpacity)) ??
            _opacity)
        .clamp(minOpacity, 1.0);
    _layoutId =
        bind.mainGetPeerOptionSync(id: id, key: kOptionScreenKeysLayout);
    _shown =
        bind.mainGetPeerOptionSync(id: id, key: kOptionScreenKeysShown) == 'Y';
    inUse.value = _shown;
  }

  bool get mac => ffi.ffiModel.pi.platform == kPeerPlatformMacOS;
  bool get shown => _shown;
  double get opacity => _opacity;

  /// The user's own layouts, then the built-in ones.
  List<ScreenKeyLayout> get layouts => [..._own, ...builtIns];

  /// The layout chosen for this computer.
  ScreenKeyLayout get current => layouts.firstWhere((e) => e.id == _layoutId,
      orElse: () => builtIns.firstWhere((e) => e.id == kScreenKeysStandard));

  /// The layout over the remote picture now, if any.
  ScreenKeyLayout? get active {
    if (_editing) return null;
    return _draft?.layout ?? (_shown ? current : null);
  }

  /// The draft that is being tried out, outside the editor.
  ScreenKeyDraft? get trying => _editing ? null : _draft;

  void setShown(bool value) {
    _shown = value;
    bind.sessionPeerOption(
        sessionId: ffi.sessionId,
        name: kOptionScreenKeysShown,
        value: value ? 'Y' : '');
    _update();
  }

  void use(ScreenKeyLayout layout) {
    _layoutId = layout.id;
    bind.sessionPeerOption(
        sessionId: ffi.sessionId,
        name: kOptionScreenKeysLayout,
        value: layout.id);
    setShown(true);
  }

  /// [save] is false while a slider still moves.
  void setOpacity(double value, {required bool save}) {
    _opacity = value;
    if (save) {
      bind.mainSetLocalOption(
          key: kOptionScreenKeysOpacity, value: value.toStringAsFixed(2));
    }
    notifyListeners();
  }

  /// Adds one of the user's own layouts, or replaces the one with its id.
  void put(ScreenKeyLayout layout) {
    final i = _own.indexWhere((e) => e.id == layout.id);
    _own = [..._own];
    i < 0 ? _own.insert(0, layout) : _own[i] = layout;
    _saveOwn();
  }

  void remove(ScreenKeyLayout layout) {
    _own = _own.where((e) => e.id != layout.id).toList();
    _saveOwn();
  }

  ScreenKeyLayout copyOf(ScreenKeyLayout layout) => layout.copyWith(
        id: ScreenKeyLayout.newId(),
        name: translate('{${layout.name}} copy'),
        builtIn: false,
      );

  void _saveOwn() {
    bind.mainSetLocalOption(
        key: kOptionScreenKeysLayouts, value: encodeScreenKeyLayouts(_own));
    notifyListeners();
  }

  void startEditing(ScreenKeyDraft draft) {
    _draft = draft;
    _editing = true;
    _update();
  }

  void stopEditing({required bool tryOut}) {
    if (!tryOut) _draft = null;
    _editing = false;
    _update();
  }

  void _update() {
    setPanelOpen(false);
    notifyListeners();
  }

  /// The toolbar was unfolded to open the panel, and folds again after it.
  void setPanelOpen(bool open) =>
      inUse.value = !open && (_shown || _draft != null);

  /// Keeps the draft and shows it. A built-in layout stays as it came: its
  /// draft becomes a layout of the user's own.
  void saveDraft(ScreenKeyDraft draft) {
    var layout = draft.layout;
    if (draft.original.builtIn) {
      final copy = copyOf(layout);
      layout = layout.name == draft.original.name
          ? copy
          : copy.copyWith(name: layout.name);
    }
    put(layout);
    use(layout);
  }
}

/// A layout while it is edited.
class ScreenKeyDraft {
  static const _maxUndo = 100;

  final ScreenKeyLayout original;
  final bool isNew;
  ScreenKeyLayout layout;
  String? selected;
  final _undo = <ScreenKeyLayout>[];
  final _redo = <ScreenKeyLayout>[];

  ScreenKeyDraft(this.original, {this.isNew = false}) : layout = original;

  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;
  bool get changed =>
      encodeScreenKeyLayouts([layout]) != encodeScreenKeyLayouts([original]);

  ScreenKey? get selection =>
      layout.keys.where((e) => e.id == selected).firstOrNull;

  /// Remembers the draft as it is, so that what comes next can be undone.
  void checkpoint() {
    _undo.add(layout);
    if (_undo.length > _maxUndo) _undo.removeAt(0);
    _redo.clear();
  }

  void replace(ScreenKey key) => layout = layout
      .copyWith(keys: [for (final e in layout.keys) e.id == key.id ? key : e]);

  void add(ScreenKey key) {
    checkpoint();
    layout = layout.copyWith(keys: [...layout.keys, key]);
    selected = key.id;
  }

  void removeSelected() {
    checkpoint();
    layout = layout.copyWith(
        keys: layout.keys.where((e) => e.id != selected).toList());
    selected = null;
  }

  void undo() {
    if (!canUndo) return;
    _redo.add(layout);
    layout = _undo.removeLast();
  }

  void redo() {
    if (!canRedo) return;
    _undo.add(layout);
    layout = _redo.removeLast();
  }
}
