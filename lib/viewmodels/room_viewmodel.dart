import 'dart:async';
import 'dart:convert';
import 'dart:ui' show AppLifecycleState;
import 'package:flutter/foundation.dart'
    show ChangeNotifier, ValueListenable, debugPrint;
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:livekit_client/livekit_client.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../core/account_controller.dart';
import '../core/athletic_haptics.dart';
import '../core/auth_service.dart';
import '../core/beep_service.dart';
import '../core/ble_sensor_service.dart';
import '../core/ble_telemetry_service.dart';
import '../core/call_foreground_service.dart';
import '../core/pip_service.dart';
import '../data/ball_marker.dart';
import '../data/glasses_message.dart';
import '../data/recording_state.dart';
import '../data/remote_posture.dart';
import '../data/remote_telemetry.dart';
import '../data/telemetry_codec.dart';
import '../data/user_role.dart';
import '../presentation/widgets/participant_info.dart';
import '../utils.dart';
import 'controls_viewmodel.dart';
import 'marker_controller.dart';
import 'pose_detection_viewmodel.dart';
import 'room/engo_status_reporter.dart';
import 'room/participant_track_manager.dart';
import 'room/room_telemetry_coordinator.dart';

/// Orchestrateur de session sportive LiveKit :
/// - Coordonne les flux participants via [ParticipantTrackManager].
/// - Coordonne la télémétrie locale, GPS et capteurs via [RoomTelemetryCoordinator].
/// - Intègre la détection de pose [PoseDetectionViewModel], les contrôles média [ControlsViewModel]
///   et les repères tactiques [MarkerController].
class RoomViewModel extends ChangeNotifier {
  // ── Services & Sub-viewmodels ──
  final BleTelemetryService bleService;
  final BleSensorService sensorService;
  final PoseDetectionViewModel poseViewModel;
  final ControlsViewModel controlsViewModel;
  final MarkerController markers;

  late final RoomTelemetryCoordinator _telemetryCoordinator;
  late final ParticipantTrackManager _trackManager;
  late final EngoStatusReporter _engoStatusReporter;

  // ── Callbacks & lifecycle ──
  void Function(DisconnectReason? reason)? _onDisconnected;
  void Function(RecordingRequestMessage request)? _onRecordingRequest;
  bool _disposed = false;

  // ── Room references ──
  Room? _room;
  EventsListener<RoomEvent>? _listener;
  UserRole _role = UserRole.trainee;
  Map<String, String> _knownParticipantNames = const {};

  RoomViewModel({
    BleTelemetryService? bleService,
    BleSensorService? sensorService,
    PoseDetectionViewModel? poseViewModel,
    ControlsViewModel? controlsViewModel,
    MarkerController? markers,
  }) : bleService = bleService ?? BleTelemetryService(),
       sensorService = sensorService ?? BleSensorService(),
       poseViewModel = poseViewModel ?? PoseDetectionViewModel(),
       controlsViewModel = controlsViewModel ?? ControlsViewModel(),
       markers = markers ?? MarkerController() {
    _trackManager = ParticipantTrackManager(onStateChanged: _notifySafe);
    _telemetryCoordinator = RoomTelemetryCoordinator(
      bleService: this.bleService,
      sensorService: this.sensorService,
      onTelemetryUpdated: _notifySafe,
      onLocalTelemetryChanged: (tel) {
        final localId = _room?.localParticipant?.identity;
        if (localId != null) {
          _trackManager.setTelemetryFor(localId, tel);
        }
      },
    );
    _engoStatusReporter = EngoStatusReporter(bleService: this.bleService);
    this.bleService.onChronoCompleted = () {
      unawaited(BeepService.beep());
    };
    this.bleService.onOverlayDismissed =
        _telemetryCoordinator.resetGlassesTimer;
  }

  // ── Getters délégués ──
  Room? get room => _room;
  EventsListener<RoomEvent>? get listener => _listener;
  UserRole get role => _role;

