import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:videolog_coach/data/glasses_message.dart';

List<int> _msg(Map<String, Object?> json) => utf8.encode(jsonEncode(json));

void main() {
  _layoutTests();

  group('GlassesMessage.tryParse — type: text', () {
    test('message texte valide', () {
      final parsed = GlassesMessage.tryParse(
        _msg({
          'v': 1,
          'id': 'c1',
          'type': 'text',
          'text': ' Allez, plus vite ! ',
          'ttl': 5000,
          'ts': 1793189739144,
        }),
      );
      expect(parsed, isA<GlassesTextMessage>());
      final m = parsed! as GlassesTextMessage;
      expect(m.text, 'Allez, plus vite !');
      expect(m.ttl, const Duration(seconds: 5));
      expect(m.id, 'c1');
      expect(m.ts, 1793189739144);
    });

    test('ttl absent : 5 s ; ttl borné entre 1 s et 10 s', () {
      expect(
        (GlassesMessage.tryParse(_msg({'v': 1, 'type': 'text', 'text': 'a'}))!
                as GlassesTextMessage)
            .ttl,
        const Duration(seconds: 5),
      );
      expect(
        (GlassesMessage.tryParse(
                  _msg({'v': 1, 'type': 'text', 'text': 'a', 'ttl': 99999}),
                )!
                as GlassesTextMessage)
            .ttl,
        const Duration(seconds: 10),
      );
      expect(
        (GlassesMessage.tryParse(
                  _msg({'v': 1, 'type': 'text', 'text': 'a', 'ttl': 1}),
                )!
                as GlassesTextMessage)
            .ttl,
        const Duration(seconds: 1),
      );
    });

    test('texte tronqué à 70 caractères', () {
      final m =
          GlassesMessage.tryParse(
                _msg({'v': 1, 'type': 'text', 'text': 'x' * 150}),
              )!
              as GlassesTextMessage;
      expect(m.text.length, 70);
    });

    test('invalides : version, type, texte vide ou absent, JSON cassé, > 1024 octets, mauvais type', () {
      expect(GlassesMessage.tryParse(_msg({'v': 2, 'type': 'text', 'text': 'a'})), isNull);
      expect(GlassesMessage.tryParse(_msg({'v': 1, 'type': 'clear', 'text': 'a'})), isNull);
      expect(GlassesMessage.tryParse(_msg({'v': 1, 'type': 'text', 'text': '   '})), isNull);
      expect(GlassesMessage.tryParse(_msg({'v': 1, 'type': 'text'})), isNull);
      expect(GlassesMessage.tryParse(_msg({'v': 1, 'type': 'text', 'text': 42})), isNull);
      expect(GlassesMessage.tryParse(utf8.encode('pas du json')), isNull);
      expect(GlassesMessage.tryParse(utf8.encode('[1,2]')), isNull);
      expect(GlassesMessage.tryParse(List<int>.filled(1025, 65)), isNull);
      expect(GlassesMessage.tryParse(<int>[]), isNull);
      expect(GlassesMessage.tryParse('texte'), isNull);
    });

    test('limite exacte de 1024 octets respectée', () {
      final base = utf8.encode(
        jsonEncode({'v': 1, 'id': '', 'type': 'text', 'text': 'ok'}),
      );
      final padCount = 1024 - base.length;
      final exact1024 = utf8.encode(
        '${' ' * padCount}${jsonEncode({'v': 1, 'id': '', 'type': 'text', 'text': 'ok'})}',
      );
      final over1025 = utf8.encode(
        '${' ' * (padCount + 1)}${jsonEncode({'v': 1, 'id': '', 'type': 'text', 'text': 'ok'})}',
      );
      expect(exact1024.length, 1024);
      expect(over1025.length, 1025);
      expect(GlassesMessage.tryParse(exact1024), isA<GlassesTextMessage>());
      expect(GlassesMessage.tryParse(over1025), isNull);
    });
  });

  group('GlassesMessage.tryParse — type: icon', () {
    test('les 8 pictos et animations ALooK sont reconnus avec leurs IDs et coordonnées centrées', () {
      const expected = <String, ({int id, bool anim, int x, int y})>{
        'congrats': (id: 66, anim: false, x: 112, y: 88),
        'pause': (id: 67, anim: false, x: 124, y: 92),
        'heart': (id: 44, anim: false, x: 132, y: 108),
        'fire': (id: 39, anim: false, x: 132, y: 108),
        'chrono': (id: 40, anim: false, x: 132, y: 108),
        'success': (id: 4, anim: true, x: 105, y: 108),
        'target': (id: 10, anim: true, x: 101, y: 78),
        'end': (id: 11, anim: true, x: 115, y: 82),
      };

      for (final entry in expected.entries) {
        final parsed = GlassesMessage.tryParse(
          _msg({
            'v': 1,
            'id': 'ic_${entry.key}',
            'type': 'icon',
            'icon': entry.key,
            'ttl': 4000,
            'ts': 1793189739144,
          }),
        );
        expect(parsed, isA<GlassesIconMessage>(), reason: entry.key);
        final m = parsed! as GlassesIconMessage;
        expect(m.icon.wireName, entry.key);
        expect(m.icon.assetId, entry.value.id);
        expect(m.icon.isAnimation, entry.value.anim);
        expect(m.icon.centeredX, entry.value.x);
        expect(m.icon.centeredY, entry.value.y);
        expect(m.ttl, const Duration(seconds: 4));
      }
    });

    test('ttl par défaut à 5 s et borné entre 1 s et 10 s pour les pictos', () {
      final def =
          GlassesMessage.tryParse(
                _msg({'v': 1, 'type': 'icon', 'icon': 'heart'}),
              )!
              as GlassesIconMessage;
      final low =
          GlassesMessage.tryParse(
                _msg({'v': 1, 'type': 'icon', 'icon': 'heart', 'ttl': 200}),
              )!
              as GlassesIconMessage;
      final high =
          GlassesMessage.tryParse(
                _msg({'v': 1, 'type': 'icon', 'icon': 'heart', 'ttl': 30000}),
              )!
              as GlassesIconMessage;
      expect(def.ttl, const Duration(seconds: 5));
      expect(low.ttl, const Duration(seconds: 1));
      expect(high.ttl, const Duration(seconds: 10));
    });

    test('nom de picto inconnu, manquant ou mauvais type -> ignoré (null)', () {
      expect(
        GlassesMessage.tryParse(
          _msg({'v': 1, 'type': 'icon', 'icon': 'unknown_picto'}),
        ),
        isNull,
      );
      expect(
        GlassesMessage.tryParse(_msg({'v': 1, 'type': 'icon'})),
        isNull,
      );
      expect(
        GlassesMessage.tryParse(_msg({'v': 1, 'type': 'icon', 'icon': 66})),
        isNull,
      );
    });
  });

  group('GlassesMessage.tryParse — type: chrono', () {
    test('start down valide (0 ms, 90 000 ms, 5 999 000 ms)', () {
      for (final val in [0, 90000, 5999000]) {
        final parsed = GlassesMessage.tryParse(
          _msg({
            'v': 1,
            'id': 'ch-$val',
            'type': 'chrono',
            'action': 'start',
            'mode': 'down',
            'valueMs': val,
            'ts': 1793189739144,
          }),
        );
        expect(parsed, isA<GlassesChronoMessage>());
        final m = parsed! as GlassesChronoMessage;
        expect(m.action, GlassesChronoAction.start);
        expect(m.mode, GlassesChronoMode.down);
        expect(m.valueMs, val);
      }
    });

    test('start up accepte valueMs=0 ou non nul mais normalise valueMs à 0', () {
      final fromZero =
          GlassesMessage.tryParse(
                _msg({
                  'v': 1,
                  'type': 'chrono',
                  'action': 'start',
                  'mode': 'up',
                  'valueMs': 0,
                }),
              )!
              as GlassesChronoMessage;
      final fromNonZero =
          GlassesMessage.tryParse(
                _msg({
                  'v': 1,
                  'type': 'chrono',
                  'action': 'start',
                  'mode': 'up',
                  'valueMs': 45000,
                }),
              )!
              as GlassesChronoMessage;
      expect(fromZero.mode, GlassesChronoMode.up);
      expect(fromZero.valueMs, 0);
      expect(fromNonZero.mode, GlassesChronoMode.up);
      expect(fromNonZero.valueMs, 0);
    });

    test('pause, resume, stop valides sans champs superflus', () {
      for (final entry in {
        'pause': GlassesChronoAction.pause,
        'resume': GlassesChronoAction.resume,
        'stop': GlassesChronoAction.stop,
      }.entries) {
        final parsed = GlassesMessage.tryParse(
          _msg({
            'v': 1,
            'id': 'cmd-${entry.key}',
            'type': 'chrono',
            'action': entry.key,
            'ts': 1793189739144,
          }),
        );
        expect(parsed, isA<GlassesChronoMessage>());
        final m = parsed! as GlassesChronoMessage;
        expect(m.action, entry.value);
        expect(m.mode, isNull);
        expect(m.valueMs, isNull);
      }
    });

    test('chrono invalides : hors bornes, flottants, action/mode inconnus, champs interdits', () {
      // valueMs négatif ou > 99:59 (5 999 000 ms)
      expect(
        GlassesMessage.tryParse(
          _msg({
            'v': 1,
            'type': 'chrono',
            'action': 'start',
            'mode': 'down',
            'valueMs': -1,
          }),
        ),
        isNull,
      );
      expect(
        GlassesMessage.tryParse(
          _msg({
            'v': 1,
            'type': 'chrono',
            'action': 'start',
            'mode': 'down',
            'valueMs': 5999001,
          }),
        ),
        isNull,
      );
      // valueMs non entier
      expect(
        GlassesMessage.tryParse(
          _msg({
            'v': 1,
            'type': 'chrono',
            'action': 'start',
            'mode': 'down',
            'valueMs': 1500.5,
          }),
        ),
        isNull,
      );
      // valueMs manquant en mode down
      expect(
        GlassesMessage.tryParse(
          _msg({'v': 1, 'type': 'chrono', 'action': 'start', 'mode': 'down'}),
        ),
        isNull,
      );
      // mode inconnu ou action inconnue
      expect(
        GlassesMessage.tryParse(
          _msg({
            'v': 1,
            'type': 'chrono',
            'action': 'start',
            'mode': 'lap',
            'valueMs': 1000,
          }),
        ),
        isNull,
      );
      expect(
        GlassesMessage.tryParse(
          _msg({'v': 1, 'type': 'chrono', 'action': 'reset'}),
        ),
        isNull,
      );
      // pause / resume / stop avec mode ou valueMs doivent être rejetés
      expect(
        GlassesMessage.tryParse(
          _msg({'v': 1, 'type': 'chrono', 'action': 'pause', 'valueMs': 0}),
        ),
        isNull,
      );
      expect(
        GlassesMessage.tryParse(
          _msg({'v': 1, 'type': 'chrono', 'action': 'stop', 'mode': 'down'}),
        ),
        isNull,
      );
    });
  });

  group('EngoStatusMessage (topic engo_status)', () {
    test('sérialise le format exact {"v":1,"connected":bool,"ts":int}', () {
      const statusTrue = EngoStatusMessage(
        connected: true,
        ts: 1793189739144,
      );
      final decodedTrue =
          jsonDecode(utf8.decode(statusTrue.toUtf8Bytes()))
              as Map<String, dynamic>;
      expect(decodedTrue, <String, Object>{
        'v': 1,
        'connected': true,
        'ts': 1793189739144,
      });

      const statusFalse = EngoStatusMessage(connected: false, ts: 1000);
      final decodedFalse =
          jsonDecode(utf8.decode(statusFalse.toUtf8Bytes()))
              as Map<String, dynamic>;
      expect(decodedFalse, <String, Object>{
        'v': 1,
        'connected': false,
        'ts': 1000,
      });
    });
  });

  group('toGlassesAscii', () {
    test('accents et ponctuation typographique', () {
      expect(toGlassesAscii('Très bien, écoute ça !'), 'Tres bien, ecoute ca !');
      expect(toGlassesAscii('Où ça ? À côté… « oui » – œuf'), 'Ou ca ? A cote... " oui " - oeuf');
      expect(toGlassesAscii('L’effort'), "L'effort");
    });

    test('retours à la ligne en espaces, caractères inconnus en ?', () {
      expect(toGlassesAscii('a\nb'), 'a b');
      expect(toGlassesAscii('ok 💪'), 'ok ?');
    });

    test('le résultat ne contient que de l\'ASCII imprimable', () {
      final out = toGlassesAscii('Énergie ! Là-bas, ça va très vite… 100 % ✓');
      expect(out.runes.every((r) => r >= 32 && r < 127), isTrue, reason: out);
    });
  });

  group('wrapGlassesText', () {
    test('chaque ligne tient dans la largeur utile, le texte est conservé', () {
      const text = 'Allez plus vite encore un effort pour finir';
      final lines = wrapGlassesText(text);
      expect(lines.every((l) => GlassesFontMetrics.textWidth(l) <= GlassesLayout.usableWidth), isTrue);
      expect(lines.join(' '), text);
    });

    test('les lettres étroites en laissent passer plus que les lettres larges', () {
      expect(wrapGlassesText('i' * 20), hasLength(1));
      expect(wrapGlassesText('W' * 10), hasLength(2));
    });

    test('un mot plus large qu\'une ligne est coupé sans perdre de lettre', () {
      const word = 'Anticonstitutionnellement';
      final lines = wrapGlassesText(word);
      expect(lines.length, greaterThan(1));
      expect(lines.join(), word);
      expect(lines.every((l) => GlassesFontMetrics.textWidth(l) <= GlassesLayout.usableWidth), isTrue);
    });

    test('au plus 6 lignes, la dernière est tronquée par .. et tient dans la largeur', () {
      final lines = wrapGlassesText(List.filled(40, 'mot').join(' '));
      expect(lines.length, 6);
      expect(lines.last.endsWith('..'), isTrue);
      expect(GlassesFontMetrics.textWidth(lines.last), lessThanOrEqualTo(GlassesLayout.usableWidth));
    });

    test('un message de 70 caractères courants tient sans troncature', () {
      final lines = wrapGlassesText('Plus vite, tiens le rythme, respire bien et garde le dos droit jusqu au bout');
      expect(lines.length, lessThanOrEqualTo(6));
      expect(lines.last.endsWith('..'), isFalse);
    });

    test('texte vide : aucune ligne', () {
      expect(wrapGlassesText(''), isEmpty);
    });
  });
}

