import 'dart:convert';
import 'dart:typed_data';

const String kRecordingRequestTopic = 'recording_request';
const String kRecordingResponseTopic = 'recording_response';

/// État d'un enregistrement vidéo individuel (Egress par participant) dans une room.
///
/// Un enregistrement est considéré comme actif si son statut brut appartient à :
/// `{"starting", "recording", "EGRESS_STARTING", "EGRESS_ACTIVE"}`.
class RecordingState {
  const RecordingState({
    required this.roomName,
    required this.rawStatus,
    this.participantIdentity,
    this.egressId,
    this.startedAt,
    this.endedAt,
    this.maxDurationSeconds,
    this.error,
    this.files = const [],
  });

  factory RecordingState.notStarted({
    required String roomName,
    String? participantIdentity,
  }) {
    return RecordingState(
      roomName: roomName,
      rawStatus: _notStarted,
      participantIdentity: participantIdentity,
    );
  }

  final String roomName;
  final String rawStatus;
  final String? participantIdentity;
  final String? egressId;
  final DateTime? startedAt;
  final DateTime? endedAt;
  final int? maxDurationSeconds;
  final String? error;
  final List<RecordingFile> files;

  static const Set<String> activeRawStatuses = <String>{
    'starting',
    'recording',
    'EGRESS_STARTING',
    'EGRESS_ACTIVE',
  };

  factory RecordingState.fromJson(Map<String, dynamic> json) {
    final rawParticipant =
        (json['participant_identity'] as String?) ??
        (json['participant'] as String?);
    return RecordingState(
      roomName: (json['room_name'] as String?) ?? '',
      rawStatus: (json['status'] as String?) ?? _notStarted,
      participantIdentity:
          (rawParticipant != null && rawParticipant.trim().isNotEmpty)
          ? rawParticipant.trim()
          : null,
      egressId: json['egress_id'] as String?,
      startedAt: _parseDate(json['started_at']),
      endedAt: _parseDate(json['ended_at']),
      maxDurationSeconds: _parseIntValue(json['max_duration_seconds']),
      error: json['error'] as String?,
      files: (json['files'] as List<dynamic>? ?? const [])
          .whereType<Map>()
          .map(
            (item) => RecordingFile.fromJson(Map<String, dynamic>.from(item)),
          )
          .toList(),
    );
  }

  static DateTime? _parseDate(Object? value) {
    if (value is! String || value.isEmpty) return null;
    return DateTime.tryParse(value);
  }

  /// Statut normalisé, quel que soit le format renvoyé par le serveur.
  String get status {
    switch (rawStatus) {
      case 'EGRESS_STARTING':
        return _starting;
      case 'EGRESS_ACTIVE':
        return _recording;
      case 'EGRESS_ENDING':
        return _stopping;
      case 'EGRESS_COMPLETE':
        return _completed;
      case 'EGRESS_FAILED':
        return _failed;
      case 'EGRESS_ABORTED':
        return _stopped;
      default:
        return rawStatus;
    }
  }

  static const _notStarted = 'not_started';
  static const _starting = 'starting';
  static const _recording = 'recording';
  static const _stopping = 'stopping';
  static const _completed = 'completed';
  static const _failed = 'failed';
  static const _stopped = 'stopped';

  bool get isNotStarted => status == _notStarted;

  bool get isStarting => status == _starting;

  bool get isRecording => status == _recording;

  bool get isStopping => status == _stopping;

  /// Actif dès que `status ∈ {"starting", "recording", "EGRESS_STARTING", "EGRESS_ACTIVE"}`.
  bool get isActive =>
      activeRawStatuses.contains(rawStatus) || isStarting || isRecording;

  bool get isPending => isStopping;

  bool get isTerminal =>
      status == _completed || status == _failed || status == _stopped;

  bool get canStart => !isActive && !isStopping;

  bool get canStop => isActive;

