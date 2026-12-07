import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:videolog_coach/core/account_controller.dart';
import 'package:videolog_coach/core/api_service.dart';
import 'package:videolog_coach/core/auth_service.dart';
import 'package:videolog_coach/data/athlete_profile.dart';
import 'package:videolog_coach/presentation/screens/rooms_screen.dart';
import 'package:videolog_coach/presentation/widgets/athlete_profile_sheet.dart';
import 'package:videolog_coach/presentation/widgets/rooms/rooms_cards.dart';

class _InMemoryStore implements SecureTokenStore {
  final Map<String, String> _data = {};

  @override
  Future<void> delete(String key) async => _data.remove(key);

  @override
  Future<String?> read(String key) async => _data[key];

  @override
  Future<void> write(String key, String value) async => _data[key] = value;
}

class _FakeAuth extends AuthService {
  _FakeAuth()
    : super.forTesting(
        secureStore: _InMemoryStore(),
        tokenProvider: ({required bool forceRefresh}) async => 'jwt-opt',
      );

  @override
  bool get isSignedIn => true;

  @override
  bool get isEmailVerified => true;

  @override
  String get uid => 'u-opt-1';

  @override
  String get displayName => 'Alice Martin';
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('AthleteProfileSheet — Consentement RGPD & retrait du sport', () {
    testWidgets(
      'masque le choix du sport, affiche les métriques et place la case RGPD en bas',
      (tester) async {
        Map<String, dynamic>? sentPut;
        final auth = _FakeAuth();
        final api = ApiService(
          authService: auth,
          baseUrl: 'https://api.videolog.app',
          httpClient: MockClient((req) async {
            if (req.method == 'GET' && req.url.path == '/v1/me') {
              return http.Response(
                jsonEncode({
                  'uid': 'u-opt-1',
                  'email': 'alice@videolog.app',
                  'email_verified': true,
                  'needs_onboarding': false,
                  'user': {
                    'uid': 'u-opt-1',
                    'first_name': 'Alice',
                    'last_name': 'Martin',
                    'health_consent': {'granted': false},
                  },
                  'memberships': [
                    {
                      'org_id': 'org-1',
                      'role': 'athlete',
                      'organization': {'id': 'org-1', 'name': 'VC Lyon'},
                    },
                  ],
                }),
                200,
              );
            }
            if (req.method == 'PUT' &&
                req.url.path == '/v1/me/athlete-profile') {
              sentPut = jsonDecode(req.body) as Map<String, dynamic>;
              return http.Response(jsonEncode({'user': null}), 200);
            }
            return http.Response(jsonEncode({'items': []}), 200);
          }),
        );
        final account = AccountController.forTesting(
          authService: auth,
          apiService: api,
        );
        await tester.runAsync(() => account.refresh(syncAthleteProfile: false));

        await tester.binding.setSurfaceSize(const Size(430, 1400));
        addTearDown(() => tester.binding.setSurfaceSize(null));

        AthleteProfile? savedProfile;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (ctx) => ElevatedButton(
                  onPressed: () async {
                    savedProfile = await showAthleteProfileSheet(
                      ctx,
                      initialProfile: AthleteProfile(
                        sport: 'cyclisme',
                        level: 'loisir',
                        birthDate: DateTime(1995, 5, 10),
                        weightKg: 68.5,
                        healthConsentGranted: false,
                      ),
                      apiService: api,
                      accountController: account,
                      authService: auth,
                    );
                  },
                  child: const Text('Ouvrir profil'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Ouvrir profil'));
        await tester.pumpAndSettle();

        // Pas de champ Sport ni Niveau ni FC de repos : seules les infos personnelles
        // et la FC max (automatique, lecture seule) sont affichées
        expect(find.text('Sport'), findsNothing);
        expect(find.text('Niveau'), findsNothing);
        expect(find.text('FC de repos (optionnelle)'), findsNothing);
        expect(find.text('Poids corporel'), findsOneWidget);
        expect(find.text('Fréquence cardiaque max (FC max)'), findsOneWidget);
        expect(find.text('Calcul automatique (220 − âge)'), findsOneWidget);
        expect(
          find.text('Consentement données de santé (RGPD)'),
          findsOneWidget,
        );

        // La case à cocher RGPD est placée sous la FC max et au-dessus du bouton Enregistrer
        final fcMaxTop = tester
            .getTopLeft(find.text('Fréquence cardiaque max (FC max)'))
            .dy;
        final consentTop = tester
            .getTopLeft(find.text('Consentement données de santé (RGPD)'))
            .dy;
        final saveTop = tester
            .getTopLeft(find.text('Enregistrer mon profil'))
            .dy;
        expect(consentTop, greaterThan(fcMaxTop));
        expect(saveTop, greaterThan(consentTop));

        // Cocher le consentement puis enregistrer envoie les métriques santé et préserve le sport existant
        await tester.tap(find.byType(CheckboxListTile));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Enregistrer mon profil'));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();

        expect(sentPut, isNotNull);
        expect(sentPut!['sport'], 'cyclisme');
        expect(sentPut!['health_consent'], isTrue);
        expect(sentPut!['weight_kg'], 68.5);
        expect(sentPut!['hr_max'], isNotNull);
        expect(sentPut!['level'], 'loisir');
        expect(sentPut!['hr_rest'], isNull);
        expect(savedProfile?.healthConsentGranted, isTrue);
      },
    );
  });

  group('RoomsScreen — Filtrage des sessions par organisme', () {
    testWidgets(
      'filtre les rooms en direct par organisme actif et bascule via les filtres d organisme',
      (tester) async {
        final auth = _FakeAuth();
        final api = ApiService(
          authService: auth,
          baseUrl: 'https://api.videolog.app',
          httpClient: MockClient((req) async {
            if (req.url.path == '/v1/me') {
              return http.Response(
                jsonEncode({
                  'uid': 'u-opt-1',
                  'email': 'alice@videolog.app',
                  'email_verified': true,
                  'needs_onboarding': false,
                  'user': {
                    'uid': 'u-opt-1',
                    'first_name': 'Alice',
                    'last_name': 'Martin',
                  },
                  'memberships': [
                    {
                      'org_id': 'org-1',
                      'role': 'athlete',
                      'organization': {'id': 'org-1', 'name': 'VC Lyon'},
                    },
                    {
                      'org_id': 'org-2',
                      'role': 'athlete',
                      'organization': {'id': 'org-2', 'name': 'Tri Club Paris'},
                    },
                  ],
                }),
                200,
              );
            }
            if (req.url.path == '/mobile/rooms') {
              return http.Response(
                jsonEncode({
                  'rooms': [
                    {
                      'room_name': 'lyon-live-1',
                      'title': 'Séance Lyon Live',
                      'org_id': 'org-1',
                      'count': 2,
                      'recording': false,
                      'recording_status': 'not_started',
                      'can_control_recording': false,
                    },
                    {
                      'room_name': 'paris-live-1',
                      'title': 'Séance Paris Live',
                      'org_id': 'org-2',
                      'count': 3,
                      'recording': false,
                      'recording_status': 'not_started',
                      'can_control_recording': false,
                    },
                  ],
                }),
                200,
              );
            }
            if (req.url.path == '/v1/orgs/org-1/sessions') {
              return http.Response(
                jsonEncode({
                  'sessions': [
                    {
                      'room_name': 'lyon-live-1',
                      'org_id': 'org-1',
                      'title': 'Séance Lyon Live',
                    },
                  ],
                }),
                200,
              );
            }
            if (req.url.path == '/v1/orgs/org-2/sessions') {
              return http.Response(
                jsonEncode({
                  'sessions': [
                    {
                      'room_name': 'paris-live-1',
                      'org_id': 'org-2',
                      'title': 'Séance Paris Live',
                    },
                  ],
                }),
                200,
              );
            }
            return http.Response(jsonEncode({'items': []}), 200);
          }),
        );

        final account = AccountController.forTesting(
          authService: auth,
          apiService: api,
        );
        await tester.runAsync(() => account.refresh(syncAthleteProfile: false));

        await tester.pumpWidget(
          MaterialApp(
            home: RoomsScreen(
              embeddedInShell: true,
              apiService: api,
              accountController: account,
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Organisme actif par défaut : VC Lyon -> seule la room de Lyon est affichée
        expect(find.text('VC Lyon'), findsOneWidget);
        expect(find.text('Tri Club Paris'), findsOneWidget);
        expect(find.text('Séance Lyon Live'), findsOneWidget);
        expect(find.text('Séance Paris Live'), findsNothing);
        // Athlète : ni bouton flottant, ni bouton de création de session
        expect(find.byType(FloatingActionButton), findsNothing);
        expect(find.text('Nouvelle session'), findsNothing);

        // Changement d'organisme via la puce filtre -> seule la room de Paris est affichée
        await tester.tap(find.text('Tri Club Paris'));
        await tester.pumpAndSettle();

        expect(find.text('Séance Paris Live'), findsOneWidget);
        expect(find.text('Séance Lyon Live'), findsNothing);
      },
    );

    testWidgets(
      'coach : bouton Nouvelle session dans la barre d actions, sans bouton flottant',
      (tester) async {
        final auth = _FakeAuth();
        final api = ApiService(
          authService: auth,
          baseUrl: 'https://api.videolog.app',
          httpClient: MockClient((req) async {
            if (req.url.path == '/v1/me') {
              return http.Response(
                jsonEncode({
                  'uid': 'u-opt-1',
                  'email': 'alice@videolog.app',
                  'email_verified': true,
                  'needs_onboarding': false,
                  'user': {'uid': 'u-opt-1', 'first_name': 'Alice'},
                  'memberships': [
                    {
                      'org_id': 'org-1',
                      'role': 'coach',
                      'organization': {'id': 'org-1', 'name': 'VC Lyon'},
                    },
                  ],
                }),
                200,
              );
            }
            if (req.url.path == '/mobile/rooms') {
              return http.Response(jsonEncode({'rooms': []}), 200);
            }
            if (req.url.path == '/v1/orgs/org-1/sessions') {
              return http.Response(jsonEncode({'sessions': []}), 200);
            }
            return http.Response(jsonEncode({'items': []}), 200);
          }),
        );
        final account = AccountController.forTesting(
          authService: auth,
          apiService: api,
        );
        await tester.runAsync(() => account.refresh(syncAthleteProfile: false));

        await tester.pumpWidget(
          MaterialApp(
            home: RoomsScreen(
              embeddedInShell: true,
              apiService: api,
              accountController: account,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(FloatingActionButton), findsNothing);
        expect(find.text('Nouvelle session'), findsOneWidget);
        expect(find.text('Relecture'), findsOneWidget);
      },
    );

    testWidgets(
      'coach : bouton Nouvelle session affiché au-dessus de RoomsHeaderCard quand des rooms existent',
      (tester) async {
        final auth = _FakeAuth();
        final api = ApiService(
          authService: auth,
          baseUrl: 'https://api.videolog.app',
          httpClient: MockClient((req) async {
            if (req.url.path == '/v1/me') {
              return http.Response(
                jsonEncode({
                  'uid': 'u-opt-1',
                  'email': 'alice@videolog.app',
                  'email_verified': true,
                  'needs_onboarding': false,
                  'user': {'uid': 'u-opt-1', 'first_name': 'Alice'},
                  'memberships': [
                    {
                      'org_id': 'org-1',
                      'role': 'coach',
                      'organization': {'id': 'org-1', 'name': 'VC Lyon'},
                    },
                  ],
                }),
                200,
              );
            }
            if (req.url.path == '/mobile/rooms') {
              return http.Response(
                jsonEncode({
                  'rooms': [
                    {
                      'room_name': 'lyon-live-1',
                      'title': 'Séance Lyon Live',
                      'org_id': 'org-1',
                      'count': 2,
                      'recording': false,
                      'recording_status': 'not_started',
                      'can_control_recording': true,
                    },
                  ],
                }),
                200,
              );
            }
            if (req.url.path == '/v1/orgs/org-1/sessions') {
              return http.Response(jsonEncode({'sessions': []}), 200);
            }
            return http.Response(jsonEncode({'items': []}), 200);
          }),
        );
        final account = AccountController.forTesting(
          authService: auth,
          apiService: api,
        );
        await tester.runAsync(() => account.refresh(syncAthleteProfile: false));

        await tester.pumpWidget(
          MaterialApp(
            home: RoomsScreen(
              embeddedInShell: true,
              apiService: api,
              accountController: account,
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(FloatingActionButton), findsNothing);
        expect(find.text('Nouvelle session'), findsOneWidget);
        expect(find.byType(RoomsHeaderCard), findsOneWidget);

        final buttonBottom =
            tester.getBottomLeft(find.text('Nouvelle session')).dy;
        final headerTop =
            tester.getTopLeft(find.byType(RoomsHeaderCard)).dy;
        expect(buttonBottom, lessThan(headerTop));
      },
    );
  });
}
