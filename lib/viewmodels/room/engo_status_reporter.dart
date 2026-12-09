import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:livekit_client/livekit_client.dart';

import '../../core/ble_telemetry_service.dart';
import '../../data/glasses_message.dart';
import '../../data/user_role.dart';

typedef EngoStatusDataPublisher =
    Future<void> Function(
      List<int> bytes, {
      required bool reliable,
      required String topic,
    });

/// Publie l'état de disponibilité de la session lunettes Engo du sportif sur le
/// topic LiveKit `engo_status` (mobile → web) :
/// - À l'entrée dans la room (même si `connected: false`).
/// - À chaque changement d'état de [EngoGlassesDisplayService.isSessionReadyForCoach]
///   (`true` uniquement lorsque les lunettes sont connectées en BLE **et** que
///   la session d'affichage a été démarrée par l'utilisateur).
/// - Périodiquement toutes les [heartbeatInterval] (10 s par défaut) tant que la
///   session LiveKit est active.
/// - Jamais publié côté coach ([UserRole.coach]).
class EngoStatusReporter {
  static const Duration defaultHeartbeatInterval = Duration(seconds: 10);

  EngoStatusReporter({
    required this.bleService,
    this.heartbeatInterval = defaultHeartbeatInterval,
    this.customPublisher,
    this.isRoomConnected,
    int Function()? nowMs,
  }) : _nowMs = nowMs ?? (() => DateTime.now().millisecondsSinceEpoch);

  final BleTelemetryService bleService;
  final Duration heartbeatInterval;
  final EngoStatusDataPublisher? customPublisher;
  final bool Function()? isRoomConnected;
  final int Function() _nowMs;

  Room? _room;
  UserRole _role = UserRole.trainee;
  Timer? _heartbeatTimer;
  StreamSubscription<BleConnectionStatus>? _bleStatusSub;
  bool? _lastPublishedConnected;
  bool _active = false;
  bool _disposed = false;

  bool get isActive => _active;
  bool? get lastPublishedConnected => _lastPublishedConnected;

  /// Démarre l'émission `engo_status` pour [role] (no-op si [role] n'est pas `trainee`).
  void start({Room? room, required UserRole role}) {
    stop();
    if (_disposed || !role.isTrainee) return;

    _room = room;
    _role = role;
    _active = true;

    _bleStatusSub = bleService.connectionStatusStream.listen((_) {
      if (!_active || !_role.isTrainee) return;
      final current = bleService.isSessionReadyForCoach;
      if (_lastPublishedConnected != current) {
        unawaited(publishNow());
      }
    });

    unawaited(publishNow());

    _heartbeatTimer = Timer.periodic(heartbeatInterval, (_) {
      if (_active && _role.isTrainee) {
        unawaited(publishNow());
      }
    });
  }

  /// Publie immédiatement un message `engo_status` si le rôle est `trainee`
  /// et que la room LiveKit est connectée.
  Future<bool> publishNow() async {
    if (_disposed || !_active || !_role.isTrainee) return false;

    final connectedCheck = isRoomConnected;
    if (connectedCheck != null) {
      if (!connectedCheck()) return false;
    } else {
      final room = _room;
      if (room == null ||
          room.connectionState != ConnectionState.connected ||
          room.localParticipant == null) {
        return false;
      }
    }

    final ready = bleService.isSessionReadyForCoach;
    final bytes = EngoStatusMessage(
      connected: ready,
      ts: _nowMs(),
    ).toUtf8Bytes();

    try {
      final publisher = customPublisher;
      if (publisher != null) {
        await publisher(bytes, reliable: true, topic: kEngoStatusTopic);
      } else {
        await _room!.localParticipant!.publishData(
          bytes,
          reliable: true,
          topic: kEngoStatusTopic,
        );
      }
      _lastPublishedConnected = ready;
      return true;
    } catch (error) {
      debugPrint('⚠️ Échec publication engo_status: $error');
      return false;
    }
  }

  void stop() {
    _active = false;
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _bleStatusSub?.cancel();
    _bleStatusSub = null;
    _lastPublishedConnected = null;
    _room = null;
  }

  void dispose() {
    _disposed = true;
    stop();
  }
}