  List<ParticipantTrack> get participantTracks => _trackManager.participantTracks;
  ParticipantTrack? get primaryTrack => _trackManager.primaryTrack;
  List<ParticipantTrack> get secondaryTracks => _trackManager.secondaryTracks;

  int? get sensorHeartRate => _telemetryCoordinator.sensorHeartRate;
  int? get sensorCadence => _telemetryCoordinator.sensorCadence;
  SportMetrics? get bleMetrics => _telemetryCoordinator.bleMetrics;
  double get totalDistanceMiles => _telemetryCoordinator.totalDistanceMiles;
  double get totalDistanceKm => _telemetryCoordinator.totalDistanceKm;

  bool get showPosePip => _trackManager.showPosePip;
  bool get showPosture => _trackManager.showPosture;
  ValueListenable<bool> get showPostureListenable => _trackManager.showPostureListenable;
  ValueListenable<PoseModelVariant> get poseModelVariantListenable =>
      poseViewModel.modelVariantListenable;
  Future<void> togglePoseModelVariant() => poseViewModel.toggleModelVariant();
  ValueListenable<List<BallMarker>> get markerListenable => markers.listenable;
  String? get selectedParticipantIdentity => _trackManager.selectedParticipantIdentity;
  bool get showSideSheet => _trackManager.showSideSheet;

  RemoteTelemetry get localTelemetry => _telemetryCoordinator.buildLocalTelemetry(_role);

  ValueListenable<RemoteTelemetry?> telemetryListenableFor(String identity) =>
      _trackManager.telemetryListenableFor(identity);

  void _notifySafe() {
    if (!_disposed) notifyListeners();
  }

  void onAppLifecycleStateChanged(AppLifecycleState state) {
    final isBackground =
        state == AppLifecycleState.paused || state == AppLifecycleState.hidden;
    if (isBackground && !PipService.isInPip.value) {
      poseViewModel.pause();
    } else if (state == AppLifecycleState.resumed && showPosture) {
      poseViewModel.resume();
    }
  }

  void togglePosePip() => _trackManager.togglePosePip();

  /// Active ou désactive simultanément l'affichage du squelette et la détection de posture.
  void togglePosture() {
    _trackManager.togglePosture();
    if (showPosture) {
      final currentRoom = _room;
      if (_role.isTrainee && currentRoom != null) {
        _updatePoseDestinations();
        poseViewModel.start(currentRoom);
      }
    } else {
      poseViewModel.stop();
    }
    _notifySafe();
  }

  void selectParticipant(String? identity) => _trackManager.selectParticipant(identity);
  void closeSideSheet() => _trackManager.closeSideSheet();
  void setPrimaryTrack(ParticipantTrack track) => _trackManager.setPrimaryTrack(track);

  bool switchToNextParticipant() => _trackManager.switchToNextParticipant();
  bool switchToPreviousParticipant() => _trackManager.switchToPreviousParticipant();

  void togglePostureVisibility(String participantIdentity) {
    _trackManager.togglePostureVisibility(participantIdentity, _sortParticipants);
  }

  bool isPostureVisible(String participantIdentity) =>
      _trackManager.isPostureVisible(participantIdentity);

  RemotePosture? posturesForParticipant(Participant participant) =>
      _trackManager.posturesForParticipant(participant);

  RemoteTelemetry? telemetryForParticipant(Participant participant) =>
      _trackManager.telemetryForParticipant(participant);

