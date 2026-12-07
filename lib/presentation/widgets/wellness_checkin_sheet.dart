import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/api_service.dart';
import '../../data/training_models.dart';
import '../../theme.dart';
import '../utils/ui_utils.dart';

Future<bool?> showWellnessCheckinSheet(
  BuildContext context, {
  required String orgId,
  required String uid,
  bool? hasHealthConsent,
  ApiService? apiService,
  DateTime? now,
}) {
  return showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => WellnessCheckinSheet(
      orgId: orgId,
      uid: uid,
      hasHealthConsent: hasHealthConsent ?? false,
      apiService: apiService,
      now: now,
    ),
  );
}

class WellnessCheckinSheet extends StatefulWidget {
  const WellnessCheckinSheet({
    required this.orgId,
    required this.uid,
    this.hasHealthConsent = false,
    this.apiService,
    this.now,
    super.key,
  });

  final String orgId;
  final String uid;
  final bool hasHealthConsent;
  final ApiService? apiService;
  final DateTime? now;

  /// Incrémenté après chaque validation pour synchroniser l'accueil et les autres onglets.
  static final ValueNotifier<int> submissionVersion = ValueNotifier<int>(0);

  static String _storageKey({required String orgId, required String uid}) {
    return 'wellness_done_${uid.trim()}_${orgId.trim()}';
  }

  /// Indique si la forme du jour a déjà été enregistrée localement pour [day].
  static Future<bool> isCompletedForDay({
    required String orgId,
    required String uid,
    required DateTime day,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString(_storageKey(orgId: orgId, uid: uid)) ==
          formatIsoDate(day);
    } catch (_) {
      return false;
    }
  }

  /// Mémorise localement la validation de la forme du jour pour [day].
  static Future<void> markCompletedForDay({
    required String orgId,
    required String uid,
    required DateTime day,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _storageKey(orgId: orgId, uid: uid),
        formatIsoDate(day),
      );
    } catch (_) {
      // Ignore les erreurs de stockage local non critiques.
    }
    submissionVersion.value++;
  }

  @override
  State<WellnessCheckinSheet> createState() => _WellnessCheckinSheetState();
}

class _WellnessCheckinSheetState extends State<WellnessCheckinSheet> {
  double _sleepHours = 7.5;
  int _sleepQuality = 4;
  int _fatigue = 2;
  int _soreness = 2;
  int _stress = 2;
  int _mood = 4;

  bool _submitting = false;
  String? _error;

  ApiService get _api => widget.apiService ?? ApiService.instance;
  DateTime get _today => widget.now ?? DateTime.now();

