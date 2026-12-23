import 'package:flutter_hbb/models/stall_detector.dart';
import 'package:flutter_test/flutter_test.dart';

class _Session {
  var _now = Duration.zero;
  late final detector = StallDetector(clock: () => _now);

  /// Each second brings a delay probe, unless [delayMs] is null, and then the
  /// report of the connection loop. Returns the notice after each second.
  List<StallCause?> play(int seconds, {int? delayMs, int fps = 0}) {
    return List.generate(seconds, (_) {
      _now += const Duration(seconds: 1);
      if (delayMs != null) detector.onProbe(delayMs);
      detector.onTick(received: delayMs != null || fps > 0, decoded: fps > 0);
      return detector.notice;
    });
  }
}

void main() {
  test('a static screen gives no notice', () {
    final session = _Session();
    final notices = [
      ...session.play(30, delayMs: 30, fps: 30),
      ...session.play(300, delayMs: 30),
      // An idle Wi-Fi or mobile radio answers late.
      ...session.play(60, delayMs: 600),
      ...session.play(30, delayMs: 30, fps: 1),
    ];
    expect(notices, everyElement(isNull));
  });

  test('a slow network and a silent peer are told apart', () {
    final slow = _Session();
    expect(slow.play(30, delayMs: 30, fps: 30), everyElement(isNull));
    // One short stall is not worth a notice, a lasting one is.
    expect(slow.play(3, delayMs: 900, fps: 5), everyElement(isNull));
    expect(slow.play(10, delayMs: 30, fps: 30), everyElement(isNull));
    expect(slow.play(10, delayMs: 900, fps: 5).last, StallCause.slowNetwork);
    slow.detector.dismiss();
    expect(slow.play(60, delayMs: 900, fps: 5), everyElement(isNull));

    final silent = _Session();
    silent.play(30, delayMs: 30);
    expect(silent.play(4), everyElement(isNull));
    expect(silent.play(3).last, StallCause.noResponse);
  });

  test('recovery clears the notice', () {
    final session = _Session();
    session.play(30, delayMs: 30, fps: 30);
    expect(session.play(10, delayMs: 900, fps: 5).last, StallCause.slowNetwork);
    expect(session.play(5, delayMs: 40, fps: 30).last, isNull);
    expect(session.play(10).last, StallCause.noResponse);
    expect(session.play(5, delayMs: 40).last, isNull);
  });
}
