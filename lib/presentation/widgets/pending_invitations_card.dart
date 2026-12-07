import 'package:flutter/material.dart';

import '../../core/account_controller.dart';
import '../../core/api_service.dart';
import '../../data/account_models.dart';
import '../../theme.dart';
import '../utils/ui_utils.dart';

/// Affiche les invitations in-app reçues (`/v1/me/invitations`),
/// avec une carte par invitation et les boutons « Accepter » et « Refuser ».
class PendingInvitationsCard extends StatefulWidget {
  const PendingInvitationsCard({
    required this.invitations,
    this.apiService,
    this.accountController,
    this.onInvitationHandled,
    super.key,
  });

  final List<InAppInvitation> invitations;
  final ApiService? apiService;
  final AccountController? accountController;
  final Future<void> Function({
    required bool accepted,
    required InAppInvitation invitation,
  })? onInvitationHandled;

  /// Formule le texte principal de la carte d'invitation.
  static String titleFor(InAppInvitation inv) {
    final inviter = inv.inviterName?.trim() ?? '';
    if (inviter.isNotEmpty) {
      return '$inviter vous invite à rejoindre ${inv.orgName}';
    }
    return 'Vous êtes invité à rejoindre ${inv.orgName}';
  }

  /// Traduit en français clair les erreurs d'acceptation / refus d'invitation
  /// (expirée, adresse e-mail différente, déjà utilisée, réseau).
  static String errorMessageFor(Object error) {
    if (error is ApiException) {
      final code = error.statusCode;
      final lower = '${error.detail ?? ''} ${error.message}'.toLowerCase();

      if (code == 0) {
        return error.message.isNotEmpty
            ? error.message
            : 'Connexion réseau indisponible. Vérifiez votre connexion Internet et réessayez.';
      }
      if (code == 403) {
        return 'Cette invitation est destinée à une autre adresse e-mail. '
            'Connectez-vous avec l\'adresse invitée.';
      }
      if (code == 410 ||
          (code >= 400 && code < 500 && lower.contains('expir'))) {
        return 'Cette invitation a expiré, demandez-en une nouvelle à votre coach';
      }
      if (code == 409 ||
          (code >= 400 &&
              code < 500 &&
              (lower.contains('already') ||
                  lower.contains('used') ||
                  lower.contains('accepted') ||
                  lower.contains('declined') ||
                  lower.contains('revoked') ||
                  lower.contains('utilis')))) {
        return 'Cette invitation a déjà été utilisée ou n\'est plus valide.';
      }
      if (code == 404) {
        return 'Cette invitation a expiré, demandez-en une nouvelle à votre coach';
      }
      if (code >= 400 && code < 500) {
        return 'Cette invitation n\'est plus disponible, demandez-en une nouvelle à votre coach.';
      }
      return error.message;
    }
    return 'Erreur réseau. Vérifiez votre connexion Internet et réessayez.';
  }

  static bool _isExpiredOrConsumedError(ApiException error) {
    final code = error.statusCode;
    if (code == 404 || code == 409 || code == 410) return true;
    if (code < 400 || code >= 500 || code == 403) return false;
    final lower = '${error.detail ?? ''} ${error.message}'.toLowerCase();
    return lower.contains('expir') ||
        lower.contains('already') ||
        lower.contains('used') ||
        lower.contains('accepted') ||
        lower.contains('declined') ||
        lower.contains('revoked') ||
        lower.contains('utilis');
  }

  @override
  State<PendingInvitationsCard> createState() => _PendingInvitationsCardState();
}

class _PendingInvitationsCardState extends State<PendingInvitationsCard> {
  String? _busyInvitationId;
  bool _busyAccepting = false;

  ApiService get _api => widget.apiService ?? ApiService.instance;
  AccountController get _account =>
      widget.accountController ?? AccountController.instance;

  Future<void> _handleDecision(
    InAppInvitation inv, {
    required bool accept,
  }) async {
    if (_busyInvitationId != null) return;
    setState(() {
      _busyInvitationId = inv.id;
      _busyAccepting = accept;
    });

    try {
      if (accept) {
        final response = await _api.acceptMyInvitation(inv.id);
        final responseOrgId = (response['org_id'] as String?)?.trim() ?? '';
        final targetOrgId =
            responseOrgId.isNotEmpty ? responseOrgId : inv.orgId.trim();

        _account.removePendingInvitation(inv.id);
        await _account.refresh(syncAthleteProfile: false);
        if (targetOrgId.isNotEmpty) {
          await _account.selectOrganization(targetOrgId);
        }
      } else {
        await _api.declineMyInvitation(inv.id);
        _account.removePendingInvitation(inv.id);
      }

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            accept
                ? 'Vous avez rejoint ${inv.orgName}.'
                : 'Invitation de ${inv.orgName} refusée.',
          ),
          backgroundColor: accept ? LKColors.success : LKColors.surfaceElevated,
          behavior: SnackBarBehavior.floating,
        ),
      );
      await widget.onInvitationHandled?.call(
        accepted: accept,
        invitation: inv,
      );
    } on ApiException catch (e) {
      if (PendingInvitationsCard._isExpiredOrConsumedError(e)) {
        _account.removePendingInvitation(inv.id);
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(PendingInvitationsCard.errorMessageFor(e)),
          backgroundColor: LKColors.danger,
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 5),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(PendingInvitationsCard.errorMessageFor(e)),
          backgroundColor: LKColors.danger,
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 5),
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _busyInvitationId = null;
          _busyAccepting = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.invitations.isEmpty) {
      return const SizedBox.shrink();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < widget.invitations.length; i++) ...[
          if (i > 0) SizedBox(height: UIUtils.sm),
          _buildInvitationCard(context, widget.invitations[i]),
        ],
      ],
    );
  }

  Widget _buildInvitationCard(BuildContext context, InAppInvitation inv) {
    final busy = _busyInvitationId == inv.id;
    final disabled = _busyInvitationId != null;

    return Card(
      key: ValueKey('invitation_card_${inv.id}'),
      margin: EdgeInsets.zero,
      color: LKColors.surfaceElevated,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: UIUtils.borderRadiusAllLG,
        side: BorderSide(color: LKColors.primary.withValues(alpha: 0.45)),
      ),
      child: Padding(
        padding: UIUtils.paddingMD,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: LKColors.primary.withValues(alpha: 0.14),
                    borderRadius: UIUtils.borderRadiusAllMD,
                  ),
                  child: const Icon(
                    Icons.mark_email_unread_rounded,
                    color: LKColors.primary,
                    size: 18,
                  ),
                ),
                SizedBox(width: UIUtils.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        PendingInvitationsCard.titleFor(inv),
                        style: UIUtils.bodyMedium(context).copyWith(
                          color: LKColors.textPrimary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: LKColors.primary.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '${inv.orgTypeLabel} · ${inv.roleLabel}',
                          style: const TextStyle(
                            color: LKColors.primary,
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            SizedBox(height: UIUtils.md),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    onPressed: disabled
                        ? null
                        : () => _handleDecision(inv, accept: false),
                    child: busy && !_busyAccepting
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('Refuser'),
                  ),
                ),
                SizedBox(width: UIUtils.sm),
                Expanded(
                  child: FilledButton(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(48, 48),
                    ),
                    onPressed: disabled
                        ? null
                        : () => _handleDecision(inv, accept: true),
                    child: busy && _busyAccepting
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Text('Accepter'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
