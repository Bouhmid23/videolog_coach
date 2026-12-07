import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/recording_state.dart';
import 'api_service.dart';
import 'auth_service.dart';

/// Pilote l'enregistrement vidéo individuel d'un participant dans une room
/// et interroge `GET /mobile/rooms/{room}/recordings` toutes les 5 s tant que
/// le contrôleur est actif dans la salle.
class RecordingController extends ChangeNotifier {
  RecordingController({
    required this.roomName,
    String participantIdentity = '',
    this.canControl = true,
    this.pollInterval = const Duration(seconds: 5),
    this.autoPoll = true,
    ApiService? apiService,
    AuthService? authService,
  }) : _participantIdentity = participantIdentity.trim(),
       _apiService = apiService, // ignore: prefer_initializing_formals
       _authService = authService { // ignore: prefer_initializing_formals
    debugPrint(
      '[Recording] contrôleur créé room=$roomName '
      'participant=$_participantIdentity canControl=$canControl '
      'poll=${pollInterval.inSeconds}s',
    );
  }

  final String roomName;
  final bool canControl;
  final Duration pollInterval;
  final bool autoPoll;
  final ApiService? _apiService;
  final AuthService? _authService;

  String _participantIdentity;

  String get participantIdentity => _participantIdentity;

  void updateParticipantIdentity(String identity) {
    final trimmed = identity.trim();
    if (trimmed.isEmpty || trimmed == _participantIdentity) return;
    _participantIdentity = trimmed;
    debugPrint(
      '[Recording] identité participant mise à jour room=$roomName '
      'participant=$_participantIdentity',
    );
    _notify();
  }

  ApiService get _api => _apiService ?? ApiService.instance;
  AuthService get _auth => _authService ?? AuthService.instance;

  RecordingState? _state;

  RecordingState? get state => _state;

  set state(RecordingState? next) {
    _state = next;
    _syncActiveTimestamp(next);
    if (!loading && !_pollInFlight) {
      _notify();
    }
  }

  bool loading = false;
  String? error;
  String? operation;
  DateTime? _activeSince;
  DateTime? lastStatusCheckAt;
  bool? lastStatusCheckSucceeded;
  String? lastStatusCheckMessage;
  String? lastStatusCheckStatus;
  int successfulStatusChecks = 0;
  int failedStatusChecks = 0;

  Timer? _pollTimer;
  bool _pollInFlight = false;
  int _actionEpoch = 0;
  bool _disposed = false;

  bool get hasParticipantIdentity => _participantIdentity.isNotEmpty;

  bool get canStart =>
      canControl &&
      hasParticipantIdentity &&
      !loading &&
      (_state == null ? true : _state!.canStart);

  bool get canStop =>
      canControl &&
      hasParticipantIdentity &&
      !loading &&
      (_state?.canStop ?? false);

  bool get isPending => _state?.isPending ?? false;

  /// Vrai tant que l'enregistrement du participant est actif
  /// (`starting`, `recording`, `EGRESS_STARTING`, `EGRESS_ACTIVE`).
  bool get isRecording => _state?.isActive ?? false;

  /// Horodatage de début de l'enregistrement actif (serveur ou détection locale).
  DateTime? get activeStartedAt =>
      isRecording ? (_state?.startedAt ?? _activeSince) : null;

  /// Durée écoulée de l'enregistrement actif.
  Duration get activeDuration {
    final started = activeStartedAt;
    if (started == null) return Duration.zero;
    final diff = DateTime.now().difference(started);
    return diff.isNegative ? Duration.zero : diff;
  }

  static String formatDuration(Duration duration) {
    final safe = duration.isNegative ? Duration.zero : duration;
    final hours = safe.inHours;
    final minutes = safe.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = safe.inSeconds.remainder(60).toString().padLeft(2, '0');
    if (hours > 0) {
      final hh = hours.toString().padLeft(2, '0');
      return '$hh:$minutes:$seconds';
    }
    return '$minutes:$seconds';
  }

  String get operationLabel => switch (operation) {
    'start' => 'Démarrage…',
    'stop' => 'Arrêt…',
    _ => 'Actualisation…',
  };

  String get pendingLabel => 'Arrêt…';

