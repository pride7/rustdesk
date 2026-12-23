// Not in upstream RustDesk. Decides from the numbers a session already gets
// every second why its picture is choppy or frozen.
import 'dart:collection';
import 'dart:math' as math;

enum StallCause { slowNetwork, noResponse }

/// The peer sends no frames while its screen does not change, so frame rate and
/// speed alone say nothing. What does is the peer's delay probe: it comes every
/// second whatever the screen shows, behind the video in the same stream, and
/// each one carries the round trip measured with the one before.
///
/// Two causes follow. Slow network: the probes come back much later than they
/// did before, while frames are arriving. No response: neither a probe nor
/// anything else has arrived for some seconds.
///
/// A device that decodes too slowly is not told apart: the frame rate counts
/// decoded frames only, and a slow decoder looks like a peer that draws less.
class StallDetector {
  StallDetector({Duration Function()? clock}) : _clock = clock ?? _stopwatch();

  static Duration Function() _stopwatch() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  /// The first frames of a session always queue up.
  static const startupGuard = Duration(seconds: 10);
  static const silenceLimit = Duration(seconds: 5);
  static const slowHold = Duration(seconds: 6);
  static const recoveryHold = Duration(seconds: 3);

  /// Long enough not to nag on a link the user knows is bad, short enough to
  /// report a new problem in a session that stays open all day.
  static const quietAfterDismiss = Duration(minutes: 10);

  /// A lasting change of the path, such as from Wi-Fi to mobile data, is the
  /// new normal after this.
  static const baselineWindow = Duration(minutes: 2);
  static const activityWindow = Duration(seconds: 10);

  /// Over the lowest recent delay. The peer itself lowers the bitrate at 150.
  static const slowExcessMs = 300;
  static const okExcessMs = 200;

  static const _probePeriod = Duration(seconds: 1);
  static const _flowing = Duration(milliseconds: 2500);
  static const _tickGap = Duration(seconds: 4);
  static const _minProbes = 5;
  static const _minSilentTicks = 4;
  static const _minSlowTicks = 4;
  static const _minActiveTicks = 5;

  final Duration Function() _clock;

  final _delays = ListQueue<({Duration at, int ms})>();
  final _activeTicks = ListQueue<Duration>();
  final _quietUntil = <StallCause, Duration>{};
  int _probes = 0;
  int _silentTicks = 0;
  int _slowTicks = 0;
  Duration? _start;
  Duration? _lastTick;
  Duration? _lastProbe;
  Duration? _lastData;
  Duration? _slowSince;
  Duration? _okSince;
  StallCause? _notice;

  StallCause? get notice => _notice;

  /// Forgets everything measured, and the notice, but not what was dismissed.
  void reset() {
    _delays.clear();
    _activeTicks.clear();
    _probes = 0;
    _start = null;
    _lastTick = null;
    _lastProbe = null;
    _lastData = null;
    _notice = null;
    _clearEvidence();
  }

  void _clearEvidence() {
    _silentTicks = 0;
    _slowTicks = 0;
    _slowSince = null;
    _okSince = null;
  }

  void dismiss() {
    final cause = _notice;
    if (cause == null) return;
    _quietUntil[cause] = _clock() + quietAfterDismiss;
    _notice = null;
  }

  /// A delay probe arrived. [delayMs] is the round trip of the previous one, 0
  /// if the peer has not measured any yet.
  void onProbe(int delayMs) {
    final now = _clock();
    _probes++;
    _lastProbe = now;
    _lastData = now;
    _silentTicks = 0;
    if (delayMs > 0) _delays.add((at: now, ms: delayMs));
  }

  /// The local connection loop reports about once a second what arrived since
  /// its last report, also when nothing did.
  void onTick({required bool received, required bool decoded}) {
    final now = _clock();
    _start ??= now;
    final last = _lastTick;
    _lastTick = now;
    if (last != null && now - last > _tickGap) {
      // This device slept or was busy, so the silence was not the peer's.
      _clearEvidence();
      _activeTicks.clear();
      _lastProbe = now;
      _lastData = now;
      return;
    }
    if (received || decoded) {
      _lastData = now;
      _silentTicks = 0;
    } else {
      _silentTicks++;
    }
    if (decoded) _activeTicks.add(now);
    while (
        _activeTicks.isNotEmpty && now - _activeTicks.first > activityWindow) {
      _activeTicks.removeFirst();
    }
    while (_delays.length > 1 && now - _delays.first.at > baselineWindow) {
      _delays.removeFirst();
    }
    _evaluate(now);
  }

  void _evaluate(Duration now) {
    if (now - _start! < startupGuard || _probes < _minProbes) return;

    final silence = now - _lastData!;
    if (silence >= silenceLimit && _silentTicks >= _minSilentTicks) {
      _slowSince = null;
      _okSince = null;
      _raise(StallCause.noResponse, now);
      return;
    }
    // Too long for a healthy session, too short to be sure.
    if (silence > _flowing) {
      _okSince = null;
      return;
    }

    final excess = _excessMs(now);
    if (excess != null && excess.over >= excess.slow) {
      _slowSince ??= now;
      _slowTicks++;
      if (now - _slowSince! >= slowHold &&
          _slowTicks >= _minSlowTicks &&
          _activeTicks.length >= _minActiveTicks) {
        _raise(StallCause.slowNetwork, now);
      }
    } else if (excess == null || excess.over < okExcessMs) {
      _slowSince = null;
      _slowTicks = 0;
    }

    final recovered = _notice == StallCause.noResponse || _slowSince == null;
    if (!recovered) {
      _okSince = null;
    } else if (now - (_okSince ??= now) >= recoveryHold) {
      _notice = null;
    }
  }

  ({int over, int slow})? _excessMs(Duration now) {
    if (_delays.isEmpty) return null;
    final baseline = _delays.map((e) => e.ms).reduce(math.min);
    // A probe that is overdue has already been on its way this long.
    final overdue = (now - _lastProbe! - _probePeriod).inMilliseconds;
    return (
      over: math.max(_delays.last.ms, overdue) - baseline,
      slow: math.max(slowExcessMs, baseline),
    );
  }

  void _raise(StallCause cause, Duration now) {
    final quietUntil = _quietUntil[cause];
    if (quietUntil != null && now < quietUntil) return;
    _notice = cause;
    _okSince = null;
  }
}