  /// Résout le nom lisible d'un participant LiveKit en conservant son
  /// `identity` (UID Firebase ou `uid:web`) comme identifiant technique.
  String displayNameForParticipant(Participant participant) {
    final baseUid = baseUidForIdentity(participant.identity);
    String? fallbackName;

    final account = AccountController.instance;
    final isLocal =
        participant is LocalParticipant ||
        (account.uid.isNotEmpty && baseUid == account.uid);
    if (isLocal) {
      final accountName = account.displayName.trim();
      fallbackName = accountName.isNotEmpty
          ? accountName
          : AuthService.instance.displayName;
    } else if (baseUid.isNotEmpty) {
      final lobbyName = _knownParticipantNames[baseUid]?.trim();
      if (lobbyName != null && lobbyName.isNotEmpty) {
        fallbackName = lobbyName;
      } else {
        for (final membership in account.memberships) {
          for (final coach in membership.coaches) {
            if (coach.uid == baseUid && coach.name.trim().isNotEmpty) {
              fallbackName = coach.name.trim();
              break;
            }
          }
          if (fallbackName != null) break;
        }
      }
    }

    return displayNameFromIdentityAndName(
      identity: participant.identity,
      name: participant.name,
      fallbackName: fallbackName,
    );
  }

  // ── Initialisation ──
  Future<void> init(
    Room room,
    EventsListener<RoomEvent> listener, {
    UserRole role = UserRole.trainee,
    Map<String, String> knownParticipantNames = const {},
    void Function(DisconnectReason? reason)? onDisconnected,
    void Function(RecordingRequestMessage request)? onRecordingRequest,
  }) async {
    if (_disposed) return;
    _room = room;
    _listener = listener;
    _role = role;
    _knownParticipantNames = Map<String, String>.unmodifiable(
      knownParticipantNames,
    );
    _onDisconnected = onDisconnected;
    _onRecordingRequest = onRecordingRequest;

    unawaited(WakelockPlus.enable());

    CallForegroundService.setOnEndCall(() {
      unawaited(room.disconnect());
    });
    final localParticipant = room.localParticipant;
    final foregroundUsername = localParticipant != null
        ? displayNameForParticipant(localParticipant)
        : (AccountController.instance.displayName.trim().isNotEmpty
              ? AccountController.instance.displayName.trim()
              : AuthService.instance.displayName);
    unawaited(CallForegroundService.start(
      roomName: room.name ?? '',
      username: foregroundUsername,
    ));

    controlsViewModel.init(
      participant: room.localParticipant!,
      room: room,
      bleService: bleService,
      sensorService: sensorService,
      onBleConnected: onBleConnected,
      onBleDisconnected: onBleDisconnected,
      onBeforeCameraSwitch: poseViewModel.beginCameraSwitch,
      onAfterCameraSwitch: poseViewModel.endCameraSwitch,
    );

    _setUpListeners();
    _sortParticipants();

    await poseViewModel.init();
    if (_disposed) return;

    _telemetryCoordinator.start(room, _role);
    _engoStatusReporter.start(room: room, role: _role);

    if (_role.isTrainee) {
      _updatePoseDestinations();
      if (showPosture) {
        poseViewModel.start(room);
      }
    }
    _notifySafe();
  }

