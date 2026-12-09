import 'package:flutter_test/flutter_test.dart';
import 'package:videolog_coach/data/glasses_chrono.dart';
import 'package:videolog_coach/data/glasses_message.dart';

void main() {
  group('GlassesChrono.formatMmSs', () {
    test('formate correctement les valeurs limites mm:ss (00:00 à 99:59)', () {
      expect(GlassesChrono.formatMmSs(0), '00:00');
      expect(GlassesChrono.formatMmSs(1), '00:01');
      expect(GlassesChrono.formatMmSs(9), '00:09');
      expect(GlassesChrono.formatMmSs(59), '00:59');
      expect(GlassesChrono.formatMmSs(60), '01:00');
      expect(GlassesChrono.formatMmSs(90), '01:30');
      expect(GlassesChrono.formatMmSs(600), '10:00');
      expect(GlassesChrono.formatMmSs(5999), '99:59');
      expect(GlassesChrono.formatMmSs(12000), '99:59');
      expect(GlassesChrono.formatMmSs(-5), '00:00');
    });
  });

  group('GlassesChrono — machine à états avec horloge simulée', () {
    test('état initial stopped à 00:00', () {
      var now = 1000;
      final chrono = GlassesChrono(nowMs: () => now);

      expect(chrono.state, GlassesChronoState.stopped);
      expect(chrono.isActive, isFalse);
      expect(chrono.valueMs(), 0);
      expect(chrono.formatted(), '00:00');
      expect(chrono.consumeCompletionAlert(), isFalse);
    });

    test('décompte (down) : décrémente jusqu\'à 00:00, passe à done et déclenche une seule alerte', () {
      var now = 0;
      final chrono = GlassesChrono(nowMs: () => now);

      chrono.start(GlassesChronoMode.down, valueMs: 90000);
      expect(chrono.state, GlassesChronoState.running);
      expect(chrono.isActive, isTrue);
      expect(chrono.formatted(), '01:30');

      now = 1000;
      expect(chrono.formatted(), '01:29');

      now = 89200;
      expect(chrono.state, GlassesChronoState.running);
      expect(chrono.formatted(), '00:01');
      expect(chrono.consumeCompletionAlert(), isFalse);

      now = 90000;
      expect(chrono.state, GlassesChronoState.done);
      expect(chrono.isActive, isTrue);
      expect(chrono.valueMs(), 0);
      expect(chrono.formatted(), '00:00');
      expect(chrono.consumeCompletionAlert(), isTrue);
      // Consommée une seule fois
      expect(chrono.consumeCompletionAlert(), isFalse);

      // Reste figé à 00:00 (done) tant que le coach n'envoie pas stop ou un nouveau start
      now = 150000;
      expect(chrono.state, GlassesChronoState.done);
      expect(chrono.valueMs(), 0);
      expect(chrono.formatted(), '00:00');
    });

    test('start en décompte à 0 passe immédiatement à done', () {
      var now = 5000;
      final chrono = GlassesChrono(nowMs: () => now);

      chrono.start(GlassesChronoMode.down, valueMs: 0);
      expect(chrono.state, GlassesChronoState.done);
      expect(chrono.isActive, isTrue);
      expect(chrono.formatted(), '00:00');
      expect(chrono.consumeCompletionAlert(), isTrue);
      expect(chrono.consumeCompletionAlert(), isFalse);
    });

    test('compte (up) : démarre toujours à 0 (ignore valueMs) et plafonne à 99:59', () {
      var now = 10000;
      final chrono = GlassesChrono(nowMs: () => now);

      chrono.start(GlassesChronoMode.up, valueMs: 120000);
      expect(chrono.state, GlassesChronoState.running);
      expect(chrono.valueMs(), 0);
      expect(chrono.formatted(), '00:00');

      now += 65000;
      expect(chrono.formatted(), '01:05');

      now += 7000000; // dépasse 99:59 (5 999 000 ms)
      expect(chrono.state, GlassesChronoState.running);
      expect(chrono.valueMs(), GlassesChrono.maxValueMs);
      expect(chrono.formatted(), '99:59');
      expect(chrono.consumeCompletionAlert(), isFalse);
    });

    test('pause, resume et stop figent, reprennent et réinitialisent exactement le chrono', () {
      var now = 0;
      final chrono = GlassesChrono(nowMs: () => now);

      chrono.start(GlassesChronoMode.down, valueMs: 60000);
      now = 15000;
      chrono.pause();
      expect(chrono.state, GlassesChronoState.paused);
      expect(chrono.valueMs(), 45000);
      expect(chrono.formatted(), '00:45');

      // Le temps s'écoule pendant la pause : la valeur ne bouge pas
      now = 50000;
      expect(chrono.valueMs(), 45000);
      expect(chrono.formatted(), '00:45');

      // Reprise
      chrono.resume();
      expect(chrono.state, GlassesChronoState.running);
      now = 60000; // +10 s
      expect(chrono.valueMs(), 35000);
      expect(chrono.formatted(), '00:35');

      // Arrêt complet
      chrono.stop();
      expect(chrono.state, GlassesChronoState.stopped);
      expect(chrono.isActive, isFalse);
      expect(chrono.valueMs(), 0);
      expect(chrono.formatted(), '00:00');
    });

    test('transitions ignorées proprement (pause si stopped/done, resume si running/done) et remplacement par start', () {
      var now = 0;
      final chrono = GlassesChrono(nowMs: () => now);

      // Pause / resume à l'arrêt -> reste stopped
      chrono.pause();
      expect(chrono.state, GlassesChronoState.stopped);
      chrono.resume();
      expect(chrono.state, GlassesChronoState.stopped);

      // Chrono en cours remplacé par un nouveau start
      chrono.start(GlassesChronoMode.up);
      now = 25000;
      expect(chrono.formatted(), '00:25');

      // Resume pendant running -> sans effet sur le comptage
      chrono.resume();
      now = 30000;
      expect(chrono.formatted(), '00:30');

      // Remplacement direct par un décompte de 10 s
      chrono.start(GlassesChronoMode.down, valueMs: 10000);
      expect(chrono.state, GlassesChronoState.running);
      expect(chrono.formatted(), '00:10');

      // Passage à done puis pause/resume -> reste done
      now = 40000;
      expect(chrono.state, GlassesChronoState.done);
      chrono.pause();
      expect(chrono.state, GlassesChronoState.done);
      chrono.resume();
      expect(chrono.state, GlassesChronoState.done);
    });
  });
}
