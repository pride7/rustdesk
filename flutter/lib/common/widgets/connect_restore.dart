// Not in upstream RustDesk. pride7 can turn privacy mode on and plug the
// virtual displays in again when a session to a peer starts, as set per peer.
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/common/widgets/toolbar.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';

List<dynamic>? _privacyModeImpls(PeerInfo pi) =>
    pi.platformAdditions[kPlatformAdditionsSupportedPrivacyModeImpl]
        as List<dynamic>?;

/// "Turn privacy mode on when connecting". It remembers the privacy mode that
/// is on, or the first one the peer offers.
TToggleMenu? toolbarAutoPrivacyMode(FFI ffi, String id) {
  final impls = _privacyModeImpls(ffi.ffiModel.pi);
  if (impls == null || impls.isEmpty) return null;
  final current =
      bind.mainGetPeerOptionSync(id: id, key: kOptionAutoPrivacyMode);
  return TToggleMenu(
    value: current.isNotEmpty,
    onChanged: (value) {
      if (value == null) return;
      final active = PrivacyModeState.find(id).value;
      final implKey = !value
          ? ''
          : active.isNotEmpty
              ? active
              : (impls.first as List<dynamic>)[0] as String;
      bind.sessionPeerOption(
          sessionId: ffi.sessionId,
          name: kOptionAutoPrivacyMode,
          value: implKey);
    },
    child: Text(translate('Turn on privacy mode on connect')),
  );
}

/// "Plug the virtual displays in again when connecting".
TToggleMenu toolbarRestoreVirtualDisplays(FFI ffi, String id) {
  return TToggleMenu(
    value: bind.mainGetPeerOptionSync(
            id: id, key: kOptionRestoreVirtualDisplays) ==
        'Y',
    onChanged: (value) {
      if (value == null) return;
      bind.sessionPeerOption(
          sessionId: ffi.sessionId,
          name: kOptionRestoreVirtualDisplays,
          value: value ? 'Y' : '');
      if (value) _saveVirtualDisplays(ffi);
    },
    child: Text(translate('Restore virtual displays on connect')),
  );
}

/// The peer plugs its virtual displays out when its last session ends, so
/// keep the ones it has now for the next connection.
void rememberVirtualDisplays(FFI ffi, String id) {
  if (ffi.connType != ConnType.defaultConn ||
      bind.mainGetPeerOptionSync(id: id, key: kOptionRestoreVirtualDisplays) !=
          'Y') {
    return;
  }
  _saveVirtualDisplays(ffi);
}

void _saveVirtualDisplays(FFI ffi) {
  final pi = ffi.ffiModel.pi;
  final value = pi.isRustDeskIdd
      ? 'rustdesk:${pi.RustDeskVirtualDisplays.join(',')}'
      : pi.isAmyuniIdd
          ? 'amyuni:${pi.amyuniVirtualDisplayCount}'
          : '';
  bind.sessionPeerOption(
      sessionId: ffi.sessionId, name: kOptionLastVirtualDisplays, value: value);
}

/// Plugs the remembered virtual displays in, then turns the remembered
/// privacy mode on.
void applyOnConnectOptions(FFI ffi, String id) {
  final ffiModel = ffi.ffiModel;
  final pi = ffiModel.pi;
  if (ffi.connType != ConnType.defaultConn ||
      pi.platform != kPeerPlatformWindows ||
      ffiModel.viewOnly) {
    return;
  }
  final sessionId = ffi.sessionId;
  var plugged = false;
  if (bind.mainGetPeerOptionSync(id: id, key: kOptionRestoreVirtualDisplays) ==
          'Y' &&
      showVirtualDisplayMenu(ffi)) {
    final saved =
        bind.mainGetPeerOptionSync(id: id, key: kOptionLastVirtualDisplays);
    if (pi.isRustDeskIdd && saved.startsWith('rustdesk:')) {
      final current = pi.RustDeskVirtualDisplays;
      for (final s in saved.substring('rustdesk:'.length).split(',')) {
        final index = int.tryParse(s);
        if (index != null && !current.contains(index)) {
          bind.sessionToggleVirtualDisplay(
              sessionId: sessionId, index: index, on: true);
          plugged = true;
        }
      }
    } else if (pi.isAmyuniIdd && saved.startsWith('amyuni:')) {
      final count = int.tryParse(saved.substring('amyuni:'.length)) ?? 0;
      for (var i = pi.amyuniVirtualDisplayCount; i < count; i++) {
        bind.sessionToggleVirtualDisplay(
            sessionId: sessionId, index: 0, on: true);
        plugged = true;
      }
    }
  }

  final implKey =
      bind.mainGetPeerOptionSync(id: id, key: kOptionAutoPrivacyMode);
  final impls = _privacyModeImpls(pi);
  if (implKey.isEmpty ||
      impls == null ||
      !impls.any((e) => (e as List<dynamic>)[0] == implKey)) {
    return;
  }
  void turnOn() {
    if (PrivacyModeState.find(id).value.isNotEmpty ||
        ffiModel.permissions['privacy_mode'] == false ||
        (!allowDisplaySwitchInPrivacyMode(pi, implKey) &&
            pi.currentDisplay != 0)) {
      return;
    }
    togglePrivacyModeTime = DateTime.now();
    bind.sessionTogglePrivacyMode(
        sessionId: sessionId, implKey: implKey, on: true);
  }

  // Let the peer finish plugging the displays in first.
  if (plugged) {
    Future.delayed(const Duration(seconds: 2), turnOn);
  } else {
    turnOn();
  }
}
