// Not in upstream RustDesk. What pride7 asks a Windows peer for beyond
// RustDesk: its windows, to pull one to the display shown, and the volume of
// its speakers. See `PeerWindows` and `SpeakerVolume` in message.proto.
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';

class PeerWindowInfo {
  final int id;
  final String title;
  final int display;
  const PeerWindowInfo(this.id, this.title, this.display);
}

class SpeakerState {
  final int volume;
  final bool muted;
  const SpeakerState(this.volume, this.muted);
}

class PeerExtras {
  // null until the peer has answered.
  final windows = ValueNotifier<List<PeerWindowInfo>?>(null);
  final speaker = ValueNotifier<SpeakerState?>(null);
}

final _extras = Expando<PeerExtras>();

PeerExtras peerExtras(FFI ffi) => _extras[ffi] ??= PeerExtras();

bool supportsWindowPull(FFI ffi) =>
    !isWeb &&
    ffi.ffiModel.keyboard &&
    ffi.ffiModel.pi.platformAdditions['support_window_pull'] == true;

bool supportsSpeakerVolume(FFI ffi) =>
    !isWeb && ffi.ffiModel.pi.platformAdditions['support_speaker_volume'] == true;

void requestPeerWindows(FFI ffi) {
  peerExtras(ffi).windows.value = null;
  bind.sessionGetPeerWindows(sessionId: ffi.sessionId);
}

/// Pulls the window to `display`. Window handles fit in 32 bits.
void moveWindowToDisplay(FFI ffi, PeerWindowInfo w, int display) {
  bind.sessionMoveWindowToDisplay(
      sessionId: ffi.sessionId, window: w.id.toSigned(32), display: display);
  final list = peerExtras(ffi).windows.value;
  if (list != null) {
    peerExtras(ffi).windows.value = [
      for (final e in list)
        e.id == w.id ? PeerWindowInfo(e.id, e.title, display) : e
    ];
  }
}

void requestSpeakerVolume(FFI ffi) {
  bind.sessionSetSpeakerVolume(
      sessionId: ffi.sessionId, volume: -1, muted: false);
}

void setSpeakerVolume(FFI ffi, int volume, bool muted) {
  peerExtras(ffi).speaker.value = SpeakerState(volume, muted);
  bind.sessionSetSpeakerVolume(
      sessionId: ffi.sessionId, volume: volume, muted: muted);
}

/// Handles the `peer_windows` and `speaker_volume` session events.
void handlePeerExtrasEvent(FFI ffi, String name, Map<String, dynamic> evt) {
  try {
    if (name == 'peer_windows') {
      final list = jsonDecode(evt['windows'] as String) as List<dynamic>;
      peerExtras(ffi).windows.value = [
        for (final w in list)
          PeerWindowInfo(
              w['id'] as int, w['title'] as String, w['display'] as int)
      ];
    } else if (name == 'speaker_volume') {
      peerExtras(ffi).speaker.value = SpeakerState(
          int.tryParse(evt['volume'] as String) ?? 0, evt['muted'] == 'true');
    }
  } catch (e) {
    debugPrint('Failed to handle $name: $e');
  }
}
