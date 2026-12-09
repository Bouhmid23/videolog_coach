import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart' show VoidCallback, debugPrint;
import 'package:flutter_reactive_ble/flutter_reactive_ble.dart';

import '../data/glasses_chrono.dart';
import '../data/glasses_message.dart';

// ─── UUIDs ActiveLook / Engo ──────────────────────────────────────────────────
const String _kServiceUuid = "0783B03E-8535-B5A0-7140-A304D2495CB7";
const String _kTxUuid = "0783B03E-8535-B5A0-7140-A304D2495CB8";
const String _kRxUuid = "0783B03E-8535-B5A0-7140-A304D2495CBA";
const String _kControlUuid = "0783B03E-8535-B5A0-7140-A304D2495CB9";
const String _kGestureUuid = "0783B03E-8535-B5A0-7140-A304D2495CBB";
const String _kTouchUuid = "0783B03E-8535-B5A0-7140-A304D2495CBC";
const String _kBatteryUuid = "00002A19-0000-1000-8000-00805F9B34FB";

const int _kTargetMtu = 512;
const int _kMaxChunkSize = 128;

// ─── Commandes ActiveLook §4 (ActiveLook_API.md) ─────────────────────────────
const int _cmdDisplayPower = 0x00;
const int _cmdClear = 0x01;
const int _cmdBattery = 0x05;
const int _cmdLuminance = 0x10;
const int _cmdAlsOnly = 0x22;
const int _cmdTxtDisplay = 0x37;
const int _cmdHoldFlush = 0x39;
const int _cmdImgDisplay = 0x42;
const int _cmdImgList = 0x47;
const int _cmdFontList = 0x50;
const int _cmdLayoutDisplay = 0x62;
const int _cmdLayoutClear = 0x63;
const int _cmdLayoutList = 0x64;
const int _cmdAnimDisplay = 0x97;
const int _cmdAnimClear = 0x98;
const int _cmdAnimList = 0x99;
const int _cmdCfgRead = 0xD1;
const int _cmdCfgSet = 0xD2;
const int _cmdCfgList = 0xD3;

const int _actionHold = 0x00;
const int _actionFlush = 0x01;
const int _actionResetFlush = 0xFF;

/// Nom de la configuration système ActiveLook contenant les pictos, animations et layouts.
const String kActiveLookSystemConfig = 'ALooK';

/// Layout ActiveLook `chrono_full` (ID 11) et `chrono_half` (ID 43) dans `ALooK` v11.
const int kActiveLookLayoutChronoFull = 11;
const int kActiveLookLayoutChronoHalf = 43;

/// Paramètres par défaut pour `animDisplay` (`0x97`).
const int _kAnimHandlerId = 1;
const int _kAnimClearAllHandlers = 0xFF;
const int _kAnimDefaultDelayMs = 100; // 10 fps
const int _kAnimInfiniteRepeat = 0xFF;

// ─── Résolution & Rendu (§5.7) ────────────────────────────────────────────────
const int _kDisplayH = 256;
const int _kTextRotation = 0x04; // miroir horizontal Engo
const int _kColorWhite = 0x0F; // blanc maximum
const int _kColorGray = 0x09; // gris moyen pour les labels

const int _kFontSmall = 1; // ~16 px
const int _kFontValue = 3; // ~32 px
const int _kFontBig = 2; // ~24 px
const Map<int, int> _kFontCharH = {1: 16, 2: 24, 3: 32};

// ─── §3.5 Contrôle de flux ────────────────────────────────────────────────────
const int _flowCanSend = 0x01;
const int _flowStop = 0x02;

// ─── Positions verticales HUD (translation +25 px vers le haut pour éviter la coupure du km en bas d'écran) ──
const int _yDistValue = 60;
const int _yBpmValue = 120;
const int _yKcalValue = 180;
const int _yRpmValue = 240;

// ─── Modèle ───────────────────────────────────────────────────────────────────
enum BleConnectionPhase {
  idle,
  connecting,
  connected,
  initializing,
  ready,
  disconnecting,
  disconnected,
  failed,
}

/// Mode de rendu du chrono du coach sur les lunettes ActiveLook.
enum ChronoDisplayStyle {
  /// Layout ActiveLook 11 (`chrono_full` dans `ALooK` v11).
  layout11,

  /// Layout ActiveLook 43 (`chrono_half` dans `ALooK` v11).
  layout43,

  /// Texte `mm:ss` centré via `txt` (`0x37`) avec la même géométrie que les messages texte.
  centeredText,
}

/// Métadonnées d'une configuration stockée dans les lunettes (`cfgList` `0xD3`).
class ActiveLookConfigEntry {
  const ActiveLookConfigEntry({
    required this.name,
    required this.sizeBytes,
    required this.version,
    required this.usageCount,
    required this.installCount,
    required this.isSystem,
  });

  final String name;
  final int sizeBytes;
  final int version;
  final int usageCount;
  final int installCount;
  final bool isSystem;

  @override
  String toString() =>
      '$name(v$version, ${sizeBytes}B, sys=$isSystem, usg=$usageCount)';
}

class BleConnectionStatus {
  final String? deviceId;
  final BleConnectionPhase phase;
  final String message;
  final String? error;
  final DateTime updatedAt;

  const BleConnectionStatus({
    required this.phase,
    this.deviceId,
    required this.message,
    this.error,
    required this.updatedAt,
  });

  BleConnectionStatus.idle()
    : this(
        phase: BleConnectionPhase.idle,
        message: 'Prêt pour une connexion BLE',
        updatedAt: DateTime.fromMillisecondsSinceEpoch(0),
      );

  bool get isBusy =>
      phase == BleConnectionPhase.connecting ||
      phase == BleConnectionPhase.connected ||
      phase == BleConnectionPhase.initializing ||
      phase == BleConnectionPhase.disconnecting;
}

class SportMetrics {
  final double distanceMiles;
  final int bpm;
  final int kcal;
  final int? battery;
  final bool? gestureDetected;
  final bool? touchDetected;

  const SportMetrics({
    this.distanceMiles = 0,
    this.bpm = 0,
    this.kcal = 0,
    this.battery,
    this.gestureDetected,
    this.touchDetected,
  });

  static int estimateKcal({
    required int bpm,
    required double weightKg,
    required int ageYears,
    required bool isMale,
    required int durationSeconds,
  }) {
    final min = durationSeconds / 60.0;
    if (isMale) {
      return ((-55.0969 +
                  0.6309 * bpm +
                  0.1988 * weightKg +
                  0.2017 * ageYears) /
              4.184 *
              min)
          .round();
    } else {
      return ((-20.4022 + 0.4472 * bpm - 0.1263 * weightKg + 0.074 * ageYears) /
              4.184 *
              min)
          .round();
    }
  }