  void _setUpListeners() {
    final listener = _listener;
    if (listener == null) return;

    listener
      ..on<RoomDisconnectedEvent>((event) {
        debugPrint('🔌 Room disconnected: reason=${event.reason}');
        _engoStatusReporter.stop();
        _telemetryCoordinator.stop();
        markers.clear();
        poseViewModel.stop();
        _onDisconnected?.call(event.reason);
      })
      ..on<RoomReconnectingEvent>((_) => _notifySafe())
      ..on<RoomReconnectedEvent>((_) {
        if (_role.isTrainee) {
          unawaited(_engoStatusReporter.publishNow());
        }
        _notifySafe();
      })
      ..on<LocalTrackPublishedEvent>((_) => _sortParticipants())
      ..on<LocalTrackUnpublishedEvent>((_) => _sortParticipants())
      ..on<TrackPublishedEvent>((_) => _sortParticipants())
      ..on<TrackUnpublishedEvent>((_) => _sortParticipants())
      ..on<TrackSubscribedEvent>((_) => _sortParticipants())
      ..on<TrackUnsubscribedEvent>((_) => _sortParticipants())
      ..on<TrackMutedEvent>((_) => _sortParticipants())
      ..on<TrackUnmutedEvent>((_) => _sortParticipants())
      ..on<ActiveSpeakersChangedEvent>((_) => _sortParticipants())
      ..on<ParticipantConnectedEvent>((event) => _sortParticipants())
      ..on<ParticipantNameUpdatedEvent>((_) => _notifySafe())
      ..on<ParticipantDisconnectedEvent>((event) {
        final identity = event.participant.identity;
        _trackManager.removeParticipant(identity);
        _updatePoseDestinations();
        _sortParticipants();
      })
      ..on<DataReceivedEvent>((event) {
        final participant = event.participant;
        if (participant == null) return;

        if (event.topic == 'marker') {
          _handleMarker(event.data);
          return;
        }

        if (event.topic == 'correction' || event.topic == 'posture_correction') {
          _handlePostureCorrection(event.data);
          return;
        }

        if (event.topic == kEngoMessageTopic) {
          _handleGlassesMessage(event.data);
          return;
        }

        if (event.topic == kRecordingRequestTopic) {
          _handleRecordingRequest(participant, event.data, event.topic);
          return;
        }

        if (event.topic == 'telemetry') {
          final telemetry = TelemetryCodec.decode(event.data, receivedAt: DateTime.now());
          if (telemetry != null) {
            _updateRemoteTelemetry(participant.identity, telemetry);
            return;
          }
        }

        try {
          final decoded = utf8.decode(event.data);
          _handleIncomingData(participant, decoded, event.topic);
        } catch (err) {
          debugPrint('Failed to decode data: $err');
        }
      });
  }

  void _handleRecordingRequest(
    Participant participant,
    List<int> data,
    String? topic,
  ) {
    if (_role.isCoach) return;
    final request = RecordingRequestMessage.tryParseBytes(
      data,
      senderIdentity: participant.identity,
      topic: topic,
    );
    if (request == null) {
      debugPrint(
        '[Recording] recording_request invalide ignoré '
        'from=${participant.identity}',
      );
      return;
    }
    debugPrint(
      '[Recording] recording_request reçu id=${request.id} '
      'from=${request.senderIdentity} ts=${request.ts}',
    );
    unawaited(HapticFeedback.mediumImpact());
    _onRecordingRequest?.call(request);
  }

  Future<bool> sendRecordingResponse({
    required String requestId,
    required bool accepted,
    required String destinationIdentity,
  }) async {
    final local = _room?.localParticipant;
    final target = destinationIdentity.trim();
    final trimmedId = requestId.trim();
    if (local == null || target.isEmpty || trimmedId.isEmpty) {
      return false;
    }
    final bytes = RecordingResponseMessage(
      requestId: trimmedId,
      accepted: accepted,
    ).toUtf8Bytes();
    try {
      await local.publishData(
        bytes,
        reliable: true,
        topic: kRecordingResponseTopic,
        destinationIdentities: <String>[target],
      );
      debugPrint(
        '[Recording] recording_response publié request_id=$trimmedId '
        'accepted=$accepted to=$target',
      );
      return true;
    } catch (error) {
      debugPrint(
        '[Recording] Échec publication recording_response '
        'request_id=$trimmedId to=$target error=$error',
      );
      return false;
    }
  }