void _layoutTests() {
  group('GlassesLayout.place', () {
    double viewerTop(GlassesLine l) => GlassesLayout.displayH - l.y.toDouble();
    double viewerLeft(GlassesLine l) => GlassesLayout.displayW - l.x.toDouble();

    test('texte vide : rien à placer', () {
      expect(GlassesLayout.place(const []), isEmpty);
    });

    test('bloc centré verticalement, quel que soit le nombre de lignes', () {
      for (var n = 1; n <= GlassesLayout.maxLines; n++) {
        final placed = GlassesLayout.place(List.filled(n, 'abc'));
        final top = viewerTop(placed.first);
        final bottom = GlassesLayout.displayH - (viewerTop(placed.last) + GlassesLayout.fontHeight);
        expect((top - bottom).abs(), lessThanOrEqualTo(1.5), reason: '$n ligne(s) : haut $top, bas $bottom');
      }
    });

    test('chaque ligne est centrée horizontalement d\'après sa largeur', () {
      for (final text in ['Hi', 'Hello world', 'Allez plus vite']) {
        final line = GlassesLayout.place([text]).single;
        final width = GlassesFontMetrics.textWidth(text);
        final left = viewerLeft(line);
        final right = GlassesLayout.displayW - left - width;
        expect((left - right).abs(), lessThanOrEqualTo(1.5), reason: '$text : gauche $left, droite $right');
      }
    });

    test('une ligne courte est ancrée plus loin du bord qu\'une ligne longue', () {
      final short = GlassesLayout.place(['Hi']).single;
      final long = GlassesLayout.place(['Hello world']).single;
      expect(viewerLeft(short), greaterThan(viewerLeft(long)));
    });

    test('rien ne dépasse les marges, même avec 6 lignes pleines', () {
      final lines = wrapGlassesText(List.filled(40, 'WW').join(' '));
      for (final line in GlassesLayout.place(lines)) {
        final width = GlassesFontMetrics.textWidth(line.text);
        expect(viewerLeft(line), greaterThanOrEqualTo(GlassesLayout.margin - 1));
        expect(viewerLeft(line) + width, lessThanOrEqualTo(GlassesLayout.displayW - GlassesLayout.margin + 1));
        expect(viewerTop(line), greaterThanOrEqualTo(GlassesLayout.margin - 1));
        expect(viewerTop(line) + GlassesLayout.fontHeight, lessThanOrEqualTo(GlassesLayout.displayH - GlassesLayout.margin + 1));
      }
    });

    test('régression « hello world » : la boîte de texte est entièrement à l\'écran', () {
      final line = GlassesLayout.place(['hello world']).single;
      // Boîte dans le repère de l'afficheur (rotation 4) : [y - hauteur, y].
      expect(line.y - GlassesLayout.fontHeight, greaterThanOrEqualTo(0));
      expect(line.y, lessThanOrEqualTo(GlassesLayout.displayH));
    });

    test('les lignes ne se chevauchent pas', () {
      final placed = GlassesLayout.place(['a', 'b', 'c']);
      expect(viewerTop(placed[1]) - viewerTop(placed[0]), greaterThanOrEqualTo(GlassesLayout.fontHeight));
    });
  });
}