  static double haversineDistanceMiles(
    double lat1,
    double lon1,
    double lat2,
    double lon2,
  ) {
    const r = 3958.8;
    final dLat = _rad(lat2 - lat1), dLon = _rad(lon2 - lon1);
    final a =
        sin(dLat / 2) * sin(dLat / 2) +
        cos(_rad(lat1)) * cos(_rad(lat2)) * sin(dLon / 2) * sin(dLon / 2);
    return r * 2 * atan2(sqrt(a), sqrt(1 - a));
  }

  static double _rad(double d) => d * pi / 180;
}

/// Catégorie d'une transaction BLE pour la gestion de priorité et de coalescence.
enum BleCommandTag {
  /// Commandes système / session (power, luminance, config, clear initial, batterie).
  control,

  /// Rafraîchissement périodique du HUD télémétrique (coalescable si la file est occupée).
  telemetry,

  /// Rafraîchissement 1 Hz du chrono du coach (prioritaire sur la télémétrie, cède devant un message).
  chrono,

  /// Message ou picto prioritaire du coach (évince les trames télémétriques et chrono en attente).
  coachMessage,
}

class _QueuedBleTransaction {
  _QueuedBleTransaction({
    required this.deviceId,
    required this.commands,
    required this.tag,
  });

  final String deviceId;
  final List<List<int>> commands;
  final BleCommandTag tag;
  final Completer<bool> completer = Completer<bool>();
}

typedef GattChunkWriter =
    Future<void> Function(String deviceId, List<int> chunkBytes);

/// Service dédié et testable unitairement pour le pilotage BLE des lunettes
/// ActiveLook / Engo (file d'attente GATT sérialisée, contrôle de flux, HUD, chrono et messages coach).
class EngoGlassesDisplayService {
  EngoGlassesDisplayService({
    FlutterReactiveBle? ble,
    GattChunkWriter? gattWriter,
    Duration flowControlTimeout = const Duration(seconds: 2),
    GlassesChrono? chrono,
    DateTime Function()? wallClock,
    this.chronoDisplayStyle = ChronoDisplayStyle.layout11,
    this.useAnimationFallbackImages = false,
  }) : _ble = ble, // ignore: prefer_initializing_formals
       _gattWriter = gattWriter, // ignore: prefer_initializing_formals
       _flowControlTimeout = flowControlTimeout, // ignore: prefer_initializing_formals
       _chrono = chrono ?? GlassesChrono(),
       _wallClock = wallClock ?? DateTime.now;

  FlutterReactiveBle? _ble;
  FlutterReactiveBle get _reactiveBle => _ble ??= FlutterReactiveBle();

  final GattChunkWriter? _gattWriter;
  final Duration _flowControlTimeout;
  final GlassesChrono _chrono;
  final DateTime Function() _wallClock;

  /// Style d'affichage du chrono (`layout11` par défaut, modifiable depuis l'écran de diagnostic §4).
  ChronoDisplayStyle chronoDisplayStyle;

  /// Si `true`, affiche l'image `ALooK` la plus proche à la place des animations `animDisplay`.
  bool useAnimationFallbackImages;

  /// Callback déclenché une seule fois lorsqu'un décompte du coach atteint `00:00`.
  VoidCallback? onChronoCompleted;

  /// Callback déclenché lorsqu'un message/picto expire sans chrono actif, ou qu'un chrono est arrêté (`stop`),
  /// permettant au coordinateur de télémétrie de rafraîchir immédiatement le HUD.
  VoidCallback? onOverlayDismissed;

  StreamSubscription<DiscoveredDevice>? _scanSub;
  StreamSubscription<ConnectionStateUpdate>? _connectionSub;
  StreamSubscription<List<int>>? _txSub,
      _controlSub,
      _gestureSub,
      _touchSub,
      _batterySub;

  final _devicesCtrl = StreamController<List<DiscoveredDevice>>.broadcast();
  final _metricsCtrl = StreamController<SportMetrics>.broadcast();
  final _connectionCtrl = StreamController<DeviceConnectionState>.broadcast();
  final _connectionStatusCtrl =
      StreamController<BleConnectionStatus>.broadcast();
  final _diagnosticCtrl = StreamController<String>.broadcast();

  Stream<List<DiscoveredDevice>> get devicesStream => _devicesCtrl.stream;
  Stream<SportMetrics> get metricsStream => _metricsCtrl.stream;
  Stream<DeviceConnectionState> get connectionStream => _connectionCtrl.stream;
  Stream<BleConnectionStatus> get connectionStatusStream =>
      _connectionStatusCtrl.stream;

  /// Flux de traces décodées depuis TX / Control pour l'outil de vérification matérielle (§4).
  Stream<String> get diagnosticStream => _diagnosticCtrl.stream;

  final List<DiscoveredDevice> _devices = [];
  final List<int> _txBuffer = [];
  List<ActiveLookConfigEntry> _lastConfigs = const [];

  String? connectedDeviceId;
  bool _canSendData = true;
  Completer<void>? _flowResumeCompleter;
  bool _displaySessionActive = false;
  BleConnectionStatus _connectionStatus = BleConnectionStatus.idle();

  bool get isDisplaySessionActive => _displaySessionActive;

  /// `true` lorsque les lunettes sont connectées en BLE **et** que l'utilisateur a démarré la session.
  /// Sert de source de vérité pour `connected` dans le topic LiveKit `engo_status`.
  bool get isSessionReadyForCoach =>
      connectedDeviceId != null && _displaySessionActive;

  bool get canSendData => _canSendData;
  int get pendingTransactionCount => _cmdQueue.length;
  BleConnectionStatus get connectionStatus => _connectionStatus;
  GlassesChrono get chrono => _chrono;
  bool get isChronoActive => _chrono.isActive;
  List<ActiveLookConfigEntry> get lastConfigs => _lastConfigs;

  /// Permet de configurer une session active en test unitaire sans matériel BLE.
  void debugConfigureSession({
    required String? deviceId,
    required bool displaySessionActive,
    int negotiatedMtu = 128,
  }) {
    connectedDeviceId = deviceId;
    _displaySessionActive = displaySessionActive;
    _negotiatedMtu = negotiatedMtu;
    if (!isSessionReadyForCoach) {
      _abandonOverlaysAndChrono();
    }
    _emitStatus(
      deviceId != null
          ? BleConnectionPhase.ready
          : BleConnectionPhase.disconnected,
      deviceId: deviceId,
      message: displaySessionActive
          ? 'Session ActiveLook active'
          : 'Session inactive',
    );
  }

  /// Reconnaît une paire de lunettes ActiveLook/Engo via son nom annoncé ou
  /// le service propriétaire présent dans la réponse de scan.
  bool isEngoDevice(DiscoveredDevice device) {
    final name = device.name.toLowerCase().trim();
    if (name.contains('engo') ||
        name.contains('activelook') ||
        name.contains('active look')) {
      return true;
    }
    return device.serviceUuids.any(
      (uuid) => uuid.toString().toLowerCase().contains('0783b03e'),
    );
  }

