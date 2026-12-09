import 'glasses_message.dart' show GlassesChronoMode, GlassesMessage;

/// État du chrono piloté par le coach sur les lunettes Engo.
enum GlassesChronoState {
  stopped,
  running,
  paused,
  done,
}

/// Chrono pur (sans dépendance BLE ni Flutter), cadencé par une horloge monotone
/// injectable pour les tests unitaires.
///
/// Règles métier :
/// - En décompte (`GlassesChronoMode.down`) : décrémente depuis `valueMs` jusqu'à `0`,
///   puis passe à [GlassesChronoState.done] et reste figé à `00:00`.
///   Un `start` en décompte à `0` passe immédiatement à [GlassesChronoState.done].
/// - En compte (`GlassesChronoMode.up`) : démarre toujours à `0` (ignore `valueMs`)
///   et plafonne à `99:59` (`5 999 000` ms).
class GlassesChrono {
  static const int maxValueMs = GlassesMessage.maxChronoValueMs; // 5 999 000 ms (99:59)
  static const int maxSeconds = maxValueMs ~/ 1000; // 5 999 s

  GlassesChrono({int Function()? nowMs})
    : _clock = nowMs ?? _createMonotonicClock();

  static int Function() _createMonotonicClock() {
    final sw = Stopwatch()..start();
    return () => sw.elapsedMilliseconds;
  }

  final int Function() _clock;

  GlassesChronoState _state = GlassesChronoState.stopped;
  GlassesChronoMode? _mode;

  /// Valeur de référence (ms) au dernier `start`, `pause` ou `resume`.
  int _anchorValueMs = 0;

  /// Horodatage monotone (ms) au dernier passage en `running`.
  int _runningSinceMs = 0;

  /// Vrai lorsqu'un décompte vient d'atteindre `00:00` (`done`) et que l'alerte sonore
  /// n'a pas encore été consommée.
  bool _pendingCompletionAlert = false;

  GlassesChronoMode? get mode => _mode;

  /// État courant réévalué à l'instant [now].
  GlassesChronoState stateAt([int? now]) {
    _advanceIfNeeded(now ?? _clock());
    return _state;
  }

  GlassesChronoState get state => stateAt();

  /// `true` tant que le chrono doit occuper l'écran des lunettes (`running`, `paused` ou `done`).
  bool get isActive => state != GlassesChronoState.stopped;

  /// Démarre (ou remplace entièrement) un chrono.
  void start(
    GlassesChronoMode mode, {
    int valueMs = 0,
    int? now,
  }) {
    final currentNow = now ?? _clock();
    _mode = mode;
    _runningSinceMs = currentNow;

    if (mode == GlassesChronoMode.up) {
      _anchorValueMs = 0;
      _state = GlassesChronoState.running;
      _pendingCompletionAlert = false;
      return;
    }

    final clamped = valueMs.clamp(0, maxValueMs).toInt();
    _anchorValueMs = clamped;
    if (clamped == 0) {
      _state = GlassesChronoState.done;
      _pendingCompletionAlert = true;
    } else {
      _state = GlassesChronoState.running;
      _pendingCompletionAlert = false;
    }
  }

  /// Fige la valeur courante si le chrono est en cours (`running`).
  void pause([int? now]) {
    final currentNow = now ?? _clock();
    _advanceIfNeeded(currentNow);
    if (_state != GlassesChronoState.running) return;
    _anchorValueMs = _computeValueMs(currentNow);
    _state = GlassesChronoState.paused;
  }

  /// Reprend le comptage si le chrono était en pause (`paused`).
  void resume([int? now]) {
    final currentNow = now ?? _clock();
    if (_state != GlassesChronoState.paused) return;
    _runningSinceMs = currentNow;
    _state = GlassesChronoState.running;
  }

  /// Arrête et réinitialise complètement le chrono (`stopped`).
  void stop() {
    _state = GlassesChronoState.stopped;
    _mode = null;
    _anchorValueMs = 0;
    _runningSinceMs = 0;
    _pendingCompletionAlert = false;
  }

  /// Valeur courante du chrono en millisecondes à l'instant [now].
  int valueMs([int? now]) {
    final currentNow = now ?? _clock();
    _advanceIfNeeded(currentNow);
    return _computeValueMs(currentNow);
  }

  /// Valeur courante du chrono sous forme de [Duration] à l'instant [now].
  Duration value([int? now]) => Duration(milliseconds: valueMs(now));

  /// Consomme une seule fois l'indicateur de fin de décompte (`00:00` atteint).
  bool consumeCompletionAlert([int? now]) {
    _advanceIfNeeded(now ?? _clock());
    if (!_pendingCompletionAlert) return false;
    _pendingCompletionAlert = false;
    return true;
  }

  /// Valeur formatée `mm:ss` prête à afficher sur les lunettes.
  ///
  /// En décompte, on arrondit à la seconde supérieure tant qu'il reste > 0 ms
  /// afin d'éviter de sauter une seconde lors d'un léger jitter de timer et de
  /// n'afficher `00:00` qu'à l'état `done`.
  String formatted([int? now]) {
    final ms = valueMs(now);
    final seconds = _mode == GlassesChronoMode.down
        ? ((ms + 999) ~/ 1000)
        : (ms ~/ 1000);
    return formatMmSs(seconds);
  }

  /// Formate un nombre de secondes `[0..5999]` en `mm:ss` (`00:00` à `99:59`).
  static String formatMmSs(int totalSeconds) {
    final clamped = totalSeconds.clamp(0, maxSeconds).toInt();
    final minutes = (clamped ~/ 60).toString().padLeft(2, '0');
    final seconds = (clamped % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  void _advanceIfNeeded(int currentNow) {
    if (_state != GlassesChronoState.running) return;
    if (_mode == GlassesChronoMode.down) {
      final elapsed = currentNow - _runningSinceMs;
      if (elapsed >= _anchorValueMs) {
        _anchorValueMs = 0;
        _state = GlassesChronoState.done;
        _pendingCompletionAlert = true;
      }
    }
  }

  int _computeValueMs(int currentNow) {
    switch (_state) {
      case GlassesChronoState.stopped:
      case GlassesChronoState.done:
        return 0;
      case GlassesChronoState.paused:
        return _anchorValueMs;
      case GlassesChronoState.running:
        final elapsed = currentNow - _runningSinceMs;
        final safeElapsed = elapsed < 0 ? 0 : elapsed;
        if (_mode == GlassesChronoMode.down) {
          final remaining = _anchorValueMs - safeElapsed;
          return remaining <= 0 ? 0 : remaining;
        }
        final total = _anchorValueMs + safeElapsed;
        return total >= maxValueMs ? maxValueMs : total;
    }
  }
}
