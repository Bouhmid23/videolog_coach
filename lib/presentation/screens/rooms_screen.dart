import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../app_config.dart';
import '../../core/account_controller.dart';
import '../../core/api_service.dart';
import '../../core/auth_service.dart';
import '../../data/athlete_profile.dart';
import '../../data/mobile_room.dart';
import '../../data/session_models.dart';
import '../../exts.dart';
import '../../theme.dart';
import '../utils/ui_utils.dart';
import '../widgets/athlete_profile_sheet.dart';
import '../widgets/create_session_sheet.dart';
import '../widgets/organization_hub_sheet.dart';
import '../widgets/rooms/rooms_cards.dart';
import '../widgets/shimmer_skeleton.dart';

class RoomsScreen extends StatefulWidget {
  const RoomsScreen({
    this.embeddedInShell = false,
    this.apiService,
    this.accountController,
    super.key,
  });

  final bool embeddedInShell;
  final ApiService? apiService;
  final AccountController? accountController;

  @override
  State<RoomsScreen> createState() => _RoomsScreenState();
}

class _RoomsScreenState extends State<RoomsScreen> {
  List<MobileRoom> _rooms = const [];
  List<OrgSession> _orgSessions = const [];
  AthleteProfile _athleteProfile = const AthleteProfile();
  bool _loading = true;
  String? _error;
  String? _loadedOrgId;

  ApiService get _api => widget.apiService ?? ApiService.instance;
  AccountController get _account =>
      widget.accountController ?? AccountController.instance;

  /// Sessions en direct filtrées exclusivement sur l'organisme actif.
  List<MobileRoom> get _visibleRooms {
    final orgId = _account.activeOrgId;
    if (orgId == null || orgId.isEmpty) return const [];
    final orgRoomNames = _orgSessions.map((s) => s.roomName).toSet();
    return _rooms.where((room) {
      final roomOrgId = room.orgId?.trim();
      if (roomOrgId != null && roomOrgId.isNotEmpty) {
        return roomOrgId == orgId;
      }
      return orgRoomNames.contains(room.name);
    }).toList(growable: false);
  }

  int get _liveCount =>
      _visibleRooms.where((r) => r.participantCount > 0).length;
  int get _recordingCount => _visibleRooms.where((r) => r.isRecording).length;