  static final _serviceUuid = Uuid.parse(_kServiceUuid);
  static final _txUuid = Uuid.parse(_kTxUuid);
  static final _rxUuid = Uuid.parse(_kRxUuid);
  static final _controlUuid = Uuid.parse(_kControlUuid);
  static final _gestureUuid = Uuid.parse(_kGestureUuid);
  static final _touchUuid = Uuid.parse(_kTouchUuid);
  static final _batteryUuid = Uuid.parse(_kBatteryUuid);

  int _negotiatedMtu = 20;
  final List<_QueuedBleTransaction> _cmdQueue = [];
  bool _cmdQueueRunning = false;

  // ─── Scan ─────────────────────────────────────────────────────────────────
  Future<void> startScan() async {
    await _scanSub?.cancel();
    _devices.clear();
    _devicesCtrl.add(const []);
    _scanSub = _reactiveBle
        .scanForDevices(withServices: [], scanMode: ScanMode.lowLatency)
        .listen((d) {
          final i = _devices.indexWhere((e) => e.id == d.id);
          i >= 0 ? _devices[i] = d : _devices.add(d);
          _devicesCtrl.add(List.unmodifiable(_devices));
        }, onError: _devicesCtrl.addError);
  }

  Future<void> stopScan() async {
    await _scanSub?.cancel();
    _scanSub = null;
  }

  // ─── Contrôle de flux BLE (§3.5) ──────────────────────────────────────────
  /// Traite un octet reçu sur la caractéristique de contrôle ActiveLook (`0x01` = prêt, `0x02` = pause).
  void handleFlowControlByte(int v) {
    if (v == _flowCanSend) {
      _canSendData = true;
      final completer = _flowResumeCompleter;
      _flowResumeCompleter = null;
      if (completer != null && !completer.isCompleted) {
        completer.complete();
      }
    } else if (v == _flowStop) {
      _canSendData = false;
      _flowResumeCompleter ??= Completer<void>();
      debugPrint('⚠️ ActiveLook buffer 75%: pause du flux GATT');
      _emitDiagnostic('Control: 0x02 (buffer 75% → pause)');
    } else if (v >= 0x03) {
      final hex = '0x${v.toRadixString(16).padLeft(2, '0')}';
      debugPrint('⚠️ ActiveLook erreur: $hex');
      _emitDiagnostic('Control erreur firmware: $hex');
    }
  }

  Future<void> _waitForFlowControl() async {
    if (_canSendData) return;
    final completer = _flowResumeCompleter ??= Completer<void>();
    try {
      await completer.future.timeout(_flowControlTimeout);
    } on TimeoutException {
      debugPrint('⚠️ Timeout contrôle de flux ActiveLook : reprise forcée');
      _canSendData = true;
      if (identical(_flowResumeCompleter, completer)) {
        _flowResumeCompleter = null;
      }
    }
  }

  // ─── File d'attente GATT sérialisée (Command Queue) ───────────────────────
  /// Enfile une commande unitaire et attend l'accusé d'écriture GATT (`writeCharacteristicWithResponse`).
  Future<bool> enqueueCommand(
    String deviceId,
    List<int> cmd, {
    BleCommandTag tag = BleCommandTag.control,
  }) {
    return enqueueTransaction(deviceId, [cmd], tag: tag);
  }

  /// Enfile un lot atomique de trames (ex: `[Hold, Clear, ...Text..., Flush]`) qui ne peut pas
  /// être entrelacé avec une autre transaction.
  Future<bool> enqueueTransaction(
    String deviceId,
    List<List<int>> commands, {
    BleCommandTag tag = BleCommandTag.control,
  }) {
    if (commands.isEmpty) return Future.value(true);

    final tx = _QueuedBleTransaction(
      deviceId: deviceId,
      commands: List<List<int>>.unmodifiable(
        commands.map((c) => List<int>.unmodifiable(c)),
      ),
      tag: tag,
    );

    switch (tag) {
      case BleCommandTag.telemetry:
        _evictPendingByTag(BleCommandTag.telemetry);
        _cmdQueue.add(tx);
      case BleCommandTag.chrono:
        _evictPendingByTag(BleCommandTag.telemetry);
        _evictPendingByTag(BleCommandTag.chrono);
        _cmdQueue.add(tx);
      case BleCommandTag.coachMessage:
        _evictPendingByTag(BleCommandTag.telemetry);
        _evictPendingByTag(BleCommandTag.chrono);
        final insertIndex = _cmdQueue.indexWhere(
          (item) => item.tag != BleCommandTag.control,
        );
        if (insertIndex >= 0) {
          _cmdQueue.insert(insertIndex, tx);
        } else {
          _cmdQueue.add(tx);
        }
      case BleCommandTag.control:
        _cmdQueue.add(tx);
    }

    if (!_cmdQueueRunning) {
      unawaited(_drainCommandQueue());
    }
    return tx.completer.future;
  }

  void _evictPendingByTag(BleCommandTag tag) {
    for (var i = _cmdQueue.length - 1; i >= 0; i--) {
      if (_cmdQueue[i].tag == tag) {
        final evicted = _cmdQueue.removeAt(i);
        if (!evicted.completer.isCompleted) {
          evicted.completer.complete(false);
        }
      }
    }
  }

  void _clearCommandQueue() {
    while (_cmdQueue.isNotEmpty) {
      final tx = _cmdQueue.removeAt(0);
      if (!tx.completer.isCompleted) {
        tx.completer.complete(false);
      }
    }
    _canSendData = true;
    final flowCompleter = _flowResumeCompleter;
    _flowResumeCompleter = null;
    if (flowCompleter != null && !flowCompleter.isCompleted) {
      flowCompleter.complete();
    }
  }

  Future<void> _drainCommandQueue() async {
    if (_cmdQueueRunning) return;
    _cmdQueueRunning = true;
    try {
      while (_cmdQueue.isNotEmpty) {
        final tx = _cmdQueue.removeAt(0);
        var ok = true;
        for (final cmd in tx.commands) {
          if (connectedDeviceId != null && tx.deviceId != connectedDeviceId) {
            ok = false;
            break;
          }
          try {
            await sendCommand(tx.deviceId, cmd);
          } catch (e) {
            ok = false;
            debugPrint('⚠️ BLE cmd failed: $e');
            break;
          }
        }
        if (!tx.completer.isCompleted) {
          tx.completer.complete(ok);
        }
      }
    } finally {
      _cmdQueueRunning = false;
    }
  }

