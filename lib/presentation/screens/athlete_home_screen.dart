import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../app_config.dart';
import '../../core/account_controller.dart';
import '../../core/api_service.dart';
import '../../core/auth_service.dart';
import '../../data/account_models.dart';
import '../../data/training_models.dart';
import '../../exts.dart';
import '../../theme.dart';
import '../utils/ui_utils.dart';
import '../widgets/athlete/athlete_home_cards.dart';
import '../widgets/athlete_profile_sheet.dart';
import '../widgets/notifications_sheet.dart';
import '../widgets/organization_hub_sheet.dart';
import '../widgets/pending_invitations_card.dart';
import '../widgets/planned_workout_sheet.dart';
import '../widgets/shimmer_skeleton.dart';
import '../widgets/wellness_checkin_sheet.dart';
import 'directory_screen.dart';

/// Accueil simplifié de l'athlète : forme du jour, séance du jour,
/// profil sportif basique et statut du consentement santé RGPD.
class AthleteHomeScreen extends StatefulWidget {
  const AthleteHomeScreen({
    this.apiService,
    this.accountController,
    this.now,
    this.onSelectTab,
    this.embeddedInShell = false,
    super.key,
  });

  final ApiService? apiService;
  final AccountController? accountController;
  final DateTime? now;
  final ValueChanged<int>? onSelectTab;
  final bool embeddedInShell;

  @override
  State<AthleteHomeScreen> createState() => _AthleteHomeScreenState();
}

class _AthleteHomeScreenState extends State<AthleteHomeScreen> {
  List<PlannedWorkout> _todayWorkouts = const [];
  List<CalendarGoal> _goals = const [];
  bool _hasTodayWellness = false;
  int _unreadNotifications = 0;
  bool _loading = true;
  bool _fetchInFlight = false;
  String? _error;
  String? _loadedOrgId;

  ApiService get _api => widget.apiService ?? ApiService.instance;
  AccountController get _account =>
      widget.accountController ?? AccountController.instance;
  DateTime get _today => widget.now ?? DateTime.now();
  List<InAppInvitation> get _pendingInvitations => _account.pendingInvitations;

