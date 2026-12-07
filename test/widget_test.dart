import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:videolog_coach/data/mobile_room.dart';
import 'package:videolog_coach/data/recording_state.dart';

void main() {
  group('RecordingState', () {
    test('normalise les statuts LiveKit bruts et traite starting/recording comme actifs', () {
      for (final raw in const [
        'starting',
        'recording',
        'EGRESS_STARTING',
        'EGRESS_ACTIVE',
      ]) {
        final state = RecordingState.fromJson({
          'room_name': 'session-a',
          'participant_identity': 'athlete-42',
          'status': raw,
          'egress_id': 'egress-1',
          'started_at': '2026-10-25T10:00:00+00:00',
        });

        expect(state.isActive, isTrue, reason: 'status=$raw doit être actif');
        expect(state.canStop, isTrue, reason: 'status=$raw doit être arrêtable');
        expect(state.canStart, isFalse, reason: 'status=$raw ne doit pas être redémarrable');
        expect(state.participantIdentity, 'athlete-42');
      }
    });

    test('considère un enregistrement terminé comme redémarrable', () {
      final completed = RecordingState.fromJson({
        'room_name': 'session-a',
        'status': 'EGRESS_COMPLETE',
      });

      expect(completed.status, 'completed');
      expect(completed.isActive, isFalse);
      expect(completed.isTerminal, isTrue);
      expect(completed.canStart, isTrue);
      expect(completed.canStop, isFalse);
    });

    test('parse les fichiers signés', () {
      final state = RecordingState.fromJson({
        'room_name': 'session-a',
        'status': 'completed',
        'files': [
          {
            'filename': 'session-a/recording.mp4',
            'url':
                'https://minio.videolog.app/recordings/session-a/recording.mp4',
            'size': 1024,
            'duration': 180,
          },
        ],
      });

      expect(state.files, hasLength(1));
      expect(state.files.first.filename, 'session-a/recording.mp4');
      expect(state.files.first.url, contains('minio.videolog.app'));
      expect(state.files.first.sizeBytes, 1024);
    });
  });

  group('Messages LiveKit recording_request / recording_response', () {
    test('parse recording_request et encode recording_response en JSON UTF-8', () {
      final rawBytes = utf8.encode(
        jsonEncode({
          'v': 1,
          'type': 'recording_request',
          'id': 'req-abc-123',
          'ts': 1730000000000,
        }),
      );

      final parsed = RecordingRequestMessage.tryParseBytes(
        rawBytes,
        senderIdentity: 'coach-uid:web',
        topic: kRecordingRequestTopic,
      );
      expect(parsed, isNotNull);
      expect(parsed!.v, 1);
      expect(parsed.id, 'req-abc-123');
      expect(parsed.ts, 1730000000000);
      expect(parsed.senderIdentity, 'coach-uid:web');

      final acceptedBytes = const RecordingResponseMessage(
        requestId: 'req-abc-123',
        accepted: true,
      ).toUtf8Bytes();
      expect(
        jsonDecode(utf8.decode(acceptedBytes)),
        equals({
          'v': 1,
          'request_id': 'req-abc-123',
          'accepted': true,
        }),
      );

      final refusedBytes = const RecordingResponseMessage(
        requestId: 'req-abc-123',
        accepted: false,
      ).toUtf8Bytes();
      expect(
        jsonDecode(utf8.decode(refusedBytes)),
        equals({
          'v': 1,
          'request_id': 'req-abc-123',
          'accepted': false,
        }),
      );
    });
  });

  group('MobileRoom', () {
    test('parse la réponse de /mobile/rooms', () {
      final room = MobileRoom.fromJson({
        'room_name': 'session-2026-10-25-a',
        'count': 2,
        'recording': true,
        'recording_status': 'recording',
        'created_at': '2026-10-25T10:00:00+00:00',
        'updated_at': '2026-10-25T10:05:00+00:00',
        'can_control_recording': true,
      });

      expect(room.name, 'session-2026-10-25-a');
      expect(room.participantCount, 2);
      expect(room.isRecording, isTrue);
      expect(room.canControlRecording, isTrue);
      expect(room.recordingLabel, 'Enregistrement');
      expect(room.updatedAt, isNotNull);
    });

    test('accepte le champ name en repli', () {
      final room = MobileRoom.fromJson({'name': 'session-fallback'});

      expect(room.name, 'session-fallback');
    });
  });
}