  // ─── Écrans de session ────────────────────────────────────────────────────
  Future<void> _showReadyScreen(String deviceId) async {
    const text = 'READY';
    final yText = (_kDisplayH - (_kFontCharH[_kFontValue] ?? 32)) ~/ 2;
    const sub = 'Session en cours...';

    await enqueueTransaction(deviceId, [
      _buildFrame(_cmdHoldFlush, [_actionHold]),
      _buildFrame(_cmdClear, []),
      _buildTextCommand(
        x: 250,
        y: yText,
        fontId: _kFontValue,
        color: _kColorWhite,
        text: text,
      ),
      _buildTextCommand(
        x: 250,
        y: yText + (_kFontCharH[_kFontValue] ?? 32) + 8,
        fontId: _kFontSmall,
        color: _kColorGray,
        text: sub,
      ),
      _buildFrame(_cmdHoldFlush, [_actionFlush]),
    ]);
    await Future.delayed(const Duration(milliseconds: 1500));
  }

  Future<void> _showCountdown(String deviceId) async {
    final h = _kFontCharH[_kFontBig] ?? 24;
    for (final step in ['3', '2', '1', 'GO!']) {
      await enqueueTransaction(deviceId, [
        _buildFrame(_cmdHoldFlush, [_actionHold]),
        _buildFrame(_cmdClear, []),
        _buildTextCommand(
          x: 250,
          y: (_kDisplayH - h) ~/ 2,
          fontId: _kFontBig,
          color: _kColorWhite,
          text: step,
        ),
        _buildFrame(_cmdHoldFlush, [_actionFlush]),
      ]);
      await Future.delayed(
        step == 'GO!'
            ? const Duration(milliseconds: 800)
            : const Duration(seconds: 1),
      );
    }
  }

  // ─── Connexion ────────────────────────────────────────────────────────────
  Future<void> connectAndListen(String deviceId) async {
    await disconnect();
    _emitStatus(
      BleConnectionPhase.connecting,
      deviceId: deviceId,
      message: 'Connexion BLE...',
    );

    _connectionSub = _reactiveBle
        .connectToDevice(
          id: deviceId,
          connectionTimeout: const Duration(seconds: 12),
        )
        .listen(
          (update) async {
            _connectionCtrl.add(update.connectionState);

            if (update.connectionState == DeviceConnectionState.connected) {
              connectedDeviceId = deviceId;
              _canSendData = true;
              _txBuffer.clear();
              _emitStatus(
                BleConnectionPhase.connected,
                deviceId: deviceId,
                message: 'Connexion établie',
              );
              _emitStatus(
                BleConnectionPhase.initializing,
                deviceId: deviceId,
                message: 'Initialisation...',
              );
              try {
                _negotiatedMtu =
                    (await _reactiveBle.requestMtu(
                      deviceId: deviceId,
                      mtu: _kTargetMtu,
                    )) -
                    3;
                debugPrint('✅ MTU: $_negotiatedMtu B');
              } catch (e) {
                _negotiatedMtu = 20;
                debugPrint('⚠️ MTU fallback 20B: $e');
              }

              await _subscribeAll(deviceId);
              _displaySessionActive = false;
              await enqueueCommand(deviceId, _buildFrame(_cmdBattery, []));
              _emitStatus(
                BleConnectionPhase.ready,
                deviceId: deviceId,
                message: 'Lunettes prêtes',
              );
            }

            if (update.connectionState == DeviceConnectionState.disconnected) {
              connectedDeviceId = null;
              _displaySessionActive = false;
              _abandonOverlaysAndChrono();
              _clearCommandQueue();
              _txBuffer.clear();
              _emitStatus(
                BleConnectionPhase.disconnected,
                deviceId: deviceId,
                message: 'Déconnecté',
              );
              await _cancelCharSubs();
            }
          },
          onError: (e) {
            connectedDeviceId = null;
            _displaySessionActive = false;
            _abandonOverlaysAndChrono();
            _clearCommandQueue();
            _txBuffer.clear();
            _emitStatus(
              BleConnectionPhase.failed,
              deviceId: deviceId,
              message: 'Connexion échouée',
              error: e.toString(),
            );
            _connectionCtrl.addError(e);
          },
        );
  }

  // ─── Session ──────────────────────────────────────────────────────────────
  Future<void> startDisplaySession([String? deviceId]) async {
    final target = deviceId ?? connectedDeviceId;
    if (target == null || _displaySessionActive) return;
    _emitStatus(
      BleConnectionPhase.initializing,
      deviceId: target,
      message: 'Démarrage session...',
    );

    await enqueueTransaction(target, [
      _buildFrame(_cmdDisplayPower, [0x01]),
      _buildFrame(_cmdAlsOnly, [0x00]),
      _buildFrame(_cmdLuminance, [0x0F]),
      _buildCfgSetCommand(kActiveLookSystemConfig),
      _buildFrame(_cmdHoldFlush, [_actionResetFlush]),
      _buildFrame(_cmdClear, []),
    ]);

    await _showReadyScreen(target);
    await _showCountdown(target);

    await enqueueTransaction(target, [
      _buildFrame(_cmdHoldFlush, [_actionResetFlush]),
      _buildFrame(_cmdClear, []),
    ]);

    _displaySessionActive = true;
    _emitStatus(
      BleConnectionPhase.ready,
      deviceId: target,
      message: 'Session ActiveLook active',
    );
  }

  Future<void> stopDisplaySession() async {
    final target = connectedDeviceId;
    if (!_displaySessionActive) return;
    _abandonOverlaysAndChrono();
    _emitStatus(
      BleConnectionPhase.disconnecting,
      deviceId: target,
      message: 'Arrêt session...',
    );

    if (target != null) {
      const msg = 'Session terminee';
      await enqueueTransaction(target, [
        _buildFrame(_cmdHoldFlush, [_actionHold]),
        _buildAnimClearCommand(_kAnimClearAllHandlers),
        _buildFrame(_cmdClear, []),
        _buildTextCommand(
          x: 250,
          y: (_kDisplayH - 16) ~/ 2,
          fontId: _kFontSmall,
          color: _kColorWhite,
          text: msg,
        ),
        _buildFrame(_cmdHoldFlush, [_actionFlush]),
      ]);
      await Future.delayed(const Duration(seconds: 1));
      await enqueueCommand(target, _buildFrame(_cmdDisplayPower, [0x00]));
    }

    _displaySessionActive = false;
    _emitStatus(
      BleConnectionPhase.ready,
      deviceId: target,
      message: 'Session arrêtée',
    );
  }