  void _handleGlassesMessage(Object? data) {
    if (!_role.isTrainee) return;
    final message = GlassesMessage.tryParse(data);
    if (message == null) return;

    switch (message) {
      case GlassesTextMessage():
        unawaited(HapticFeedback.mediumImpact());
        final lines = wrapGlassesText(toGlassesAscii(message.text));
        unawaited(
          bleService.showMessage(lines, message.ttl).then((shown) {
            if (!shown) return;
            unawaited(BeepService.beep());
          }),
        );
      case GlassesIconMessage():
        unawaited(HapticFeedback.mediumImpact());
        unawaited(
          bleService.showIcon(message.icon, message.ttl).then((shown) {
            if (!shown) return;
            unawaited(BeepService.beep());
          }),
        );
      case GlassesChronoMessage():
        unawaited(
          bleService.handleChronoMessage(message).then((applied) {
            if (!applied) return;
            unawaited(HapticFeedback.lightImpact());
          }),
        );
    }
  }

  void _handleMarker(Object? data) {
    if (!_role.isTrainee) return;
    final marker = BallMarker.tryParse(data, receivedAt: DateTime.now());
    if (marker == null) return;
    unawaited(AthleticHaptics.coachingDoublePulse());
    markers.add(marker);
  }

  void _handlePostureCorrection(Object? data) {
    if (!_role.isTrainee) return;
    unawaited(AthleticHaptics.coachingDoublePulse());
  }

  void _handleIncomingData(
    Participant? participant,
    String decoded,
    String? topic,
  ) {
    if (participant == null) return;
    try {
      final data = jsonDecode(decoded);
      if (data is! Map) return;
      final map = Map<String, dynamic>.from(data);

      if (topic == kRecordingRequestTopic ||
          map['type'] == kRecordingRequestTopic) {
        if (!_role.isCoach) {
          final request = RecordingRequestMessage.tryParseJson(
            decoded,
            senderIdentity: participant.identity,
            topic: topic,
          );
          if (request != null) {
            unawaited(HapticFeedback.mediumImpact());
            _onRecordingRequest?.call(request);
          }
        }
        return;
      }

      if (topic == 'telemetry' || map['type'] == 'telemetry') {
        final telemetry = RemoteTelemetry.tryParse(map);
        if (telemetry != null) {
          _updateRemoteTelemetry(participant.identity, telemetry);
        }
        return;
      }
    } catch (error) {
      debugPrint('⚠️ Invalid incoming data: $error');
    }
  }

  void _updateRemoteTelemetry(String identity, RemoteTelemetry telemetry) {
    final prevRole = _trackManager.remoteTelemetryMap[identity]?.role;
    _trackManager.updateRemoteTelemetry(identity, telemetry);
    if (prevRole != telemetry.role) {
      _updatePoseDestinations();
    }
  }

  void _updatePoseDestinations() {
    if (!_role.isTrainee) return;
    final coaches = <String>[
      for (final entry in _trackManager.remoteTelemetryMap.entries)
        if (UserRole.fromWire(entry.value.role).isCoach) entry.key,
    ];
    poseViewModel.setDestinationIdentities(coaches);
  }

  void _sortParticipants() {
    _trackManager.sortParticipants(
      room: _room,
      localTelemetry: localTelemetry,
      poseFrameNotifier: poseViewModel.frameNotifier,
      markerListenable: markerListenable,
      role: _role,
    );
  }

  void onBleConnected() {
    unawaited(HapticFeedback.mediumImpact());
    _telemetryCoordinator.onBleConnected();
  }

  void onBleDisconnected() {
    _telemetryCoordinator.onBleDisconnected();
  }

  // ── Nettoyage ──
  @override
  void dispose() {
    _disposed = true;
    unawaited(WakelockPlus.disable());
    CallForegroundService.setOnEndCall(null);
    unawaited(CallForegroundService.stop());
    _engoStatusReporter.dispose();
    bleService.onChronoCompleted = null;
    bleService.onOverlayDismissed = null;
    _telemetryCoordinator.dispose();
    unawaited(bleService.dispose());
    unawaited(sensorService.dispose());
    poseViewModel.dispose();
    controlsViewModel.dispose();
    markers.dispose();
    _trackManager.dispose();
    unawaited(_listener?.dispose());
    unawaited(_room?.dispose());
    super.dispose();
  }
}