  String get label {
    switch (status) {
      case _notStarted:
        return 'Non démarré';
      case _starting:
        return 'Démarrage…';
      case _recording:
        return 'Enregistrement';
      case _stopping:
        return 'Arrêt…';
      case _completed:
        return 'Terminé';
      case _failed:
        return 'Échec';
      case _stopped:
        return 'Arrêté';
      default:
        return rawStatus;
    }
  }

  /// Libellé pour un statut brut, utilisable sans instance (liste des rooms).
  static String labelFor(String rawStatus) {
    return RecordingState(roomName: '', rawStatus: rawStatus).label;
  }

  static bool isActiveStatus(String rawStatus) =>
      RecordingState(roomName: '', rawStatus: rawStatus).isActive;

  static bool isPendingStatus(String rawStatus) =>
      RecordingState(roomName: '', rawStatus: rawStatus).isPending;
}

/// Demande d'enregistrement envoyée par le coach sur le topic `recording_request`.
/// Format : `{"v":1,"type":"recording_request","id":"<id>","ts":<ms>}`.
class RecordingRequestMessage {
  const RecordingRequestMessage({
    required this.id,
    required this.senderIdentity,
    this.v = 1,
    this.ts,
  });

  final int v;
  final String id;
  final int? ts;
  final String senderIdentity;

  static RecordingRequestMessage? tryParseBytes(
    List<int> bytes, {
    required String senderIdentity,
    String? topic,
  }) {
    try {
      final decoded = utf8.decode(bytes);
      return tryParseJson(
        decoded,
        senderIdentity: senderIdentity,
        topic: topic,
      );
    } catch (_) {
      return null;
    }
  }

  static RecordingRequestMessage? tryParseJson(
    String rawJson, {
    required String senderIdentity,
    String? topic,
  }) {
    final trimmedSender = senderIdentity.trim();
    if (trimmedSender.isEmpty) return null;
    if (topic != null &&
        topic.isNotEmpty &&
        topic != kRecordingRequestTopic) {
      return null;
    }

    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map) return null;
      final map = Map<String, dynamic>.from(decoded);
      final type = map['type'] as String?;
      if (type != null && type != kRecordingRequestTopic) {
        return null;
      }
      if (topic != kRecordingRequestTopic && type != kRecordingRequestTopic) {
        return null;
      }
      final id = (map['id'] as String?)?.trim() ?? '';
      if (id.isEmpty) return null;

      return RecordingRequestMessage(
        v: _parseIntValue(map['v']) ?? 1,
        id: id,
        ts: _parseIntValue(map['ts']),
        senderIdentity: trimmedSender,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Réponse du sportif envoyée au coach sur le topic `recording_response`.
/// Format : `{"v":1,"request_id":"<id>","accepted":true|false}`.
class RecordingResponseMessage {
  const RecordingResponseMessage({
    required this.requestId,
    required this.accepted,
    this.v = 1,
  });

  final int v;
  final String requestId;
  final bool accepted;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'v': v,
    'request_id': requestId,
    'accepted': accepted,
  };

  Uint8List toUtf8Bytes() => Uint8List.fromList(utf8.encode(jsonEncode(toJson())));
}

int? _parseIntValue(Object? value) {
  final number = _parseNumber(value);
  return number?.toInt();
}

double? _parseDoubleValue(Object? value) {
  final number = _parseNumber(value);
  return number?.toDouble();
}

num? _parseNumber(Object? value) {
  if (value is num) return value;
  if (value is String) return num.tryParse(value.trim());
  return null;
}

class RecordingFile {
  const RecordingFile({
    required this.filename,
    this.url,
    this.sizeBytes = 0,
    this.durationSeconds = 0,
  });

  final String filename;
  final String? url;
  final int sizeBytes;
  final double durationSeconds;

  factory RecordingFile.fromJson(Map<String, dynamic> json) {
    return RecordingFile(
      filename: (json['filename'] as String?) ?? '',
      url: (json['url'] as String?) ?? (json['minio_url'] as String?),
      sizeBytes: _parseIntValue(json['size']) ?? 0,
      durationSeconds: _parseDoubleValue(json['duration']) ?? 0,
    );
  }
}
