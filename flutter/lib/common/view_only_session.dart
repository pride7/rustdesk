// Not in upstream RustDesk. "View only" on the home page is for one session,
// but the core saves a session's view mode for the peer. So the session that
// was asked for turns it on, and the next session turns it off again.
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/models/platform_model.dart';

// Peer options. When the user asked for it, as the session may open in another
// window.
const kViewOnlyAskedOption = 'pride7-view-only-asked';
// 'Y' while the view mode saved for the peer is not the user's own choice.
const kViewOnlyBorrowedOption = 'pride7-view-only-borrowed';

// Asking for a peer whose session is open already only shows that session.
const _kAskedFor = Duration(seconds: 30);

void connectViewOnly(BuildContext context, String id) {
  bind.mainSetPeerOptionSync(
      id: id,
      key: kViewOnlyAskedOption,
      value: '${DateTime.now().millisecondsSinceEpoch}');
  connect(context, id);
}

/// To call when a session for the desktop of [id] is added.
void applyViewOnlySession(FFI ffi, String id) {
  final asked = int.tryParse(
      bind.mainGetPeerOptionSync(id: id, key: kViewOnlyAskedOption));
  final borrowed =
      bind.mainGetPeerOptionSync(id: id, key: kViewOnlyBorrowedOption) == 'Y';
  if (asked == null && !borrowed) return;
  final wanted = asked != null &&
      DateTime.now().millisecondsSinceEpoch - asked < _kAskedFor.inMilliseconds;
  final on = bind.sessionGetToggleOptionSync(
      sessionId: ffi.sessionId, arg: kOptionToggleViewOnly);
  if (asked != null) {
    bind.mainSetPeerOptionSync(id: id, key: kViewOnlyAskedOption, value: '');
  }
  final borrows = wanted && (borrowed || !on);
  if (borrows != borrowed) {
    bind.mainSetPeerOptionSync(
        id: id, key: kViewOnlyBorrowedOption, value: borrows ? 'Y' : '');
  }
  if (wanted ? !on : borrowed && on) {
    bind.sessionToggleOption(
        sessionId: ffi.sessionId, value: kOptionToggleViewOnly);
  }
}