  /// Raison lisible quand [canStart] est faux.
  String? get startBlockReason {
    if (!canControl) {
      return 'Seule la personne filmée peut démarrer son enregistrement.';
    }
    if (!hasParticipantIdentity) {
      return 'Identité LiveKit indisponible. Patientez un instant.';
    }
    if (loading) return 'Une opération d\'enregistrement est déjà en cours.';
    if (_state != null && !_state!.canStart) {
      if (_state!.isActive) return 'Enregistrement déjà en cours';
      return 'L\'enregistrement ne peut pas démarrer (${_state!.label}).';
    }
    return null;
  }

  /// Raison lisible quand [canStop] est faux.
  String? get stopBlockReason {
    if (!canControl) {
      return 'Vous n\'êtes pas autorisé à contrôler cet enregistrement.';
    }
    if (!hasParticipantIdentity) {
      return 'Identité LiveKit indisponible.';
    }
    if (loading) return 'Une opération d\'enregistrement est déjà en cours.';
    if (_state == null || !_state!.canStop) {
      return 'Aucun enregistrement en cours';
    }
    return null;
  }

  void startPolling() {
    if (_disposed || !autoPoll) return;
    _pollTimer ??= Timer.periodic(
      pollInterval,
      (_) => unawaited(load(silent: true)),
    );
  }

  void stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  Future<void> load({
    bool silent = false,
    bool clearErrorOnSuccess = true,
  }) async {
    if (_disposed || _pollInFlight || loading) {
      return;
    }
    _pollInFlight = true;
    final epochAtStart = _actionEpoch;
    if (!silent) {
      loading = true;
      error = null;
      _notify();
    }
    debugPrint(
      '[Recording] load room=$roomName participant=$_participantIdentity '
      'silent=$silent',
    );

    try {
      final recordings = await _api.fetchRecordings(roomName);
      if (_disposed || epochAtStart != _actionEpoch) return;

      final next = _selectOwnRecording(recordings);
      state = next;
      lastStatusCheckAt = DateTime.now();
      lastStatusCheckSucceeded = true;
      lastStatusCheckStatus = next.rawStatus;
      lastStatusCheckMessage = 'Réponse API reçue';
      successfulStatusChecks++;
      if (clearErrorOnSuccess) error = null;
      debugPrint(
        '[Recording] load OK room=$roomName status=${next.rawStatus} '
        'normalized=${next.status} active=${next.isActive} '
        'participant=${next.participantIdentity}',
      );
    } on ApiException catch (exception, stack) {
      if (_disposed || epochAtStart != _actionEpoch) return;
      if (!silent) {
        error = _errorMessage(exception, operation: 'load');
      }
      lastStatusCheckAt = DateTime.now();
      lastStatusCheckSucceeded = false;
      failedStatusChecks++;
      lastStatusCheckMessage = exception.statusCode == 0
          ? exception.message
          : 'HTTP ${exception.statusCode}: ${exception.message}';
      debugPrint(
        '[Recording] load FAILED room=$roomName HTTP=${exception.statusCode} '
        'message=${exception.message} detail=${exception.detail}',
      );
      debugPrintStack(stackTrace: stack);
      if (exception.isUnauthorized) {
        await _auth.signOut();
      }
    } catch (err, stack) {
      if (_disposed || epochAtStart != _actionEpoch) return;
      if (!silent) {
        error = 'Impossible de récupérer l\'état de l\'enregistrement.';
      }
      lastStatusCheckAt = DateTime.now();
      lastStatusCheckSucceeded = false;
      failedStatusChecks++;
      lastStatusCheckMessage = err.toString();
      debugPrint('[Recording] load FAILED room=$roomName error=$err');
      debugPrintStack(stackTrace: stack);
    } finally {
      _pollInFlight = false;
      if (!silent) loading = false;
      startPolling();
      _notify();
    }
  }

  RecordingState _selectOwnRecording(List<RecordingState> recordings) {
    final matching = _participantIdentity.isEmpty
        ? recordings
        : recordings
              .where(
                (r) =>
                    r.participantIdentity == null ||
                    r.participantIdentity!.isEmpty ||
                    r.participantIdentity == _participantIdentity,
              )
              .toList();

    for (var i = matching.length - 1; i >= 0; i--) {
      if (matching[i].isActive) return matching[i];
    }
    for (var i = matching.length - 1; i >= 0; i--) {
      if (matching[i].isStopping) return matching[i];
    }
    if (matching.isNotEmpty) {
      return matching.last;
    }
    return RecordingState.notStarted(
      roomName: roomName,
      participantIdentity: _participantIdentity.isEmpty
          ? null
          : _participantIdentity,
    );
  }

