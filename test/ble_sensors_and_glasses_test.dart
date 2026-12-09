import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:videolog_coach/core/ble_sensor_service.dart';
import 'package:videolog_coach/core/ble_telemetry_service.dart';
import 'package:videolog_coach/data/athlete_profile.dart';
import 'package:videolog_coach/data/glasses_chrono.dart';
import 'package:videolog_coach/data/glasses_message.dart';
import 'package:videolog_coach/data/user_role.dart';
import 'package:videolog_coach/viewmodels/room/engo_status_reporter.dart';
import 'package:videolog_coach/viewmodels/room/room_telemetry_coordinator.dart';

Position _pos({
  required double lat,
  required double lng,
  double accuracy = 5.0,
  double speed = 0.0,
  required DateTime timestamp,
}) {
  return Position(
    latitude: lat,
    longitude: lng,
    timestamp: timestamp,
    accuracy: accuracy,
    altitude: 100.0,
    altitudeAccuracy: 3.0,
    heading: 0.0,
    headingAccuracy: 1.0,
    speed: speed,
    speedAccuracy: 0.5,
  );
}

void main() {
  group('BleHeartRateSensor (0x180D / 0x2A37)', () {
    test('décode une fréquence cardiaque UINT8 et UINT16 et émet sur heartRateStream', () async {
      final sensor = BleHeartRateSensor();
      final emitted = <int>[];
      final sub = sensor.heartRateStream.listen(emitted.add);

      // Flag 0x00 -> UINT8 (148 bpm)
      expect(sensor.handleMeasurementBytes([0x00, 148]), 148);
      // Flag 0x01 -> UINT16 LE (260 bpm = 0x0104 -> [0x04, 0x01])
      expect(sensor.handleMeasurementBytes([0x01, 0x04, 0x01]), 260);
      // Trame trop courte ignorée
      expect(sensor.handleMeasurementBytes([0x01, 0x04]), isNull);

      await Future<void>.delayed(Duration.zero);
      expect(emitted, [148, 260]);
      expect(sensor.lastHeartRate, 260);

      await sub.cancel();
      await sensor.dispose();
    });
  });

  group('BleCadenceSpeedSensor (0x1816 / 0x2A5B)', () {
    test('calcule la cadence en RPM à partir des deltas de pédalier et gère le débordement 16 bits', () async {
      final sensor = BleCadenceSpeedSensor();
      final emitted = <int>[];
      final sub = sensor.cadenceStream.listen(emitted.add);

      // Flag 0x02 = Crank Revolution Data present
      // 1re mesure : rev=100, time=1024 (1,0 s) -> amorçage (retourne null)
      expect(
        sensor.handleMeasurementBytes([0x02, 100, 0x00, 0x00, 0x04]),
        isNull,
      );

      // 2e mesure : rev=101 (+1 tour), time=1707 (+683/1024 s ≈ 0,667 s) -> ~90 RPM
      final rpm1 = sensor.handleMeasurementBytes([0x02, 101, 0x00, 0xAB, 0x06]);
      expect(rpm1, 90);

      // Test rollover 16 bits : rev=65535, time=65000 puis rev=0 (+1 tour), time=488 (+1024 ticks = 1,0 s) -> 60 RPM
      sensor.resetCrankState();
      expect(
        sensor.handleMeasurementBytes([0x02, 0xFF, 0xFF, 0xE8, 0xFD]),
        isNull,
      );
      final rpmRollover = sensor.handleMeasurementBytes([
        0x02,
        0x00,
        0x00,
        0xE8,
        0x01,
      ]);
      expect(rpmRollover, 60);

      await Future<void>.delayed(Duration.zero);
      expect(emitted, [90, 60]);

      await sub.cancel();
      await sensor.dispose();
    });
  });

  group('EngoGlassesDisplayService — trames ActiveLook, pictos, chrono & priorités', () {
    test('décode une trame TX de batterie ActiveLook (0x05) et cfgList (0xD3) multi-fragments', () async {
      final service = EngoGlassesDisplayService(
        gattWriter: (_, _) async {},
      );
      final batteries = <int?>[];
      final diagnostics = <String>[];
      final subBat = service.metricsStream.listen((m) => batteries.add(m.battery));
      final subDiag = service.diagnosticStream.listen(diagnostics.add);

      // Trame ActiveLook [0xFF, cmd=0x05, fmt=0x00, len=0x06, battery=82, 0xAA]
      service.handleTxFrameBytes([0xFF, 0x05, 0x00, 0x06, 82, 0xAA]);

      // Trame cfgList (0xD3) avec "ALooK\0" + size(4B) + version=11(4B) + usg=1 + inst=1 + isSystem=1
      final cfgData = <int>[
        ...'ALooK'.codeUnits,
        0x00,
        0x00, 0x01, 0x20, 0x00, // size = 73728
        0x00, 0x00, 0x00, 0x0B, // version = 11
        0x01, // usgCnt
        0x01, // installCnt
        0x01, // isSystem = true
      ];
      final cfgFrame = <int>[0xFF, 0xD3, 0x00, 5 + cfgData.length, ...cfgData, 0xAA];
      // Envoi en 2 fragments BLE
      service.handleTxFrameBytes(cfgFrame.sublist(0, 8));
      service.handleTxFrameBytes(cfgFrame.sublist(8));

      await Future<void>.delayed(Duration.zero);

      expect(batteries, [82]);
      expect(service.lastConfigs, hasLength(1));
      expect(service.lastConfigs.single.name, 'ALooK');
      expect(service.lastConfigs.single.version, 11);
      expect(service.lastConfigs.single.isSystem, isTrue);
      expect(diagnostics.any((d) => d.contains('ALooK')), isTrue);

      await subBat.cancel();
      await subDiag.cancel();
      await service.dispose();
    });

    test('isSessionReadyForCoach vaut true uniquement si connecté ET session démarrée', () async {
      final service = EngoGlassesDisplayService(gattWriter: (_, _) async {});
      expect(service.isSessionReadyForCoach, isFalse);

      // Connecté en BLE mais l'utilisateur n'a pas encore cliqué sur "Commencer la session"
      service.debugConfigureSession(
        deviceId: 'engo-1',
        displaySessionActive: false,
      );
      expect(service.isSessionReadyForCoach, isFalse);

      // Session démarrée
      service.debugConfigureSession(
        deviceId: 'engo-1',
        displaySessionActive: true,
      );
      expect(service.isSessionReadyForCoach, isTrue);

      // Déconnecté
      await service.disconnect();
      expect(service.isSessionReadyForCoach, isFalse);
      await service.dispose();
    });

    test('showIcon envoie imgDisplay (0x42) pour un picto fixe, animDisplay (0x97) pour une animation, et respecte les 500 ms anti-spam', () async {
      final sentFrames = <List<int>>[];
      var now = DateTime.utc(2026, 6, 1, 12, 0, 0);
      final service = EngoGlassesDisplayService(
        gattWriter: (_, bytes) async => sentFrames.add(List<int>.from(bytes)),
        wallClock: () => now,
      )..debugConfigureSession(deviceId: 'engo-1', displaySessionActive: true);

      // 1. Picto statique congrats (img 66, centré à x=112, y=88)
      final shownStatic = await service.showIcon(
        GlassesIcon.congrats,
        const Duration(seconds: 3),
      );
      expect(shownStatic, isTrue);
      expect(
        sentFrames.any(
          (f) =>
              f[1] == 0x42 &&
              f[4] == 66 &&
              f[6] == 112 &&
              f[8] == 88,
        ),
        isTrue,
      );

      // 2. Envoi immédiat (< 500 ms) refusé par l'anti-spam partagé avec showMessage
      now = now.add(const Duration(milliseconds: 200));
      expect(
        await service.showMessage(const ['Bravo'], const Duration(seconds: 2)),
        isFalse,
      );

      // 3. Après >= 500 ms : animation target (anim 10, centrée à x=101, y=78)
      now = now.add(const Duration(milliseconds: 400));
      sentFrames.clear();
      final shownAnim = await service.showIcon(
        GlassesIcon.target,
        const Duration(seconds: 3),
      );
      expect(shownAnim, isTrue);
      expect(
        sentFrames.any(
          (f) =>
              f[1] == 0x97 &&
              f[4] == 1 && // handlerId
              f[5] == 10 && // animId = 10
              f[8] == 0xFF && // repeat infini pendant TTL
              f[10] == 101 && // x centré
              f[12] == 78, // y centré
        ),
        isTrue,
      );

      await service.dispose();
    });

    testWidgets(
      'priorité texte/picto > chrono > HUD : le chrono tourne en tâche de fond pendant un message puis réapparaît à jour',
      (tester) async {
        final sentFrames = <List<int>>[];
        var monoMs = 0;
        var wall = DateTime.utc(2026, 6, 1, 12, 0, 0);
        var completedCount = 0;
        var overlayDismissedCount = 0;

        final chrono = GlassesChrono(nowMs: () => monoMs);
        final service = EngoGlassesDisplayService(
          gattWriter: (_, bytes) async => sentFrames.add(List<int>.from(bytes)),
          chrono: chrono,
          wallClock: () => wall,
        )
          ..onChronoCompleted = (() => completedCount++)
          ..onOverlayDismissed = (() => overlayDismissedCount++)
          ..debugConfigureSession(
            deviceId: 'engo-1',
            displaySessionActive: true,
          );

        // 1. Démarrage d'un décompte de 10 s -> layoutDisplay (0x62, layout 11, "00:10")
        await service.startChrono(GlassesChronoMode.down, valueMs: 10000);

        expect(
          sentFrames.any(
            (f) =>
                f[1] == 0x62 &&
                f[4] == kActiveLookLayoutChronoFull &&
                String.fromCharCodes(f.sublist(5, f.length - 1)) == '00:10',
          ),
          isTrue,
        );

        // 2. Tant que le chrono est actif, le HUD télémétrique est suspendu
        sentFrames.clear();
        await service.displayMetrics(
          'engo-1',
          distanceMiles: 1.5,
          bpm: 150,
          kcal: 120,
          cadence: 85,
        );
        expect(sentFrames, isEmpty);

        // 3. À t = 2 s, un message texte du coach (TTL = 3 s) prend la priorité sur le chrono
        monoMs = 2000;
        wall = wall.add(const Duration(seconds: 2));
        await tester.pump(const Duration(seconds: 2));
        sentFrames.clear();

        await service.showMessage(const ['Allez'], const Duration(seconds: 3));
        expect(sentFrames.any((f) => f[1] == 0x37), isTrue); // txtDisplay

        // 4. Pendant les 3 s du message (t = 3 s, t = 4 s), le chrono ne réécrit PAS sur l'écran
        sentFrames.clear();
        monoMs = 4000;
        wall = wall.add(const Duration(seconds: 2));
        await tester.pump(const Duration(seconds: 2));
        expect(sentFrames.where((f) => f[1] == 0x62), isEmpty);

        // 5. À t = 5 s (expiration du TTL de 3 s du message), le chrono réapparaît immédiatement à "00:05"
        monoMs = 5000;
        wall = wall.add(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 1));
        expect(
          sentFrames.any(
            (f) =>
                f[1] == 0x62 &&
                String.fromCharCodes(f.sublist(5, f.length - 1)) == '00:05',
          ),
          isTrue,
        );

        // 6. À t = 10 s, le décompte atteint 00:00 -> alerte sonore unique + affichage figé à "00:00"
        sentFrames.clear();
        for (var step = 6; step <= 10; step++) {
          monoMs = step * 1000;
          wall = wall.add(const Duration(seconds: 1));
          await tester.pump(const Duration(seconds: 1));
        }
        expect(completedCount, 1);
        expect(service.chrono.state, GlassesChronoState.done);
        expect(
          sentFrames.any(
            (f) =>
                f[1] == 0x62 &&
                String.fromCharCodes(f.sublist(5, f.length - 1)) == '00:00',
          ),
          isTrue,
        );

        // 7. stopChrono efface l'écran, notifie onOverlayDismissed et rend la main au HUD
        sentFrames.clear();
        await service.stopChrono();
        expect(overlayDismissedCount, 1);
        expect(service.isChronoActive, isFalse);

        sentFrames.clear();
        await service.displayMetrics(
          'engo-1',
          distanceMiles: 1.5,
          bpm: 150,
          kcal: 120,
          cadence: 85,
        );
        expect(sentFrames.any((f) => f[1] == 0x37), isTrue);

        await service.dispose();
      },
    );
  });

  group('EngoStatusReporter (topic LiveKit engo_status)', () {
    testWidgets(
      'publie à l\'entrée, aux transitions (connecté + session démarrée), toutes les 10 s, et jamais côté coach',
      (tester) async {
        final published = <({String topic, bool reliable, Map<String, dynamic> payload})>[];
        var clockMs = 1793189700000;
        final ble = EngoGlassesDisplayService(gattWriter: (_, _) async {});

        final reporter = EngoStatusReporter(
          bleService: ble,
          isRoomConnected: () => true,
          nowMs: () => clockMs,
          customPublisher: (bytes, {required reliable, required topic}) async {
            published.add((
              topic: topic,
              reliable: reliable,
              payload: jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>,
            ));
          },
        );

        // 1. Côté coach : aucune publication
        reporter.start(role: UserRole.coach);
        await tester.pump(const Duration(seconds: 25));
        expect(published, isEmpty);

        // 2. Côté trainee : publication immédiate à l'entrée avec connected=false
        reporter.start(role: UserRole.trainee);
        await tester.pump();
        expect(published, hasLength(1));
        expect(published.last.topic, kEngoStatusTopic);
        expect(published.last.reliable, isTrue);
        expect(published.last.payload, {
          'v': 1,
          'connected': false,
          'ts': 1793189700000,
        });

        // 3. Connexion BLE seule (sans clic sur "Commencer la session") -> reste false, pas de transition
        clockMs += 2000;
        ble.debugConfigureSession(
          deviceId: 'engo-1',
          displaySessionActive: false,
        );
        await tester.pump();
        expect(published, hasLength(1));

        // 4. Démarrage de la session lunettes -> publication immédiate connected=true
        clockMs += 1000;
        ble.debugConfigureSession(
          deviceId: 'engo-1',
          displaySessionActive: true,
        );
        await tester.pump();
        expect(published, hasLength(2));
        expect(published.last.payload['connected'], isTrue);

        // 5. Heartbeat périodique toutes les 10 secondes
        clockMs += 10000;
        await tester.pump(const Duration(seconds: 10));
        expect(published, hasLength(3));
        expect(published.last.payload['connected'], isTrue);

        // 6. Arrêt de la session lunettes -> publication immédiate connected=false
        clockMs += 1000;
        ble.debugConfigureSession(
          deviceId: 'engo-1',
          displaySessionActive: false,
        );
        await tester.pump();
        expect(published, hasLength(4));
        expect(published.last.payload['connected'], isFalse);

        reporter.dispose();
        await ble.dispose();
      },
    );
  });

  group('Filtrage GPS anti-dérive & assainissement de vitesse', () {
    final t0 = DateTime.utc(2026, 5, 1, 10, 0, 0);

    test('sanitizeSpeedKmh filtre les vitesses négatives, le bruit stationnaire et les fixes imprécis', () {
      // Fix imprécis (> 25 m) -> null
      expect(
        RoomTelemetryCoordinator.sanitizeSpeedKmh(
          _pos(lat: 48.8566, lng: 2.3522, accuracy: 40.0, speed: 3.0, timestamp: t0),
        ),
        isNull,
      );

      // Vitesse négative (indisponible sur Android/iOS) -> 0.0 km/h
      expect(
        RoomTelemetryCoordinator.sanitizeSpeedKmh(
          _pos(lat: 48.8566, lng: 2.3522, speed: -1.0, timestamp: t0),
        ),
        0.0,
      );

      // Dérive stationnaire (< 1,0 km/h soit 0,2 m/s = 0,72 km/h) -> 0.0 km/h
      expect(
        RoomTelemetryCoordinator.sanitizeSpeedKmh(
          _pos(lat: 48.8566, lng: 2.3522, speed: 0.2, timestamp: t0),
        ),
        0.0,
      );

      // Vitesse course normale (4.0 m/s = 14.4 km/h) -> 14.4
      expect(
        RoomTelemetryCoordinator.sanitizeSpeedKmh(
          _pos(lat: 48.8566, lng: 2.3522, speed: 4.0, timestamp: t0),
        ),
        14.4,
      );

      // Saut GPS aberrant (30 m/s = 108 km/h > 75 km/h) -> null
      expect(
        RoomTelemetryCoordinator.sanitizeSpeedKmh(
          _pos(lat: 48.8566, lng: 2.3522, speed: 30.0, timestamp: t0),
        ),
        isNull,
      );
    });

    test('processPositionUpdate rejette le bruit < 3m, les fixes > 25m et les téléportations > 75 km/h', () {
      var updates = 0;
      final coordinator = RoomTelemetryCoordinator(
        bleService: EngoGlassesDisplayService(gattWriter: (_, _) async {}),
        sensorService: BleSensorService(),
        onTelemetryUpdated: () => updates++,
      );

      // 1. Premier point de référence valide
      final p0 = _pos(lat: 48.856600, lng: 2.352200, accuracy: 5.0, timestamp: t0);
      expect(coordinator.processPositionUpdate(p0), isTrue);
      expect(coordinator.totalDistanceKm, 0.0);
      expect(updates, 1);

      // 2. Bruit stationnaire (~1,1 m : +0.00001° lat) -> accepté mais distance = 0
      final pJitter = _pos(
        lat: 48.856610,
        lng: 2.352200,
        accuracy: 5.0,
        timestamp: t0.add(const Duration(seconds: 2)),
      );
      expect(coordinator.processPositionUpdate(pJitter), isTrue);
      expect(coordinator.totalDistanceKm, 0.0);

      // 3. Fix imprécis (accuracy = 45 m) -> rejeté
      final pBadAcc = _pos(
        lat: 48.857000,
        lng: 2.352200,
        accuracy: 45.0,
        timestamp: t0.add(const Duration(seconds: 4)),
      );
      expect(coordinator.processPositionUpdate(pBadAcc), isFalse);
      expect(coordinator.totalDistanceKm, 0.0);

      // 4. Téléportation GPS (~1,1 km en 1 seconde -> ~4000 km/h) -> rejeté
      final pTeleport = _pos(
        lat: 48.866600,
        lng: 2.352200,
        accuracy: 5.0,
        timestamp: t0.add(const Duration(seconds: 5)),
      );
      expect(coordinator.processPositionUpdate(pTeleport), isFalse);
      expect(coordinator.totalDistanceKm, 0.0);

      // 5. Déplacement réel (~22,2 m en 6 s -> ~13,3 km/h) -> distance cumulée > 0
      final pValidMove = _pos(
        lat: 48.856800,
        lng: 2.352200,
        accuracy: 5.0,
        speed: 3.7,
        timestamp: t0.add(const Duration(seconds: 6)),
      );
      expect(coordinator.processPositionUpdate(pValidMove), isTrue);
      expect(coordinator.totalDistanceKm, closeTo(0.0222, 0.002));
    });
  });

  group('AthleteProfile lié au uid utilisateur', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('AthleteProfile persiste poids/âge/genre/FCmax et ajuste le calcul de calories', () async {
      final prefs = await SharedPreferences.getInstance();
      final defaultProfile = await AthleteProfile.load(prefs, 'user_1');
      expect(defaultProfile.weightKg, 70.0);
      expect(defaultProfile.ageYears, 30);
      expect(defaultProfile.isMale, isTrue);
      expect(defaultProfile.maxHeartRate, 190); // 220 - 30

      const custom = AthleteProfile(
        weightKg: 62.5,
        ageYears: 28,
        isMale: false,
        customMaxHeartRate: 195,
      );
      await custom.save(prefs, 'user_1');

      final reloaded = await AthleteProfile.load(prefs, 'user_1');
      expect(reloaded.weightKg, 62.5);
      expect(reloaded.ageYears, 28);
      expect(reloaded.isMale, isFalse);
      expect(reloaded.maxHeartRate, 195);

      // Vérifie que SportMetrics.estimateKcal différencie les profils
      final kcalDefault = SportMetrics.estimateKcal(
        bpm: 155,
        durationSeconds: 1800,
        weightKg: defaultProfile.weightKg,
        ageYears: defaultProfile.ageYears,
        isMale: defaultProfile.isMale,
      );
      final kcalCustom = SportMetrics.estimateKcal(
        bpm: 155,
        durationSeconds: 1800,
        weightKg: reloaded.weightKg,
        ageYears: reloaded.ageYears,
        isMale: reloaded.isMale,
      );
      expect(kcalDefault, isNot(equals(kcalCustom)));
      expect(kcalCustom, greaterThan(0));
    });

    test('AthleteProfile isole les données entre deux comptes utilisateurs distincts (uid)', () async {
      final prefs = await SharedPreferences.getInstance();

      const profileA = AthleteProfile(
        weightKg: 58.0,
        ageYears: 24,
        isMale: false,
        customMaxHeartRate: 198,
      );
      const profileB = AthleteProfile(
        weightKg: 84.0,
        ageYears: 42,
        isMale: true,
      );

      await profileA.save(prefs, 'uid_alice');
      await profileB.save(prefs, 'uid_bob');

      final loadedA = await AthleteProfile.load(prefs, 'uid_alice');
      final loadedB = await AthleteProfile.load(prefs, 'uid_bob');
      final loadedUnknown = await AthleteProfile.load(prefs, 'uid_charlie');

      expect(loadedA.weightKg, 58.0);
      expect(loadedA.ageYears, 24);
      expect(loadedA.isMale, isFalse);
      expect(loadedA.maxHeartRate, 198);

      expect(loadedB.weightKg, 84.0);
      expect(loadedB.ageYears, 42);
      expect(loadedB.isMale, isTrue);
      expect(loadedB.maxHeartRate, 178); // 220 - 42

      // Un nouvel utilisateur sur le même appareil obtient les valeurs par défaut
      expect(loadedUnknown.weightKg, AthleteProfile.defaultWeightKg);
      expect(loadedUnknown.ageYears, AthleteProfile.defaultAgeYears);
    });
  });
}