  @override
  void initState() {
    super.initState();
    _account.addListener(_onAccountChanged);
    WellnessCheckinSheet.submissionVersion.addListener(_onWellnessSubmitted);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _initLoad();
      }
    });
  }

  @override
  void dispose() {
    _account.removeListener(_onAccountChanged);
    WellnessCheckinSheet.submissionVersion.removeListener(_onWellnessSubmitted);
    super.dispose();
  }

  Future<void> _onWellnessSubmitted() async {
    final orgId = _account.activeOrgId;
    final uid = _account.uid;
    if (!mounted || orgId == null || orgId.isEmpty || uid.isEmpty) return;
    final today = DateTime(_today.year, _today.month, _today.day);
    final completed = await WellnessCheckinSheet.isCompletedForDay(
      orgId: orgId,
      uid: uid,
      day: today,
    );
    if (mounted && completed && !_hasTodayWellness) {
      setState(() => _hasTodayWellness = true);
    }
  }

  void _onAccountChanged() {
    if (!mounted) return;
    final currentOrgId = _account.activeOrgId;
    setState(() {});
    if (!_fetchInFlight &&
        currentOrgId != null &&
        currentOrgId.isNotEmpty &&
        currentOrgId != _loadedOrgId) {
      _load(showSpinner: true);
    }
  }

  Future<void> _initLoad() async {
    if (!_account.hasLoaded) {
      await _account.refresh();
    }
    await _load();
  }

  Future<void> _load({bool showSpinner = true}) async {
    if (_fetchInFlight) return;
    _fetchInFlight = true;
    try {
      final orgId = _account.activeOrgId;
      final uid = _account.uid;
      _loadedOrgId = orgId;
      if (orgId == null || orgId.isEmpty || uid.isEmpty) {
        await _account.refreshInvitations();
        if (mounted) {
          setState(() {
            _loading = false;
            _todayWorkouts = const [];
            _goals = const [];
            _hasTodayWellness = false;
            _error = null;
          });
        }
        return;
      }

      if (showSpinner && mounted) {
        setState(() {
          _loading = true;
          _error = null;
        });
      }

      final today = DateTime(_today.year, _today.month, _today.day);
      final todayIso = formatIsoDate(today);

      final calendarFuture = _api.fetchCalendar(
        orgId,
        from: todayIso,
        to: todayIso,
        uid: uid,
      );
      final localWellnessFuture = WellnessCheckinSheet.isCompletedForDay(
        orgId: orgId,
        uid: uid,
        day: today,
      );
      final invitationsFuture = _account.refreshInvitations();
      final notificationsFuture = _fetchUnreadNotificationsSafe();
      final calendar = await calendarFuture;
      final localWellnessDone = await localWellnessFuture;
      await invitationsFuture;
      final unread = await notificationsFuture;
      if (!mounted) return;
      setState(() {
        _todayWorkouts = calendar.workoutsForDay(today);
        _goals = calendar.goals;
        _hasTodayWellness =
            calendar.hasWellnessForDay(today) || localWellnessDone;
        _unreadNotifications = unread;
        _error = null;
        _loading = false;
      });
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = 'Impossible de charger votre tableau de bord.';
        _loading = false;
      });
    } finally {
      _fetchInFlight = false;
    }
  }

  Future<void> _openWellness() async {
    final orgId = _account.activeOrgId;
    final uid = _account.uid;
    if (orgId == null || orgId.isEmpty || uid.isEmpty) return;

    final saved = await showWellnessCheckinSheet(
      context,
      orgId: orgId,
      uid: uid,
      apiService: _api,
      now: _today,
    );
    if (saved == true && mounted) {
      setState(() => _hasTodayWellness = true);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Forme du jour enregistrée.'),
          backgroundColor: LKColors.success,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Future<int> _fetchUnreadNotificationsSafe() async {
    try {
      final resp = await _api.fetchNotifications();
      return resp.unreadCount;
    } catch (_) {
      return 0;
    }
  }

  Future<void> _openNotifications() async {
    await showNotificationsSheet(
      context,
      apiService: _api,
      accountController: _account,
      onUnreadCountChanged: (count) {
        if (mounted) {
          setState(() => _unreadNotifications = count);
        }
      },
      onOpenCalendarTab: () => widget.onSelectTab?.call(1),
    );
  }

  Future<void> _openProfile() async {
    final updated = await showAthleteProfileSheet(context);
    if (updated != null && mounted) {
      await _load(showSpinner: false);
    }
  }

  Future<void> _openOrgHub() async {
    await showOrganizationHubSheet(
      context,
      apiService: _api,
      accountController: _account,
      initialInvitations: _pendingInvitations,
      onChanged: () {
        if (mounted) {
          _load(showSpinner: false);
        }
      },
    );
    if (mounted) {
      await _account.refreshInvitations();
    }
  }

  @override
  Widget build(BuildContext context) {
    final activeMembership = _account.activeMembership;

    return Scaffold(
      backgroundColor: LKColors.background,
      appBar: widget.embeddedInShell
          ? null
          : AppBar(
              backgroundColor: LKColors.surfaceElevated,
              surfaceTintColor: Colors.transparent,
              foregroundColor: LKColors.textPrimary,
              toolbarHeight: 72,
              title: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Accueil Athlète', style: UIUtils.titleMedium(context)),
                  if (activeMembership != null)
                    Text(
                      '${activeMembership.displayOrgName} • ${activeMembership.roleLabel}'
                      '${AppConfig.isLocal ? ' • LOCAL' : ''}',
                      style: UIUtils.bodySmall(context).copyWith(
                        color: AppConfig.isLocal
                            ? LKColors.warning
                            : LKColors.primary,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                      overflow: TextOverflow.ellipsis,
                    )
                  else
                    Text(
                      AppConfig.isLocal
                          ? 'LOCAL · ${AppConfig.apiBaseUrl}'
                          : 'Forme, séance & profil santé',
                      style: UIUtils.bodySmall(context).copyWith(
                        color: AppConfig.isLocal
                            ? LKColors.warning
                            : LKColors.textHint,
                        fontSize: 11,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                ],
              ),
              actions: [
                IconButton(
                  constraints: const BoxConstraints(
                    minWidth: 48,
                    minHeight: 48,
                  ),
                  tooltip: 'Notifications',
                  onPressed: _openNotifications,
                  icon: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      UIUtils.textPrimaryIcon(
                        Icons.notifications_outlined,
                        size: 22,
                      ),
                      if (_unreadNotifications > 0)
                        Positioned(
                          right: -4,
                          top: -4,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: LKColors.danger,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              _unreadNotifications > 99
                                  ? '99+'
                                  : '$_unreadNotifications',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                IconButton(
                  constraints: const BoxConstraints(
                    minWidth: 48,
                    minHeight: 48,
                  ),
                  tooltip: 'Mes clubs, coachs & invitations',
                  onPressed: _openOrgHub,
                  icon: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      UIUtils.textPrimaryIcon(
                        Icons.apartment_rounded,
                        size: 22,
                      ),
                      if (_pendingInvitations.isNotEmpty)
                        Positioned(
                          right: -4,
                          top: -4,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 1,
                            ),
                            decoration: BoxDecoration(
                              color: LKColors.primary,
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              '${_pendingInvitations.length}',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 10.5,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                IconButton(
                  constraints: const BoxConstraints(
                    minWidth: 48,
                    minHeight: 48,
                  ),
                  onPressed: _openProfile,
                  icon: UIUtils.textPrimaryIcon(
                    Icons.monitor_heart_outlined,
                    size: 22,
                  ),
                  tooltip: 'Profil sportif & consentement RGPD',
                ),
                PopupMenuButton<String>(
                  tooltip: 'Plus d’options',
                  color: LKColors.surfaceElevated,
                  icon: UIUtils.textPrimaryIcon(
                    Icons.more_vert_rounded,
                    size: 22,
                  ),
                  constraints: const BoxConstraints(
                    minWidth: 48,
                    minHeight: 48,
                  ),
                  onSelected: (value) async {
                    if (value == 'refresh') {
                      if (!_loading) await _load(showSpinner: false);
                    } else if (value == 'sign_out') {
                      final confirmed = await context.showSignOutDialog();
                      if (confirmed == true) {
                        await AuthService.instance.signOut();
                      }
                    }
                  },
                  itemBuilder: (ctx) => [
                    PopupMenuItem<String>(
                      value: 'refresh',
                      enabled: !_loading,
                      child: const Row(
                        children: [
                          Icon(
                            Icons.refresh_rounded,
                            size: 18,
                            color: LKColors.textPrimary,
                          ),
                          SizedBox(width: 10),
                          Text('Actualiser'),
                        ],
                      ),
                    ),
                    const PopupMenuItem<String>(
                      value: 'sign_out',
                      child: Row(
                        children: [
                          Icon(
                            Icons.logout_rounded,
                            size: 18,
                            color: LKColors.danger,
                          ),
                          SizedBox(width: 10),
                          Text(
                            'Se déconnecter',
                            style: TextStyle(color: LKColors.danger),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
      body: SafeArea(
        child: RefreshIndicator(
          color: LKColors.primary,
          onRefresh: () => _load(showSpinner: false),
          child: _buildBody(context),
        ),
      ),
    );
  }

  Widget _buildPendingInvitationsSection() {
    if (_pendingInvitations.isEmpty) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: EdgeInsets.only(bottom: UIUtils.md),
      child: PendingInvitationsCard(
        invitations: _pendingInvitations,
        apiService: _api,
        accountController: _account,
        onInvitationHandled: ({
          required bool accepted,
          required InAppInvitation invitation,
        }) async {
          if (!mounted) return;
          if (accepted) {
            await _load(showSpinner: false);
          }
        },
      ),
    );
  }

  Widget _buildBody(BuildContext context) {
    final orgId = _account.activeOrgId;
    if (orgId == null || orgId.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: UIUtils.paddingXL,
        children: [
          _buildPendingInvitationsSection(),
          SizedBox(height: UIUtils.xl),
          const Icon(
            Icons.apartment_rounded,
            size: 48,
            color: LKColors.textHint,
          ),
          SizedBox(height: UIUtils.md),
          Text(
            'Aucune organisation active',
            textAlign: TextAlign.center,
            style: UIUtils.titleMedium(context),
          ),
          SizedBox(height: UIUtils.xs),
          Text(
            'Rejoignez un club ou un coach depuis l\'annuaire pour accéder à votre espace athlète.',
            textAlign: TextAlign.center,
            style: UIUtils.bodySmall(context),
          ),
          SizedBox(height: UIUtils.lg),
          Center(
            child: FilledButton.icon(
              onPressed: () {
                final router = GoRouter.maybeOf(context);
                if (router != null) {
                  context.push('/directory');
                } else {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => DirectoryScreen(
                        apiService: _api,
                        accountController: _account,
                      ),
                    ),
                  );
                }
              },
              icon: const Icon(Icons.explore_rounded, size: 18),
              label: const Text('Explorer les clubs & coachs'),
            ),
          ),
          SizedBox(height: UIUtils.sm),
          Center(
            child: TextButton.icon(
              onPressed: () {
                final router = GoRouter.maybeOf(context);
                if (router != null) {
                  context.push('/directory?tab=requests');
                } else {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => DirectoryScreen(
                        initialTabIndex: 1,
                        apiService: _api,
                        accountController: _account,
                      ),
                    ),
                  );
                }
              },
              icon: const Icon(Icons.hourglass_top_rounded, size: 16),
              label: const Text('Mes demandes d\'adhésion'),
            ),
          ),
        ],
      );
    }

    if (_loading) {
      return const RoomsListSkeleton();
    }

    if (_error != null) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: UIUtils.paddingXL,
        children: [
          _buildPendingInvitationsSection(),
          SizedBox(height: UIUtils.xl),
          const Icon(
            Icons.cloud_off_rounded,
            size: 48,
            color: LKColors.danger,
          ),
          SizedBox(height: UIUtils.md),
          Text(
            _error!,
            textAlign: TextAlign.center,
            style: UIUtils.bodyMedium(context),
          ),
          SizedBox(height: UIUtils.lg),
          Center(
            child: FilledButton.icon(
              onPressed: () => _load(),
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Réessayer'),
            ),
          ),
        ],
      );
    }

    final hasConsent = _account.hasHealthConsent;

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: UIUtils.paddingLG,
      children: [
        _buildPendingInvitationsSection(),

        // Séance du jour (information principale, affichée en premier)
        Text('Séance du jour', style: UIUtils.titleSmall(context)),
        SizedBox(height: UIUtils.sm),
        if (_todayWorkouts.isEmpty)
          Container(
            padding: UIUtils.paddingMD,
            decoration: BoxDecoration(
              color: LKColors.surfaceElevated,
              borderRadius: UIUtils.borderRadiusAllMD,
              border: Border.all(color: LKColors.border, width: 0.6),
            ),
            child: Row(
              children: [
                const Icon(
                  Icons.self_improvement_rounded,
                  color: LKColors.textHint,
                  size: 20,
                ),
                SizedBox(width: UIUtils.md),
                Expanded(
                  child: Text(
                    'Aucune séance planifiée aujourd\'hui.',
                    style: UIUtils.bodySmall(context),
                  ),
                ),
              ],
            ),
          )
        else
          for (final workout in _todayWorkouts) ...[
            AthleteTodayWorkoutCard(
              workout: workout,
              onTap: () => showPlannedWorkoutSheet(
                context,
                orgId: orgId,
                workout: workout,
                apiService: _api,
              ),
            ),
            SizedBox(height: UIUtils.sm),
          ],

        // Check-in Forme du jour (uniquement si non renseignée pour le jour J)
        if (!_hasTodayWellness) ...[
          SizedBox(height: UIUtils.md),
          AthleteWellnessQuickCard(onTap: _openWellness),
        ],

        // Consentement santé : uniquement tant qu'il n'est pas accordé
        if (!hasConsent) ...[
          SizedBox(height: UIUtils.md),
          AthleteConsentBanner(onTap: _openProfile),
        ],

        if (_goals.isNotEmpty) ...[
          SizedBox(height: UIUtils.lg),
          Text('Objectifs à venir', style: UIUtils.titleSmall(context)),
          SizedBox(height: UIUtils.sm),
          for (final goal in _goals) ...[
            AthleteGoalCard(goal: goal, today: _today),
            SizedBox(height: UIUtils.sm),
          ],
        ],
        SizedBox(height: UIUtils.xl),
      ],
    );
  }
}