  // ─── Abonnements ──────────────────────────────────────────────────────────
  Future<void> _subscribeAll(String deviceId) async {
    QualifiedCharacteristic char(Uuid uuid) => QualifiedCharacteristic(
      deviceId: deviceId,
      serviceId: _serviceUuid,
      characteristicId: uuid,
    );

    _txSub = _reactiveBle
        .subscribeToCharacteristic(char(_txUuid))
        .listen(handleTxFrameBytes, onError: _metricsCtrl.addError);
    _controlSub = _reactiveBle
        .subscribeToCharacteristic(char(_controlUuid))
        .listen((b) {
          if (b.isEmpty) return;
          handleFlowControlByte(b[0]);
        });
    _gestureSub = _reactiveBle
        .subscribeToCharacteristic(char(_gestureUuid))
        .listen((b) {
          if (b.isNotEmpty && b[0] == 0x01) {
            _metricsCtrl.add(const SportMetrics(gestureDetected: true));
          }
        });
    _touchSub = _reactiveBle.subscribeToCharacteristic(char(_touchUuid)).listen(
      (b) {
        if (b.isNotEmpty && b[0] == 0x01) {
          _metricsCtrl.add(const SportMetrics(touchDetected: true));
        }
      },
    );
    _batterySub = _reactiveBle
        .subscribeToCharacteristic(
          QualifiedCharacteristic(
            deviceId: deviceId,
            serviceId: Uuid.parse("0000180F-0000-1000-8000-00805F9B34FB"),
            characteristicId: _batteryUuid,
          ),
        )
        .listen((b) {
          if (b.isNotEmpty) {
            _metricsCtrl.add(SportMetrics(battery: b[0].clamp(0, 100)));
          }
        });
  }

  /// Point d'entrée testable unitairement pour décoder une ou plusieurs trames TX ActiveLook
  /// (supporte les longueurs sur 1 ou 2 octets et la réassemblage multi-fragments BLE).
  void handleTxFrameBytes(List<int> bytes) {
    if (bytes.isEmpty) return;
    _txBuffer.addAll(bytes);

    while (_txBuffer.isNotEmpty) {
      final startIdx = _txBuffer.indexOf(0xFF);
      if (startIdx < 0) {
        _txBuffer.clear();
        return;
      }
      if (startIdx > 0) {
        _txBuffer.removeRange(0, startIdx);
      }
      if (_txBuffer.length < 5) return;

      final cmdId = _txBuffer[1];
      final cmdFmt = _txBuffer[2];
      final twoByteLen = (cmdFmt & 0x10) != 0;
      final queryIdLen = cmdFmt & 0x0F;
      final headerLen = (twoByteLen ? 5 : 4) + queryIdLen;

      if (_txBuffer.length < headerLen + 1) return;

      final frameLen = twoByteLen
          ? ((_txBuffer[3] << 8) | _txBuffer[4])
          : _txBuffer[3];

      if (frameLen < headerLen + 1 || frameLen > 1024) {
        // En-tête corrompu : on saute le 0xFF courant pour tenter de se resynchroniser.
        _txBuffer.removeAt(0);
        continue;
      }
      if (_txBuffer.length < frameLen) {
        // Fragment suivant attendu.
        return;
      }

      final frame = _txBuffer.sublist(0, frameLen);
      _txBuffer.removeRange(0, frameLen);

      if (frame.last != 0xAA) {
        continue;
      }
      final data = frame.sublist(headerLen, frame.length - 1);
      _dispatchCompleteTxFrame(cmdId, data);
    }
  }

  void _dispatchCompleteTxFrame(int cmdId, List<int> data) {
    switch (cmdId) {
      case _cmdBattery:
        if (data.isNotEmpty) {
          final level = data[0].clamp(0, 100);
          _metricsCtrl.add(SportMetrics(battery: level));
          _emitDiagnostic('TX battery: $level%');
        }
      case _cmdCfgList:
        final entries = _parseCfgListData(data);
        _lastConfigs = entries;
        _emitDiagnostic(
          'TX cfgList (${entries.length}): ${entries.join(", ")}',
        );
      case _cmdCfgRead:
        if (data.length >= 9) {
          final version = _readU32BE(data, 0);
          final nbImg = data[4];
          final nbLayout = data[5];
          final nbFont = data[6];
          final nbPage = data[7];
          final nbGauge = data[8];
          _emitDiagnostic(
            'TX cfgRead: version=$version img=$nbImg layout=$nbLayout '
            'font=$nbFont page=$nbPage gauge=$nbGauge',
          );
        }
      case _cmdFontList:
        final fonts = <String>[];
        for (var i = 0; i + 1 < data.length; i += 2) {
          fonts.add('#${data[i]}=${data[i + 1]}px');
        }
        _emitDiagnostic('TX fontList (${fonts.length}): ${fonts.join(", ")}');
      case _cmdImgList:
        final imgs = <String>[];
        for (var i = 0; i + 4 < data.length; i += 5) {
          final id = data[i];
          final h = (data[i + 1] << 8) | data[i + 2];
          final w = (data[i + 3] << 8) | data[i + 4];
          imgs.add('#$id(${w}x$h)');
        }
        _emitDiagnostic('TX imgList (${imgs.length}): ${imgs.join(", ")}');
      case _cmdAnimList:
        _emitDiagnostic('TX animList (${data.length}): ${data.join(", ")}');
      case _cmdLayoutList:
        _emitDiagnostic('TX layoutList (${data.length}): ${data.join(", ")}');
      default:
        _emitDiagnostic(
          'TX cmd=0x${cmdId.toRadixString(16).padLeft(2, '0')} (${data.length}B)',
        );
    }
  }

  static int _readU32BE(List<int> b, int offset) =>
      ((b[offset] & 0xFF) << 24) |
      ((b[offset + 1] & 0xFF) << 16) |
      ((b[offset + 2] & 0xFF) << 8) |
      (b[offset + 3] & 0xFF);

  static List<ActiveLookConfigEntry> _parseCfgListData(List<int> data) {
    final out = <ActiveLookConfigEntry>[];
    var i = 0;
    while (i < data.length) {
      // `str name[12]` : chaîne ASCII terminée par NUL (ou 12 octets pleins).
      final nameBytes = <int>[];
      var consumed = 0;
      var foundNull = false;
      while (i + consumed < data.length && consumed < 12) {
        final byte = data[i + consumed];
        consumed++;
        if (byte == 0x00) {
          foundNull = true;
          break;
        }
        nameBytes.add(byte);
      }
      if (!foundNull && consumed < 12) break;
      i += consumed;
      if (i + 11 > data.length) break;

      final size = _readU32BE(data, i);
      final version = _readU32BE(data, i + 4);
      final usgCnt = data[i + 8];
      final installCnt = data[i + 9];
      final isSystem = data[i + 10] != 0;
      i += 11;

      out.add(
        ActiveLookConfigEntry(
          name: ascii.decode(nameBytes, allowInvalid: true),
          sizeBytes: size,
          version: version,
          usageCount: usgCnt,
          installCount: installCnt,
          isSystem: isSystem,
        ),
      );
    }
    return out;
  }

  void _emitDiagnostic(String line) {
    if (!_diagnosticCtrl.isClosed) {
      _diagnosticCtrl.add(line);
    }
  }

