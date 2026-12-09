import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/beep_service.dart';
import '../../../core/ble_telemetry_service.dart';
import '../../../data/glasses_message.dart';
import '../../../theme.dart';
import '../../utils/ui_utils.dart';

/// Écran de vérification matérielle ActiveLook (§4 du contrat Engo) :
/// 1. Lecture `cfgList` / `cfgRead("ALooK")` / activation `cfgSet("ALooK")`.
/// 2. Vérification des polices (`fontList`) et du centrage du texte (`emPx = 39`).
/// 3. Test unitaire sur lunettes des 5 images et 3 animations `ALooK`.
/// 4. Test du chrono `"01:30"` (Layout 11 `chrono_full`, Layout 43 `chrono_half`, ou texte centré) + latence BLE.
/// 5. Test de superposition d'un texte pendant que le chrono tourne puis retour automatique au chrono.
class EngoDiagnosticSheet extends StatefulWidget {
  const EngoDiagnosticSheet({
    required this.bleService,
    super.key,
  });

  final BleTelemetryService bleService;

  @override
  State<EngoDiagnosticSheet> createState() => _EngoDiagnosticSheetState();
}

class _EngoDiagnosticSheetState extends State<EngoDiagnosticSheet> {
  StreamSubscription<String>? _diagSub;
  final List<String> _logs = <String>[];

  @override
  void initState() {
    super.initState();
    widget.bleService.onChronoCompleted ??= () => unawaited(BeepService.beep());
    _diagSub = widget.bleService.diagnosticStream.listen((line) {
      if (!mounted) return;
      setState(() {
        _appendLog(line);
      });
    });
  }

  @override
  void dispose() {
    unawaited(_diagSub?.cancel());
    super.dispose();
  }

  void _appendLog(String line) {
    final now = DateTime.now();
    final stamp =
        '${now.hour.toString().padLeft(2, '0')}:'
        '${now.minute.toString().padLeft(2, '0')}:'
        '${now.second.toString().padLeft(2, '0')}.'
        '${now.millisecond.toString().padLeft(3, '0')}';
    _logs.insert(0, '[$stamp] $line');
    if (_logs.length > 60) {
      _logs.removeRange(60, _logs.length);
    }
  }

  Future<void> _runTimed(String label, Future<bool> Function() action) async {
    final sw = Stopwatch()..start();
    final ok = await action();
    sw.stop();
    if (!mounted) return;
    setState(() {
      _appendLog('$label → ${ok ? "OK" : "IGNORÉ/ERR"} (${sw.elapsedMilliseconds} ms)');
    });
  }