  Future<void> _submit() async {
    if (_submitting) return;
    setState(() {
      _submitting = true;
      _error = null;
    });

    final today = _today;
    final entry = WellnessEntry(
      date: formatIsoDate(today),
      sleepH: double.parse(_sleepHours.toStringAsFixed(1)),
      sleepQuality: _sleepQuality,
      fatigue: _fatigue,
      soreness: _soreness,
      stress: _stress,
      mood: _mood,
    );

    try {
      await _api.submitWellness(
        widget.orgId,
        uid: widget.uid,
        entry: entry,
        includeHealthData: false,
      );
      await WellnessCheckinSheet.markCompletedForDay(
        orgId: widget.orgId,
        uid: widget.uid,
        day: today,
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() => _error = e.message);
    } catch (_) {
      if (!mounted) return;
      setState(
        () => _error = 'Impossible d\'enregistrer votre forme du jour.',
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);

    return Container(
      // Feuille ouverte à 90 % de la hauteur : en-tête fixe, contenu
      // scrollable et bouton de validation toujours visible en pied de page.
      constraints: BoxConstraints(maxHeight: mq.size.height * 0.9),
      decoration: const BoxDecoration(
        color: LKColors.surfaceElevated,
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(top: BorderSide(color: LKColors.border)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(
              UIUtils.lg,
              UIUtils.md,
              UIUtils.sm,
              0,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: LKColors.border,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                SizedBox(height: UIUtils.sm),
                Row(
                  children: [
                    const Icon(
                      Icons.favorite_outline_rounded,
                      color: LKColors.primary,
                    ),
                    SizedBox(width: UIUtils.sm),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Forme du jour',
                            style: UIUtils.titleLarge(context),
                          ),
                          Text(
                            'Check-in rapide (10 s) · ${formatIsoDate(_today)}',
                            style: UIUtils.bodySmall(context),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      onPressed:
                          _submitting ? null : () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                UIUtils.lg,
                UIUtils.sm,
                UIUtils.lg,
                UIUtils.md,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('Sommeil', style: UIUtils.titleSmall(context)),
                      Text(
                        '${_sleepHours.toStringAsFixed(1)} h',
                        style: UIUtils.titleSmall(context).copyWith(
                          color: LKColors.primary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  Slider(
                    value: _sleepHours,
                    min: 0,
                    max: 12,
                    divisions: 24,
                    activeColor: LKColors.primary,
                    onChanged: _submitting
                        ? null
                        : (v) => setState(() => _sleepHours = v),
                  ),
                  _ScaleRow(
                    label: 'Qualité du sommeil',
                    value: _sleepQuality,
                    lowLabel: 'Mauvaise',
                    highLabel: 'Excellente',
                    onChanged: (v) => setState(() => _sleepQuality = v),
                  ),
                  _ScaleRow(
                    label: 'Fatigue',
                    value: _fatigue,
                    lowLabel: 'Frais',
                    highLabel: 'Épuisé',
                    onChanged: (v) => setState(() => _fatigue = v),
                  ),
                  _ScaleRow(
                    label: 'Courbatures',
                    value: _soreness,
                    lowLabel: 'Aucune',
                    highLabel: 'Fortes',
                    onChanged: (v) => setState(() => _soreness = v),
                  ),
                  _ScaleRow(
                    label: 'Stress',
                    value: _stress,
                    lowLabel: 'Calme',
                    highLabel: 'Élevé',
                    onChanged: (v) => setState(() => _stress = v),
                  ),
                  _ScaleRow(
                    label: 'Humeur',
                    value: _mood,
                    lowLabel: 'Basse',
                    highLabel: 'Top',
                    onChanged: (v) => setState(() => _mood = v),
                  ),
                ],
              ),
            ),
          ),
          // Pied de page fixe : le bouton reste visible au-dessus de la barre
          // de navigation système (edge-to-edge) et du clavier.
          Container(
            padding: EdgeInsets.fromLTRB(
              UIUtils.lg,
              UIUtils.sm,
              UIUtils.lg,
              UIUtils.sm + mq.viewInsets.bottom,
            ),
            decoration: const BoxDecoration(
              color: LKColors.surfaceElevated,
              border: Border(top: BorderSide(color: LKColors.border, width: 0.6)),
            ),
            child: SafeArea(
              top: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_error != null) ...[
                    Text(
                      _error!,
                      style: UIUtils.bodySmall(context).copyWith(
                        color: LKColors.danger,
                      ),
                    ),
                    SizedBox(height: UIUtils.sm),
                  ],
                  FilledButton.icon(
                    onPressed: _submitting ? null : _submit,
                    style: FilledButton.styleFrom(
                      backgroundColor: LKColors.primary,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(
                        borderRadius: UIUtils.borderRadiusAllMD,
                      ),
                    ),
                    icon: _submitting
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.check_rounded),
                    label: Text(
                      _submitting
                          ? 'Enregistrement...'
                          : 'Valider ma forme du jour',
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ScaleRow extends StatelessWidget {
  const _ScaleRow({
    required this.label,
    required this.value,
    required this.lowLabel,
    required this.highLabel,
    required this.onChanged,
  });

  final String label;
  final int value;
  final String lowLabel;
  final String highLabel;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  label,
                  style: UIUtils.bodyMedium(context),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              SizedBox(width: UIUtils.sm),
              Flexible(
                child: Text(
                  '$lowLabel ↔ $highLabel',
                  style: UIUtils.bodySmall(context),
                  textAlign: TextAlign.end,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              for (var i = 1; i <= 5; i++) ...[
                Expanded(
                  child: Semantics(
                    container: true,
                    button: true,
                    selected: value == i,
                    label: '$label : $i sur 5',
                    child: InkWell(
                      borderRadius: UIUtils.borderRadiusAllSM,
                      onTap: () => onChanged(i),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 140),
                        constraints: const BoxConstraints(minHeight: 48),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: value == i
                              ? LKColors.primary
                              : LKColors.surface,
                          borderRadius: UIUtils.borderRadiusAllSM,
                          border: Border.all(
                            color: value == i
                                ? LKColors.primary
                                : LKColors.border,
                          ),
                        ),
                        child: ExcludeSemantics(
                          child: Text(
                            '$i',
                            style: UIUtils.labelLarge(context).copyWith(
                              color: value == i
                                  ? Colors.white
                                  : LKColors.textSecondary,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                if (i < 5) const SizedBox(width: 6),
              ],
            ],
          ),
        ],
      ),
    );
  }
}