  // ─── Affichage HUD ────────────────────────────────────────────────────────
  Future<void> displayMetrics(
    String deviceId, {
    required double distanceMiles,
    int? bpm,
    required int kcal,
    int? cadence,
  }) async {
    // Suspendu pendant un message/picto ET tant qu'un chrono du coach est actif.
    if (!_displaySessionActive || _messageActive || _chrono.isActive) return;

    final distKm = distanceMiles * 1.60934;
    final distStr = '${distKm.toStringAsFixed(2)} km';
    final bpmStr = bpm != null ? '$bpm bpm' : '-- bpm';
    final kcalStr = '$kcal kcal';
    final rpmStr = '${cadence ?? 0} rpm';

    await enqueueTransaction(
      deviceId,
      [
        _buildFrame(_cmdHoldFlush, [_actionHold]),
        _buildFrame(_cmdClear, []),
        _buildTextCommand(
          x: 250,
          y: _yDistValue,
          fontId: _kFontValue,
          color: _kColorWhite,
          text: distStr,
        ),
        _buildTextCommand(
          x: 250,
          y: _yBpmValue,
          fontId: _kFontValue,
          color: _kColorWhite,
          text: bpmStr,
        ),
        _buildTextCommand(
          x: 250,
          y: _yKcalValue,
          fontId: _kFontValue,
          color: _kColorWhite,
          text: kcalStr,
        ),
        _buildTextCommand(
          x: 250,
          y: _yRpmValue,
          fontId: _kFontValue,
          color: _kColorWhite,
          text: rpmStr,
        ),
        _buildFrame(_cmdHoldFlush, [_actionFlush]),
      ],
      tag: BleCommandTag.telemetry,
    );
  }

  // ─── Messages texte & Pictos du coach (priorité haute) ────────────────────
  bool _messageActive = false;
  bool _activeAnimationPlaying = false;
  DateTime? _messageShownAt;
  Timer? _messageTimer;

  bool get isMessageActive => _messageActive;

  static const Duration _minMessageGap = Duration(milliseconds: 500);

  bool _acceptNewCoachOverlay() {
    final now = _wallClock();
    if (_messageShownAt != null &&
        now.difference(_messageShownAt!) < _minMessageGap) {
      return false;
    }
    _messageShownAt = now;
    _messageActive = true;
    _messageTimer?.cancel();
    return true;
  }

  void _scheduleOverlayExpiration(Duration duration) {
    _messageTimer?.cancel();
    _messageTimer = Timer(duration, _onCoachOverlayExpired);
  }

  void _onCoachOverlayExpired() {
    _messageActive = false;
    final hadAnimation = _activeAnimationPlaying;
    _activeAnimationPlaying = false;

    final deviceId = connectedDeviceId;
    if (deviceId == null || !_displaySessionActive) {
      return;
    }

    if (_chrono.isActive) {
      unawaited(_renderChronoNow(clearPreviousAnimation: hadAnimation));
      return;
    }

    if (hadAnimation) {
      unawaited(
        enqueueTransaction(
          deviceId,
          [
            _buildFrame(_cmdHoldFlush, [_actionHold]),
            _buildAnimClearCommand(_kAnimClearAllHandlers),
            _buildFrame(_cmdClear, []),
            _buildFrame(_cmdHoldFlush, [_actionFlush]),
          ],
          tag: BleCommandTag.coachMessage,
        ),
      );
    }
    onOverlayDismissed?.call();
  }

  /// Affiche un message texte centré pendant [duration] (prioritaire sur le chrono et le HUD).
  Future<bool> showMessage(List<String> lines, Duration duration) async {
    final deviceId = connectedDeviceId;
    if (deviceId == null || !_displaySessionActive) {
      debugPrint('🕶️ Message ignoré : lunettes non prêtes');
      return false;
    }
    if (lines.isEmpty) return false;
    if (!_acceptNewCoachOverlay()) return false;

    final hadAnimation = _activeAnimationPlaying;
    _activeAnimationPlaying = false;
    _scheduleOverlayExpiration(duration);

    final frames = <List<int>>[
      _buildFrame(_cmdHoldFlush, [_actionHold]),
      if (hadAnimation) _buildAnimClearCommand(_kAnimClearAllHandlers),
      _buildFrame(_cmdClear, []),
      for (final line in GlassesLayout.place(lines))
        _buildTextCommand(
          x: line.x,
          y: line.y,
          fontId: GlassesLayout.fontId,
          color: _kColorWhite,
          text: line.text,
        ),
      _buildFrame(_cmdHoldFlush, [_actionFlush]),
    ];

    return enqueueTransaction(
      deviceId,
      frames,
      tag: BleCommandTag.coachMessage,
    );
  }

  /// Affiche un picto ou une animation `ALooK` centré(e) pendant [duration]
  /// (même règle anti-spam de 500 ms et même priorité que [showMessage]).
  Future<bool> showIcon(GlassesIcon icon, Duration duration) async {
    final deviceId = connectedDeviceId;
    if (deviceId == null || !_displaySessionActive) {
      debugPrint('🕶️ Picto ignoré : lunettes non prêtes');
      return false;
    }
    if (!_acceptNewCoachOverlay()) return false;

    final hadAnimation = _activeAnimationPlaying;
    final playAnim = icon.isAnimation && !useAnimationFallbackImages;
    _activeAnimationPlaying = playAnim;
    _scheduleOverlayExpiration(duration);

    final frames = <List<int>>[];
    if (playAnim) {
      // Effacement atomique préalable, puis lancement de l'animation hors Hold
      // pour que le timer inter-trames du firmware démarre immédiatement.
      frames.addAll([
        _buildFrame(_cmdHoldFlush, [_actionHold]),
        if (hadAnimation) _buildAnimClearCommand(_kAnimClearAllHandlers),
        _buildFrame(_cmdClear, []),
        _buildFrame(_cmdHoldFlush, [_actionFlush]),
        _buildAnimDisplayCommand(
          handlerId: _kAnimHandlerId,
          animId: icon.assetId,
          delayMs: _kAnimDefaultDelayMs,
          repeat: _kAnimInfiniteRepeat,
          x: icon.centeredX,
          y: icon.centeredY,
        ),
      ]);
    } else {
      final imageId = icon.isAnimation ? icon.fallbackImageId : icon.assetId;
      final fallbackIcon = icon.isAnimation
          ? GlassesIcon.values.firstWhere(
              (candidate) =>
                  !candidate.isAnimation && candidate.assetId == imageId,
              orElse: () => icon,
            )
          : icon;
      frames.addAll([
        _buildFrame(_cmdHoldFlush, [_actionHold]),
        if (hadAnimation) _buildAnimClearCommand(_kAnimClearAllHandlers),
        _buildFrame(_cmdClear, []),
        _buildImgDisplayCommand(
          imageId: imageId,
          x: fallbackIcon.centeredX,
          y: fallbackIcon.centeredY,
        ),
        _buildFrame(_cmdHoldFlush, [_actionFlush]),
      ]);
    }

    return enqueueTransaction(
      deviceId,
      frames,
      tag: BleCommandTag.coachMessage,
    );
  }

  // ─── Chrono du coach ──────────────────────────────────────────────────────
  Timer? _chronoTimer;
  String? _lastRenderedChronoText;