  @override
  Widget build(BuildContext context) {
    final service = widget.bleService;
    final sessionReady = service.isSessionReadyForCoach;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.86;

    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Container(
          margin: UIUtils.paddingHorizontalMD.add(UIUtils.paddingVerticalMD),
          padding: UIUtils.paddingLG,
          decoration: BoxDecoration(
            color: LKColors.surfaceElevated,
            borderRadius: UIUtils.borderRadiusAllLG,
            border: Border.all(color: LKColors.border),
            boxShadow: UIUtils.shadowXL,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Icon(
                    Icons.science_rounded,
                    color: LKColors.primary,
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Diagnostic Matériel Engo / ActiveLook',
                      style: UIUtils.titleMedium(context),
                    ),
                  ),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: const Icon(Icons.close_rounded, size: 20),
                    visualDensity: VisualDensity.compact,
                  ),
                ],
              ),
              if (!sessionReady)
                Container(
                  margin: const EdgeInsets.only(top: 6),
                  padding: UIUtils.paddingSM,
                  decoration: BoxDecoration(
                    color: LKColors.warning.withValues(alpha: 0.12),
                    borderRadius: UIUtils.borderRadiusAllSM,
                    border: Border.all(
                      color: LKColors.warning.withValues(alpha: 0.4),
                    ),
                  ),
                  child: Text(
                    'Démarrez d’abord la session d’affichage sur les lunettes pour tester les rendus texte, pictos et chrono.',
                    style: UIUtils.bodySmall(context).copyWith(
                      color: LKColors.warning,
                    ),
                  ),
                ),
              const SizedBox(height: 10),
              Expanded(
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _sectionTitle('1. Configuration ALooK & Polices'),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          _chipButton(
                            'cfgList',
                            () => _runTimed('cfgList', service.queryCfgList),
                          ),
                          _chipButton(
                            'cfgRead("ALooK")',
                            () => _runTimed(
                              'cfgRead(ALooK)',
                              () => service.queryCfgRead(kActiveLookSystemConfig),
                            ),
                          ),
                          _chipButton(
                            'cfgSet("ALooK")',
                            () => _runTimed(
                              'cfgSet(ALooK)',
                              () => service.selectConfig(kActiveLookSystemConfig),
                            ),
                          ),
                          _chipButton(
                            'fontList',
                            () => _runTimed('fontList', service.queryFontList),
                          ),
                          _chipButton(
                            'imgList',
                            () => _runTimed('imgList', service.queryImgList),
                          ),
                          _chipButton(
                            'animList',
                            () => _runTimed('animList', service.queryAnimList),
                          ),
                          _chipButton(
                            'layoutList',
                            () => _runTimed('layoutList', service.queryLayoutList),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      _sectionTitle('2. Texte centré (rotation 4, emPx = 39)'),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          _chipButton(
                            'Texte 1 ligne ("Hello world")',
                            () => _runTimed(
                              'txt 1L',
                              () => service.showMessage(
                                wrapGlassesText(toGlassesAscii('Hello world')),
                                const Duration(seconds: 4),
                              ),
                            ),
                          ),
                          _chipButton(
                            'Texte multi-lignes (70 car.)',
                            () => _runTimed(
                              'txt multi',
                              () => service.showMessage(
                                wrapGlassesText(
                                  toGlassesAscii(
                                    'Allez, plus vite ! Garde le rythme et respire bien',
                                  ),
                                ),
                                const Duration(seconds: 5),
                              ),
                            ),
                          ),
                          _chipButton(
                            'Clear écran',
                            () => _runTimed('clear', service.clearScreen),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Expanded(
                            child: _sectionTitle('3. Pictos & Animations ALooK'),
                          ),
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                'Fallback img',
                                style: UIUtils.bodySmall(context),
                              ),
                              Switch(
                                value: service.useAnimationFallbackImages,
                                onChanged: (val) {
                                  setState(() {
                                    service.useAnimationFallbackImages = val;
                                  });
                                },
                              ),
                            ],
                          ),
                        ],
                      ),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final icon in GlassesIcon.values)
                            _chipButton(
                              '${icon.wireName} (${icon.isAnimation ? "anim" : "img"} #${icon.assetId})',
                              () => _runTimed(
                                'icon ${icon.wireName}',
                                () async {
                                  final shown = await service.showIcon(
                                    icon,
                                    const Duration(seconds: 4),
                                  );
                                  if (shown) unawaited(BeepService.beep());
                                  return shown;
                                },
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      _sectionTitle('4 & 5. Chrono 01:30 + Superposition Texte'),
                      SegmentedButton<ChronoDisplayStyle>(
                        segments: const [
                          ButtonSegment(
                            value: ChronoDisplayStyle.layout11,
                            label: Text('Layout 11', style: TextStyle(fontSize: 11)),
                          ),
                          ButtonSegment(
                            value: ChronoDisplayStyle.layout43,
                            label: Text('Layout 43', style: TextStyle(fontSize: 11)),
                          ),
                          ButtonSegment(
                            value: ChronoDisplayStyle.centeredText,
                            label: Text('Texte centré', style: TextStyle(fontSize: 11)),
                          ),
                        ],
                        selected: {service.chronoDisplayStyle},
                        onSelectionChanged: (sel) {
                          setState(() {
                            service.chronoDisplayStyle = sel.first;
                          });
                        },
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          _chipButton(
                            'Décompte 01:30',
                            () => _runTimed(
                              'chrono down 01:30',
                              () => service.startChrono(
                                GlassesChronoMode.down,
                                valueMs: 90000,
                              ),
                            ),
                          ),
                          _chipButton(
                            'Décompte 00:05 (test bip 00:00)',
                            () => _runTimed(
                              'chrono down 00:05',
                              () => service.startChrono(
                                GlassesChronoMode.down,
                                valueMs: 5000,
                              ),
                            ),
                          ),
                          _chipButton(
                            'Compte 00:00 ↑',
                            () => _runTimed(
                              'chrono up',
                              () => service.startChrono(GlassesChronoMode.up),
                            ),
                          ),
                          _chipButton(
                            'Pause',
                            () => _runTimed('chrono pause', service.pauseChrono),
                          ),
                          _chipButton(
                            'Resume',
                            () => _runTimed('chrono resume', service.resumeChrono),
                          ),
                          _chipButton(
                            'Stop',
                            () => _runTimed('chrono stop', service.stopChrono),
                          ),
                          _chipButton(
                            'Texte 3s sur chrono',
                            () => _runTimed(
                              'overlay txt 3s',
                              () => service.showMessage(
                                wrapGlassesText('Sprint 3s !'),
                                const Duration(seconds: 3),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Journal TX / Latence BLE',
                    style: UIUtils.labelMedium(context).copyWith(
                      color: LKColors.textPrimary,
                    ),
                  ),
                  TextButton(
                    onPressed: () => setState(_logs.clear),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      minimumSize: const Size(48, 32),
                    ),
                    child: const Text('Effacer', style: TextStyle(fontSize: 11)),
                  ),
                ],
              ),
              Container(
                height: 120,
                padding: UIUtils.paddingSM,
                decoration: BoxDecoration(
                  color: LKColors.background,
                  borderRadius: UIUtils.borderRadiusAllSM,
                  border: Border.all(color: LKColors.border),
                ),
                child: _logs.isEmpty
                    ? Center(
                        child: Text(
                          'Aucune commande exécutée.',
                          style: UIUtils.bodySmall(context).copyWith(
                            color: LKColors.textHint,
                          ),
                        ),
                      )
                    : ListView.builder(
                        itemCount: _logs.length,
                        itemBuilder: (context, index) => Padding(
                          padding: const EdgeInsets.symmetric(vertical: 1.5),
                          child: SelectableText(
                            _logs[index],
                            style: const TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 10.5,
                              color: LKColors.textPrimary,
                            ),
                          ),
                        ),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sectionTitle(String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text(
        title,
        style: UIUtils.labelMedium(context).copyWith(
          color: LKColors.primary,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  Widget _chipButton(String label, VoidCallback onTap) {
    return OutlinedButton(
      onPressed: onTap,
      style: OutlinedButton.styleFrom(
        visualDensity: VisualDensity.compact,
        minimumSize: const Size(0, 36),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        side: const BorderSide(color: LKColors.border),
      ),
      child: Text(label, style: const TextStyle(fontSize: 11)),
    );
  }
}