  @override
  void initState() {
    super.initState();
    _account.addListener(_onAccountChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _initLoad();
      }
    });
  }

  @override
  void dispose() {
    _account.removeListener(_onAccountChanged);
    super.dispose();
  }

  void _onAccountChanged() {
    if (!mounted) return;
    _loadAthleteProfile();
    final currentOrgId = _account.activeOrgId;
    setState(() {});
    if (!_loading && currentOrgId != _loadedOrgId) {
      _load(showSpinner: true);
    }
  }

  Future<void> _initLoad() async {
    if (!_account.hasLoaded) {
      await _account.refresh();
    }
    await _loadAthleteProfile();
    await _load();
  }

  Future<void> _loadAthleteProfile() async {
    final profile = await AthleteProfile.load();
    if (!mounted) return;
    setState(() => _athleteProfile = profile);
  }

  Future<void> _editAthleteProfile() async {
    final updated = await showAthleteProfileSheet(
      context,
      initialProfile: _athleteProfile,
      apiService: _api,
      accountController: _account,
    );
    if (updated != null && mounted) {
      setState(() => _athleteProfile = updated);
    }
  }

  Future<void> _load({bool showSpinner = true}) async {
    final orgId = _account.activeOrgId;
    _loadedOrgId = orgId;
    if (orgId == null || orgId.isEmpty) {
      if (mounted) {
        setState(() {
          _rooms = const [];
          _orgSessions = const [];
          _error = null;
          _loading = false;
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

    try {
      final results = await Future.wait<dynamic>([
        _api.fetchRooms(),
        _api.fetchOrgSessions(orgId),
      ]);
      if (!mounted) return;
      setState(() {
        _rooms = results[0] as List<MobileRoom>;
        _orgSessions = results[1] as List<OrgSession>;
        _error = null;
        _loading = false;
      });
    } on ApiException catch (error) {
      if (error.isUnauthorized) {
        await AuthService.instance.signOut();
        return;
      }
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = 'Impossible de charger les sessions.';
        _loading = false;
      });
    }
  }

  Future<void> _openRoom(MobileRoom room) async {
    await context.push(
      '/connect/${Uri.encodeComponent(room.name)}',
      extra: room,
    );
    if (mounted) {
      unawaited(_load(showSpinner: false));
    }
  }

  Future<void> _openReplay(String orgId, String roomName) async {
    await context.push(
      '/sessions/${Uri.encodeComponent(orgId)}/${Uri.encodeComponent(roomName)}',
    );
  }

  Future<void> _createSession() async {
    final orgId = _account.activeOrgId;
    if (orgId == null || orgId.isEmpty) return;

    final created = await showCreateSessionSheet(context, orgId: orgId);
    if (created == null || !mounted) return;

    await _load(showSpinner: false);
    if (!mounted) return;

    final joinNow = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Session créée'),
        content: Text(
          '« ${created.displayTitle} » est prête. Voulez-vous rejoindre le flux en direct maintenant ?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Plus tard'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Rejoindre'),
          ),
        ],
      ),
    );

    if (joinNow == true && mounted) {
      await _openRoom(
        MobileRoom(
          name: created.roomName,
          title: created.title,
          orgId: created.orgId,
          participantCount: 0,
          recording: false,
          recordingStatus: 'not_started',
          canControlRecording: _account.canManageSessions,
        ),
      );
    }
  }

  Widget _buildOrgFilterBar(BuildContext context) {
    final memberships = _account.memberships;
    if (memberships.length <= 1) return const SizedBox.shrink();

    final activeOrgId = _account.activeOrgId;
    return Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(
        horizontal: UIUtils.lg,
        vertical: UIUtils.sm,
      ),
      decoration: const BoxDecoration(
        color: LKColors.surfaceElevated,
        border: Border(
          bottom: BorderSide(color: LKColors.border, width: 0.6),
        ),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (var i = 0; i < memberships.length; i++) ...[
              if (i > 0) SizedBox(width: UIUtils.sm),
              ChoiceChip(
                avatar: Icon(
                  Icons.apartment_rounded,
                  size: 15,
                  color: memberships[i].orgId == activeOrgId
                      ? LKColors.primary
                      : LKColors.textSecondary,
                ),
                label: Text(memberships[i].displayOrgName),
                selected: memberships[i].orgId == activeOrgId,
                selectedColor: LKColors.primary.withValues(alpha: 0.18),
                backgroundColor: LKColors.surface,
                side: BorderSide(
                  color: memberships[i].orgId == activeOrgId
                      ? LKColors.primary
                      : LKColors.border,
                ),
                labelStyle: UIUtils.bodySmall(context).copyWith(
                  color: memberships[i].orgId == activeOrgId
                      ? LKColors.primary
                      : LKColors.textPrimary,
                  fontWeight: memberships[i].orgId == activeOrgId
                      ? FontWeight.w700
                      : FontWeight.w500,
                ),
                onSelected: (selected) {
                  if (selected && memberships[i].orgId != activeOrgId) {
                    unawaited(_account.selectOrganization(memberships[i].orgId));
                  }
                },
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildCreateSessionButton(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      child: FilledButton.icon(
        onPressed: _createSession,
        icon: const Icon(Icons.add_rounded, size: 18),
        label: const Text('Nouvelle session'),
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 44),
          shape: RoundedRectangleBorder(
            borderRadius: UIUtils.borderRadiusAllMD,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final account = _account;
    final activeMembership = account.activeMembership;

    return DefaultTabController(
      length: 2,
      child: Scaffold(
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
                    Text(
                      'Sessions sportives',
                      style: UIUtils.titleMedium(context),
                    ),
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
                            : 'Coaching en direct',
                        style: UIUtils.bodySmall(context).copyWith(
                          color: AppConfig.isLocal
                              ? LKColors.warning
                              : LKColors.textHint,
                          fontSize: 11,
                          fontWeight: AppConfig.isLocal
                              ? FontWeight.w600
                              : FontWeight.normal,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                  ],
                ),
                elevation: 0,
                shadowColor: Colors.transparent,
                actions: [
                  IconButton(
                    constraints: const BoxConstraints(
                      minWidth: 48,
                      minHeight: 48,
                    ),
                    tooltip: 'Mes clubs, coachs & invitations',
                    icon: UIUtils.textPrimaryIcon(
                      Icons.apartment_rounded,
                      size: 22,
                    ),
                    onPressed: () => showOrganizationHubSheet(
                      context,
                      apiService: _api,
                      accountController: _account,
                      onChanged: () {
                        if (mounted) {
                          _load(showSpinner: false);
                        }
                      },
                    ),
                  ),
                  IconButton(
                    constraints: const BoxConstraints(
                      minWidth: 48,
                      minHeight: 48,
                    ),
                    onPressed: _editAthleteProfile,
                    icon: UIUtils.textPrimaryIcon(
                      Icons.monitor_heart_outlined,
                      size: 24,
                    ),
                    tooltip: 'Profil sportif & santé',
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
                  SizedBox(width: UIUtils.xs),
                ],
                bottom: const TabBar(
                  indicatorColor: LKColors.primary,
                  labelColor: LKColors.primary,
                  labelStyle: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                  unselectedLabelColor: LKColors.textSecondary,
                  tabs: [
                    Tab(text: 'En direct'),
                    Tab(text: 'Relecture'),
                  ],
                ),
              ),
        body: SafeArea(
          child: Column(
            children: [
              if (widget.embeddedInShell)
                Container(
                  decoration: const BoxDecoration(
                    color: LKColors.surfaceElevated,
                    border: Border(
                      bottom: BorderSide(color: LKColors.border, width: 0.8),
                    ),
                  ),
                  child: const TabBar(
                    indicatorColor: LKColors.primary,
                    labelColor: LKColors.primary,
                    unselectedLabelColor: LKColors.textSecondary,
                    tabs: [
                      Tab(text: 'En direct'),
                      Tab(text: 'Relecture'),
                    ],
                  ),
                ),
              _buildOrgFilterBar(context),
              Expanded(
                child: TabBarView(
                  children: [
                    RefreshIndicator(
                      color: LKColors.primary,
                      onRefresh: () => _load(showSpinner: false),
                      child: _buildLiveTab(context),
                    ),
                    RefreshIndicator(
                      color: LKColors.primary,
                      onRefresh: () => _load(showSpinner: false),
                      child: _buildOrgSessionsTab(context),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLiveTab(BuildContext context) {
    if (_loading) {
      return const RoomsListSkeleton();
    }

    final orgId = _account.activeOrgId;
    if (orgId == null || orgId.isEmpty) {
      return RoomsMessageState(
        icon: Icons.apartment_rounded,
        title: 'Aucune organisation active',
        message: 'Finalisez votre onboarding ou acceptez une invitation.',
        actionLabel: 'Actualiser',
        onAction: _load,
      );
    }

    if (_error != null) {
      return RoomsMessageState(
        icon: Icons.cloud_off_rounded,
        title: 'Sessions indisponibles',
        message: _error!,
        actionLabel: 'Réessayer',
        onAction: _load,
      );
    }

    final canCreate = _account.canManageSessions && orgId.isNotEmpty;
    final rooms = _visibleRooms;
    final orgName = _account.activeMembership?.displayOrgName;
    if (rooms.isEmpty) {
      return RoomsMessageState(
        icon: Icons.videocam_off_rounded,
        title: 'Aucune session en cours',
        message: orgName != null && orgName.isNotEmpty
            ? 'Aucune session active n\'est ouverte pour $orgName actuellement. '
                'Consultez l\'onglet Relecture ou changez d\'organisme.'
            : 'Aucune session active n\'est ouverte pour votre compte actuellement. '
                'Consultez l\'onglet Relecture ou créez une session.',
        actionLabel: 'Actualiser',
        onAction: _load,
        topWidget: canCreate ? _buildCreateSessionButton(context) : null,
      );
    }

    return ListView.separated(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(
        UIUtils.lg,
        UIUtils.md,
        UIUtils.lg,
        UIUtils.xl,
      ),
      itemCount: rooms.length + 1,
      separatorBuilder: (_, _) => SizedBox(height: UIUtils.md),
      itemBuilder: (context, index) {
        if (index == 0) {
          final header = RoomsHeaderCard(
            displayName: _account.displayName,
            orgName: orgName,
            athleteProfile: _athleteProfile,
            roomsCount: rooms.length,
            liveCount: _liveCount,
            recordingCount: _recordingCount,
            onEditAthleteProfile: _editAthleteProfile,
          );
          if (!canCreate) return header;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildCreateSessionButton(context),
              SizedBox(height: UIUtils.md),
              header,
            ],
          );
        }
        final room = rooms[index - 1];
        return MobileRoomCard(
          room: room,
          effectiveOrgId: orgId,
          onJoin: () => _openRoom(room),
          onOpenReplay: () => _openReplay(orgId, room.name),
        );
      },
    );
  }

  Widget _buildOrgSessionsTab(BuildContext context) {
    if (_loading) {
      return const RoomsListSkeleton();
    }

    final orgId = _account.activeOrgId;
    if (orgId == null || orgId.isEmpty) {
      return RoomsMessageState(
        icon: Icons.apartment_rounded,
        title: 'Aucune organisation active',
        message: 'Finalisez votre onboarding ou acceptez une invitation.',
        actionLabel: 'Actualiser',
        onAction: _load,
      );
    }

    if (_orgSessions.isEmpty) {
      return RoomsMessageState(
        icon: Icons.video_library_outlined,
        title: 'Aucune session enregistrée',
        message:
            'Les sessions créées dans votre organisation apparaîtront ici avec leur vidéo, télémétrie et marqueurs.',
        actionLabel: 'Actualiser',
        onAction: _load,
      );
    }

    return ListView.separated(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(
        UIUtils.lg,
        UIUtils.md,
        UIUtils.lg,
        UIUtils.xl,
      ),
      itemCount: _orgSessions.length,
      separatorBuilder: (_, _) => SizedBox(height: UIUtils.md),
      itemBuilder: (context, index) {
        final session = _orgSessions[index];
        return OrgSessionCard(
          session: session,
          onTap: () => _openReplay(orgId, session.roomName),
        );
      },
    );
  }
}