  /// Applique une commande `type: "chrono"` reçue du coach.
  /// Retourne `true` si la commande a été prise en compte.
  Future<bool> handleChronoMessage(GlassesChronoMessage message) async {
    if (!isSessionReadyForCoach) {
      debugPrint('🕶️ Commande chrono ignorée : lunettes non prêtes');
      return false;
    }

    switch (message.action) {
      case GlassesChronoAction.start:
        final mode = message.mode;
        if (mode == null) return false;
        return startChrono(mode, valueMs: message.valueMs ?? 0);
      case GlassesChronoAction.pause:
        return pauseChrono();
      case GlassesChronoAction.resume:
        return resumeChrono();
      case GlassesChronoAction.stop:
        return stopChrono();
    }
  }

  Future<bool> startChrono(
    GlassesChronoMode mode, {
    int valueMs = 0,
  }) async {
    if (!isSessionReadyForCoach) return false;

    _chronoTimer?.cancel();
    _chronoTimer = null;
    _lastRenderedChronoText = null;
    _chrono.start(mode, valueMs: valueMs);

    if (_chrono.consumeCompletionAlert()) {
      onChronoCompleted?.call();
    }

    if (_chrono.state == GlassesChronoState.running) {
      _startChronoTicker();
    }

    if (!_messageActive) {
      return _renderChronoNow(force: true);
    }
    return true;
  }

  Future<bool> pauseChrono() async {
    if (!isSessionReadyForCoach || !_chrono.isActive) return false;
    final wasDone = _chrono.state == GlassesChronoState.done;
    _chrono.pause();
    _chronoTimer?.cancel();
    _chronoTimer = null;

    if (!wasDone && _chrono.consumeCompletionAlert()) {
      onChronoCompleted?.call();
    }
    if (!_messageActive) {
      return _renderChronoNow(force: true);
    }
    return true;
  }

  Future<bool> resumeChrono() async {
    if (!isSessionReadyForCoach ||
        _chrono.state != GlassesChronoState.paused) {
      return false;
    }
    _chrono.resume();
    _startChronoTicker();
    if (!_messageActive) {
      return _renderChronoNow(force: true);
    }
    return true;
  }

  Future<bool> stopChrono() async {
    if (!isSessionReadyForCoach) return false;
    final wasActive = _chrono.isActive;
    _chronoTimer?.cancel();
    _chronoTimer = null;
    _lastRenderedChronoText = null;
    _chrono.stop();
    if (!wasActive) return false;

    final deviceId = connectedDeviceId;
    var ok = true;
    if (deviceId != null && _displaySessionActive && !_messageActive) {
      ok = await enqueueTransaction(
        deviceId,
        [
          _buildFrame(_cmdHoldFlush, [_actionHold]),
          _buildFrame(_cmdClear, []),
          _buildFrame(_cmdHoldFlush, [_actionFlush]),
        ],
        tag: BleCommandTag.chrono,
      );
    }
    onOverlayDismissed?.call();
    return ok;
  }