  Future<bool> start() async {
    if (!canStart) {
      final reason = startBlockReason;
      if (reason != null) {
        error = reason;
        _notify();
      }
      debugPrint(
        '[Recording] start BLOQUÉ room=$roomName '
        'participant=$_participantIdentity canControl=$canControl '
        'loading=$loading status=${_state?.rawStatus} '
        'reason=${reason ?? 'inconnue'}',
      );
      return false;
    }
    final targetParticipant = _participantIdentity;
    debugPrint(
      '[Recording] start room=$roomName participant=$targetParticipant',
    );
    return _run(
      'start',
      () => _api.requestStartRecording(
        roomName,
        participant: targetParticipant,
      ),
    );
  }

  Future<bool> stop({String? participant}) async {
    final targetParticipant = (participant ?? _participantIdentity).trim();
    if (targetParticipant.isEmpty || loading || !canControl) {
      final reason = stopBlockReason;
      if (reason != null) {
        error = reason;
        _notify();
      }
      debugPrint(
        '[Recording] stop BLOQUÉ room=$roomName '
        'participant=$targetParticipant canControl=$canControl '
        'loading=$loading status=${_state?.rawStatus} '
        'reason=${reason ?? 'inconnue'}',
      );
      return false;
    }
    if (participant == null && !canStop) {
      final reason = stopBlockReason;
      if (reason != null) {
        error = reason;
        _notify();
      }
      debugPrint(
        '[Recording] stop BLOQUÉ room=$roomName '
        'participant=$targetParticipant status=${_state?.rawStatus} '
        'reason=${reason ?? 'inconnue'}',
      );
      return false;
    }
    debugPrint(
      '[Recording] stop room=$roomName participant=$targetParticipant',
    );
    return _run(
      'stop',
      () => _api.requestStopRecording(roomName, participant: targetParticipant),
    );
  }

  Future<bool> _run(
    String op,
    Future<RecordingState> Function() action,
  ) async {
    _actionEpoch++;
    loading = true;
    operation = op;
    error = null;
    _notify();

    var success = false;
    var refreshAfterError = false;
    String? preservedError;
    try {
      final result = await action();
      state = result;
      success = true;
      debugPrint(
        '[Recording] $op OK room=$roomName '
        'participant=${result.participantIdentity} '
        'status=${result.rawStatus} normalized=${result.status} '
        'egress=${result.egressId}',
      );
    } on ApiException catch (exception, stack) {
      preservedError = _errorMessage(exception, operation: op);
      error = preservedError;
      refreshAfterError = exception.isConflict || exception.statusCode == 0;
      debugPrint(
        '[Recording] $op FAILED room=$roomName '
        'HTTP=${exception.statusCode} message=$preservedError '
        'detail=${exception.detail}',
      );
      debugPrintStack(stackTrace: stack);
      if (exception.isUnauthorized) {
        await _auth.signOut();
      }
    } catch (err, stack) {
      preservedError = 'Opération d\'enregistrement impossible.';
      error = preservedError;
      debugPrint('[Recording] $op FAILED room=$roomName error=$err');
      debugPrintStack(stackTrace: stack);
    } finally {
      loading = false;
      operation = null;
      startPolling();
      _notify();
    }

    if (refreshAfterError && !_disposed) {
      await load(silent: true, clearErrorOnSuccess: false);
      if (preservedError != null && !_disposed) {
        error = preservedError;
        _notify();
      }
    }
    return success;
  }

  static String messageForApiException(
    ApiException exception, {
    String? operation,
  }) {
    switch (exception.statusCode) {
      case 502:
        return 'Activez votre caméra';
      case 409:
        if (operation == 'stop') {
          return 'Aucun enregistrement en cours';
        }
        return 'Enregistrement déjà en cours';
      case 403:
        if (operation == 'start') {
          return 'Action non autorisée : seule la personne filmée peut démarrer son enregistrement.';
        }
        return 'Vous n\'êtes pas autorisé à effectuer cette action.';
      case 422:
        return 'Identifiant du participant manquant ou invalide.';
      default:
        return exception.message;
    }
  }

  String _errorMessage(ApiException exception, {String? operation}) =>
      messageForApiException(exception, operation: operation);

  void _syncActiveTimestamp(RecordingState? next) {
    if (next == null || !next.isActive) {
      _activeSince = null;
      return;
    }
    if (next.startedAt != null) {
      _activeSince = next.startedAt;
    } else {
      _activeSince ??= DateTime.now();
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    stopPolling();
    super.dispose();
  }
}
