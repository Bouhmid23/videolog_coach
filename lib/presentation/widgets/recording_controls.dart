import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HapticFeedback;

import '../../core/recording_controller.dart';
import '../../theme.dart';
import '../utils/ui_utils.dart';

/// Bandeau permanent affiché pendant tout l'enregistrement du participant :
/// point rouge + « Vous êtes enregistré » + durée écoulée (`MM:SS`).
class ActiveRecordingBanner extends StatefulWidget {
  const ActiveRecordingBanner({
    required this.controller,
    this.outdoorSunMode = false,
    this.compact = false,
    super.key,
  });

  final RecordingController controller;
  final bool outdoorSunMode;
  final bool compact;

  @override
  State<ActiveRecordingBanner> createState() => _ActiveRecordingBannerState();
}

class _ActiveRecordingBannerState extends State<ActiveRecordingBanner> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onControllerChanged);
    _syncTicker();
  }

  @override
  void didUpdateWidget(covariant ActiveRecordingBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
      _syncTicker();
    }
  }

  void _onControllerChanged() {
    _syncTicker();
    if (mounted) setState(() {});
  }

  void _syncTicker() {
    if (widget.controller.isRecording) {
      _ticker ??= Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted && widget.controller.isRecording) {
          setState(() {});
        }
      });
    } else {
      _ticker?.cancel();
      _ticker = null;
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _ticker = null;
    widget.controller.removeListener(_onControllerChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.controller.isRecording) {
      return const SizedBox.shrink();
    }

    final durationLabel = RecordingController.formatDuration(
      widget.controller.activeDuration,
    );
    final outdoor = widget.outdoorSunMode;

    return IgnorePointer(
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: widget.compact ? 8 : 14,
          vertical: widget.compact ? 4 : 5,
        ),
        decoration: BoxDecoration(
          color: outdoor ? Colors.black : Colors.black.withValues(alpha: 0.84),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: outdoor ? Colors.white : LKColors.danger,
            width: outdoor ? 1.6 : 1.2,
          ),
          boxShadow: UIUtils.shadowMD,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: widget.compact ? 8 : 10,
              height: widget.compact ? 8 : 10,
              decoration: BoxDecoration(
                color: LKColors.danger,
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: LKColors.danger.withValues(alpha: 0.65),
                    blurRadius: 6,
                  ),
                ],
              ),
            ),
            SizedBox(width: widget.compact ? 6 : 8),
            Flexible(
              child: Text(
                'Vous êtes enregistré',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: widget.compact ? 11 : 12.5,
                  fontWeight: outdoor ? FontWeight.w900 : FontWeight.w700,
                  letterSpacing: 0.2,
                ),
              ),
            ),
            SizedBox(width: widget.compact ? 6 : 8),
            Text(
              durationLabel,
              style: TextStyle(
                color: LKColors.danger,
                fontSize: widget.compact ? 11 : 12.5,
                fontWeight: FontWeight.w800,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Boîte de dialogue affichée à la réception d'un `recording_request` du coach.
/// Se referme automatiquement au bout de [timeout] (60 s par défaut) en renvoyant `null`.
class RecordingRequestDialog extends StatefulWidget {
  const RecordingRequestDialog({
    this.timeout = const Duration(seconds: 60),
    super.key,
  });

  final Duration timeout;

  @override
  State<RecordingRequestDialog> createState() => _RecordingRequestDialogState();
}

class _RecordingRequestDialogState extends State<RecordingRequestDialog> {
  Timer? _timeoutTimer;

  @override
  void initState() {
    super.initState();
    _timeoutTimer = Timer(widget.timeout, () {
      if (mounted) {
        Navigator.of(context).pop<bool?>(null);
      }
    });
  }

  @override
  void dispose() {
    _timeoutTimer?.cancel();
    _timeoutTimer = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: AlertDialog(
        backgroundColor: LKColors.surfaceElevated,
        shape: RoundedRectangleBorder(borderRadius: UIUtils.borderRadiusAllMD),
        title: const Row(
          children: [
            Icon(
              Icons.fiber_manual_record_rounded,
              color: LKColors.danger,
              size: 22,
            ),
            SizedBox(width: 8),
            Expanded(
              child: Text('Votre coach souhaite enregistrer cette séance'),
            ),
          ],
        ),
        content: const Text(
          'Si vous acceptez, l\'enregistrement de votre vidéo démarrera '
          'immédiatement. Vous pourrez l\'arrêter à tout moment.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop<bool?>(false),
            style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
            child: const Text('Refuser'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop<bool?>(true),
            style: FilledButton.styleFrom(
              backgroundColor: LKColors.danger,
              foregroundColor: Colors.white,
              minimumSize: const Size(48, 48),
            ),
            child: const Text('Accepter'),
          ),
        ],
      ),
    );
  }
}

/// Indicateur compact ou bouton d'action d'enregistrement individuel.
class RecordingControls extends StatelessWidget {
  const RecordingControls({
    required this.controller,
    this.showActions = false,
    super.key,
  });

  final RecordingController controller;
  final bool showActions;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final isActive = controller.isRecording;
        final isPending = controller.isPending;
        final visible = showActions
            ? (controller.canControl ||
                  isActive ||
                  isPending ||
                  controller.loading)
            : (isActive || isPending || controller.loading);
        if (!visible) return const SizedBox.shrink();

        if (!showActions) {
          if (controller.loading || isPending) {
            return Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _ActivityIndicator(
                  color: isPending ? LKColors.warning : LKColors.textSecondary,
                  tooltip: controller.loading
                      ? controller.operationLabel
                      : controller.pendingLabel,
                ),
                const SizedBox(width: 4),
                _RecordingPill(
                  label: controller.loading
                      ? controller.operationLabel
                      : controller.pendingLabel,
                  color: isPending ? LKColors.warning : LKColors.textSecondary,
                ),
              ],
            );
          }
          if (isActive) {
            return const _RecordingPill(
              label: 'REC',
              color: LKColors.danger,
              icon: Icons.fiber_manual_record_rounded,
            );
          }
          return const SizedBox.shrink();
        }

        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (controller.error != null) ...[
              _errorButton(context),
              SizedBox(width: UIUtils.xs),
            ],
            if (controller.loading || isPending)
              SizedBox(
                height: 48,
                child: OutlinedButton.icon(
                  onPressed: null,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(48, 48),
                  ),
                  icon: const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  label: Text(
                    controller.loading
                        ? controller.operationLabel
                        : controller.pendingLabel,
                  ),
                ),
              )
            else if (isActive && controller.canControl)
              FilledButton.icon(
                onPressed: () => stopWithFeedback(context, controller),
                style: FilledButton.styleFrom(
                  backgroundColor: LKColors.danger,
                  foregroundColor: Colors.white,
                  minimumSize: const Size(48, 48),
                ),
                icon: const Icon(Icons.stop_circle_rounded, size: 20),
                label: const Text('Arrêter'),
              )
            else if (isActive)
              const _RecordingPill(
                label: 'REC',
                color: LKColors.danger,
                icon: Icons.fiber_manual_record_rounded,
              )
            else if (controller.canControl)
              FilledButton.icon(
                onPressed: () => startWithFeedback(context, controller),
                style: FilledButton.styleFrom(
                  backgroundColor: LKColors.surfaceElevated,
                  foregroundColor: LKColors.textPrimary,
                  minimumSize: const Size(48, 48),
                ),
                icon: const Icon(
                  Icons.fiber_manual_record_rounded,
                  size: 18,
                  color: LKColors.danger,
                ),
                label: const Text('Enregistrer ma séance'),
              ),
          ],
        );
      },
    );
  }

  static Future<bool?> showRecordingRequestDialog(
    BuildContext context, {
    Duration timeout = const Duration(seconds: 60),
  }) {
    return showDialog<bool?>(
      context: context,
      barrierDismissible: false,
      builder: (_) => RecordingRequestDialog(timeout: timeout),
    );
  }

  static Future<bool> startWithFeedback(
    BuildContext context,
    RecordingController controller,
  ) async {
    unawaited(HapticFeedback.mediumImpact());
    debugPrint(
      '[Recording UI] start requested '
      'participant=${controller.participantIdentity} '
      'canStart=${controller.canStart} canControl=${controller.canControl} '
      'loading=${controller.loading} status=${controller.state?.rawStatus}',
    );
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger != null) {
      _showTransient(messenger, 'Démarrage de l\'enregistrement…');
    }

    final started = await controller.start();
    if (!context.mounted) return started;

    final resultState = controller.state;
    final operationFailed = !started || resultState?.status == 'failed';
    final String message;
    if (!started) {
      message =
          controller.error ??
          controller.startBlockReason ??
          "Impossible de démarrer l'enregistrement.";
    } else if (resultState?.status == 'failed') {
      message =
          resultState?.error ?? 'Le serveur a signalé un échec de démarrage.';
    } else {
      message = 'Enregistrement démarré.';
    }

    debugPrint(
      '[Recording UI] start success=$started '
      'status=${controller.state?.rawStatus} error=${controller.error} '
      'block=${controller.startBlockReason}',
    );
    _showResult(context, controller, message, isError: operationFailed);
    return started;
  }

  static Future<bool> stopWithFeedback(
    BuildContext context,
    RecordingController controller,
  ) async {
    unawaited(HapticFeedback.mediumImpact());
    debugPrint(
      '[Recording UI] stop requested '
      'participant=${controller.participantIdentity} '
      'canStop=${controller.canStop} canControl=${controller.canControl} '
      'loading=${controller.loading} status=${controller.state?.rawStatus}',
    );
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger != null) {
      _showTransient(messenger, 'Arrêt de l\'enregistrement…');
    }

    final stopped = await controller.stop();
    if (!context.mounted) return stopped;

    final resultState = controller.state;
    final operationFailed = !stopped || resultState?.status == 'failed';
    final String message;
    if (!stopped) {
      message =
          controller.error ??
          controller.stopBlockReason ??
          "Impossible d'arrêter l'enregistrement.";
    } else if (resultState?.status == 'failed') {
      message = resultState?.error ?? "Le serveur a signalé un échec d'arrêt.";
    } else if (resultState?.isStopping == true) {
      message = "Arrêt demandé. Finalisation de l'enregistrement…";
    } else {
      message = 'Enregistrement arrêté.';
    }

    debugPrint(
      '[Recording UI] stop success=$stopped '
      'status=${controller.state?.rawStatus} error=${controller.error} '
      'block=${controller.stopBlockReason}',
    );
    _showResult(context, controller, message, isError: operationFailed);
    return stopped;
  }

  static void _showTransient(
    ScaffoldMessengerState messenger,
    String message,
  ) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          behavior: SnackBarBehavior.floating,
          margin: const EdgeInsets.fromLTRB(16, 0, 16, 96),
          duration: const Duration(seconds: 2),
        ),
      );
  }

  static void _showResult(
    BuildContext context,
    RecordingController controller,
    String message, {
    required bool isError,
  }) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          behavior: SnackBarBehavior.floating,
          margin: const EdgeInsets.fromLTRB(16, 0, 16, 96),
          duration: Duration(seconds: isError ? 5 : 3),
          action: isError && controller.error != null
              ? SnackBarAction(
                  label: 'Détails',
                  onPressed: () {
                    if (context.mounted) showErrorDialog(context, controller);
                  },
                )
              : null,
        ),
      );
  }

  Widget _errorButton(BuildContext context) {
    return Tooltip(
      message: controller.error!,
      preferBelow: false,
      child: IconButton(
        onPressed: () => showErrorDialog(context, controller),
        icon: const Icon(Icons.error_outline_rounded, size: 18),
        color: LKColors.danger,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
      ),
    );
  }

  static void showErrorDialog(
    BuildContext context,
    RecordingController controller,
  ) {
    final error = controller.error;
    if (error == null) return;
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Enregistrement'),
        content: SelectableText(error),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Fermer'),
          ),
        ],
      ),
    );
  }

  static void showServerFailureDialog(
    BuildContext context,
    RecordingController controller,
  ) {
    final detail = controller.state?.error;
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Échec de l’enregistrement'),
        content: Text(
          detail ?? 'Le serveur n\'a pas pu démarrer l\'enregistrement.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Fermer'),
          ),
        ],
      ),
    );
  }
}

class _RecordingPill extends StatelessWidget {
  const _RecordingPill({required this.label, required this.color, this.icon});

  final String label;
  final Color color;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(maxWidth: 112),
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: UIUtils.borderRadiusAllSM,
        border: Border.all(color: color.withValues(alpha: 0.35), width: 0.5),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 10, color: color),
            const SizedBox(width: 3),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: color,
                fontSize: 9,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.2,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ActivityIndicator extends StatelessWidget {
  const _ActivityIndicator({required this.color, required this.tooltip});

  final Color color;
  final String tooltip;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      preferBelow: false,
      child: SizedBox(
        width: 20,
        height: 20,
        child: Center(
          child: SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(
              strokeWidth: 1.8,
              valueColor: AlwaysStoppedAnimation<Color>(color),
            ),
          ),
        ),
      ),
    );
  }
}