  void _startChronoTicker() {
    _chronoTimer?.cancel();
    _chronoTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _onChronoTick(),
    );
  }

  void _onChronoTick() {
    if (!isSessionReadyForCoach) {
      _abandonOverlaysAndChrono();
      return;
    }

    final currentState = _chrono.state;
    if (_chrono.consumeCompletionAlert()) {
      onChronoCompleted?.call();
    }
    if (currentState != GlassesChronoState.running) {
      _chronoTimer?.cancel();
      _chronoTimer = null;
    }

    if (!_messageActive && _chrono.isActive) {
      unawaited(_renderChronoNow());
    }
  }

  Future<bool> _renderChronoNow({
    bool force = false,
    bool clearPreviousAnimation = false,
  }) async {
    final deviceId = connectedDeviceId;
    if (deviceId == null ||
        !_displaySessionActive ||
        _messageActive ||
        !_chrono.isActive) {
      return false;
    }

    final formatted = _chrono.formatted();
    if (!force &&
        !clearPreviousAnimation &&
        _lastRenderedChronoText == formatted) {
      return true;
    }
    _lastRenderedChronoText = formatted;

    final frames = <List<int>>[
      _buildFrame(_cmdHoldFlush, [_actionHold]),
      if (clearPreviousAnimation)
        _buildAnimClearCommand(_kAnimClearAllHandlers),
      _buildFrame(_cmdClear, []),
      ..._buildChronoContentFrames(formatted),
      _buildFrame(_cmdHoldFlush, [_actionFlush]),
    ];

    return enqueueTransaction(
      deviceId,
      frames,
      tag: BleCommandTag.chrono,
    );
  }

  List<List<int>> _buildChronoContentFrames(String mmSs) {
    switch (chronoDisplayStyle) {
      case ChronoDisplayStyle.layout11:
        return [_buildLayoutDisplayCommand(kActiveLookLayoutChronoFull, mmSs)];
      case ChronoDisplayStyle.layout43:
        return [_buildLayoutDisplayCommand(kActiveLookLayoutChronoHalf, mmSs)];
      case ChronoDisplayStyle.centeredText:
        return [
          for (final line in GlassesLayout.place([mmSs]))
            _buildTextCommand(
              x: line.x,
              y: line.y,
              fontId: GlassesLayout.fontId,
              color: _kColorWhite,
              text: line.text,
            ),
        ];
    }
  }

  void _abandonOverlaysAndChrono() {
    _messageTimer?.cancel();
    _messageTimer = null;
    _messageActive = false;
    _activeAnimationPlaying = false;
    _chronoTimer?.cancel();
    _chronoTimer = null;
    _lastRenderedChronoText = null;
    _chrono.stop();
  }

  // ─── Commandes de diagnostic matériel (§4) ────────────────────────────────
  Future<bool> queryCfgList() {
    final id = connectedDeviceId;
    if (id == null) return Future.value(false);
    return enqueueCommand(id, _buildFrame(_cmdCfgList, const []));
  }

  Future<bool> queryCfgRead(String configName) {
    final id = connectedDeviceId;
    if (id == null) return Future.value(false);
    return enqueueCommand(id, _buildCfgReadCommand(configName));
  }

  Future<bool> selectConfig(String configName) {
    final id = connectedDeviceId;
    if (id == null) return Future.value(false);
    return enqueueCommand(id, _buildCfgSetCommand(configName));
  }

  Future<bool> queryFontList() {
    final id = connectedDeviceId;
    if (id == null) return Future.value(false);
    return enqueueCommand(id, _buildFrame(_cmdFontList, const []));
  }

  Future<bool> queryImgList() {
    final id = connectedDeviceId;
    if (id == null) return Future.value(false);
    return enqueueCommand(id, _buildFrame(_cmdImgList, const []));
  }

  Future<bool> queryAnimList() {
    final id = connectedDeviceId;
    if (id == null) return Future.value(false);
    return enqueueCommand(id, _buildFrame(_cmdAnimList, const []));
  }

  Future<bool> queryLayoutList() {
    final id = connectedDeviceId;
    if (id == null) return Future.value(false);
    return enqueueCommand(id, _buildFrame(_cmdLayoutList, const []));
  }

  Future<bool> clearScreen() {
    final id = connectedDeviceId;
    if (id == null) return Future.value(false);
    _abandonOverlaysAndChrono();
    return enqueueTransaction(id, [
      _buildFrame(_cmdHoldFlush, [_actionHold]),
      _buildAnimClearCommand(_kAnimClearAllHandlers),
      _buildFrame(_cmdClear, const []),
      _buildFrame(_cmdHoldFlush, [_actionFlush]),
    ]);
  }

  // ─── §3.1 Construction trames binaires ───────────────────────────────────
  List<int> _buildFrame(int cmdId, List<int> data) {
    final oneByteLength = 5 + data.length;
    if (oneByteLength <= 255) {
      return [0xFF, cmdId, 0x00, oneByteLength, ...data, 0xAA];
    }
    final twoByteLength = 6 + data.length;
    return [
      0xFF,
      cmdId,
      0x10,
      (twoByteLength >> 8) & 0xFF,
      twoByteLength & 0xFF,
      ...data,
      0xAA,
    ];
  }

  static List<int> _encodeConfigName(String name) {
    final units = name.codeUnits;
    if (units.length >= 12) {
      return units.sublist(0, 12);
    }
    return [...units, 0x00];
  }

  List<int> _buildCfgSetCommand(String name) =>
      _buildFrame(_cmdCfgSet, _encodeConfigName(name));

  List<int> _buildCfgReadCommand(String name) =>
      _buildFrame(_cmdCfgRead, _encodeConfigName(name));

  List<int> _buildTextCommand({
    required int x,
    required int y,
    required int fontId,
    required int color,
    required String text,
  }) {
    return _buildFrame(_cmdTxtDisplay, [
      (x >> 8) & 0xFF, x & 0xFF, // s16 x big-endian
      (y >> 8) & 0xFF, y & 0xFF, // s16 y big-endian
      _kTextRotation, // u8  r = 0x04 (miroir Engo)
      fontId, // u8  f
      color, // u8  c
      ...text.codeUnits, // str ASCII
    ]);
  }

  List<int> _buildImgDisplayCommand({
    required int imageId,
    required int x,
    required int y,
  }) {
    return _buildFrame(_cmdImgDisplay, [
      imageId & 0xFF,
      (x >> 8) & 0xFF,
      x & 0xFF,
      (y >> 8) & 0xFF,
      y & 0xFF,
    ]);
  }

  List<int> _buildAnimDisplayCommand({
    required int handlerId,
    required int animId,
    required int delayMs,
    required int repeat,
    required int x,
    required int y,
  }) {
    return _buildFrame(_cmdAnimDisplay, [
      handlerId & 0xFF,
      animId & 0xFF,
      (delayMs >> 8) & 0xFF,
      delayMs & 0xFF,
      repeat & 0xFF,
      (x >> 8) & 0xFF,
      x & 0xFF,
      (y >> 8) & 0xFF,
      y & 0xFF,
    ]);
  }

  List<int> _buildAnimClearCommand(int handlerId) =>
      _buildFrame(_cmdAnimClear, [handlerId & 0xFF]);

  List<int> _buildLayoutDisplayCommand(int layoutId, String text) =>
      _buildFrame(_cmdLayoutDisplay, [layoutId & 0xFF, ...text.codeUnits]);

  // ignore: unused_element
  List<int> _buildLayoutClearCommand(int layoutId) =>
      _buildFrame(_cmdLayoutClear, [layoutId & 0xFF]);

  // ─── Envoi BLE → caractéristique RX (avec acquittement GATT et contrôle de débit) ──
  Future<void> _writeGattChunk(String deviceId, List<int> bytes) async {
    final writer = _gattWriter;
    if (writer != null) {
      await writer(deviceId, bytes);
      return;
    }
    final rxChar = QualifiedCharacteristic(
      deviceId: deviceId,
      serviceId: _serviceUuid,
      characteristicId: _rxUuid,
    );
    await _reactiveBle.writeCharacteristicWithResponse(rxChar, value: bytes);
  }

  Future<void> sendCommand(String deviceId, List<int> commandBytes) async {
    final chunk = _negotiatedMtu.clamp(20, _kMaxChunkSize);

    if (commandBytes.length <= chunk) {
      await _waitForFlowControl();
      debugPrint(
        '📡 BLE ${commandBytes.length}B cmd=0x${commandBytes[1].toRadixString(16)}',
      );
      await _writeGattChunk(deviceId, commandBytes);
    } else {
      debugPrint('📡 BLE fragmenté ${commandBytes.length}B → ${chunk}B/chunk');
      for (var i = 0; i < commandBytes.length; i += chunk) {
        await _waitForFlowControl();
        final slice = commandBytes.sublist(
          i,
          (i + chunk).clamp(0, commandBytes.length),
        );
        await _writeGattChunk(deviceId, slice);
      }
    }
  }

  // ─── Cleanup ──────────────────────────────────────────────────────────────
  Future<void> _cancelCharSubs() async {
    for (final s in [
      _txSub,
      _controlSub,
      _gestureSub,
      _touchSub,
      _batterySub,
    ]) {
      await s?.cancel();
    }
    _txSub = _controlSub = _gestureSub = _touchSub = _batterySub = null;
  }

  Future<void> disconnect() async {
    _abandonOverlaysAndChrono();
    _emitStatus(
      BleConnectionPhase.disconnecting,
      deviceId: connectedDeviceId,
      message: 'Déconnexion...',
    );
    _clearCommandQueue();
    _txBuffer.clear();
    await _cancelCharSubs();
    await _connectionSub?.cancel();
    _connectionSub = null;
    connectedDeviceId = null;
    _displaySessionActive = false;
    _emitStatus(BleConnectionPhase.disconnected, message: 'Déconnecté');
  }

  Future<void> dispose() async {
    _abandonOverlaysAndChrono();
    _clearCommandQueue();
    _txBuffer.clear();
    await stopScan();
    await disconnect();
    for (final c in [
      _devicesCtrl,
      _metricsCtrl,
      _connectionCtrl,
      _connectionStatusCtrl,
      _diagnosticCtrl,
    ]) {
      await c.close();
    }
  }

  void _emitStatus(
    BleConnectionPhase phase, {
    String? deviceId,
    required String message,
    String? error,
  }) {
    final s = BleConnectionStatus(
      phase: phase,
      deviceId: deviceId ?? _connectionStatus.deviceId,
      message: message,
      error: error,
      updatedAt: _wallClock(),
    );
    _connectionStatus = s;
    if (!_connectionStatusCtrl.isClosed) {
      _connectionStatusCtrl.add(s);
    }
  }
}
