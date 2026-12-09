import 'dart:convert';

/// Topic LiveKit entrant (web → mobile) pour piloter les lunettes Engo.
const String kEngoMessageTopic = 'engo_message';

/// Topic LiveKit sortant (mobile → web) indiquant l'état des lunettes Engo.
const String kEngoStatusTopic = 'engo_status';

/// Pictos et animations disponibles dans la configuration système ActiveLook `ALooK` (v11).
enum GlassesIcon {
  congrats(
    wireName: 'congrats',
    assetId: 66,
    width: 80,
    height: 79,
    isAnimation: false,
    fallbackImageId: 66,
  ),
  pause(
    wireName: 'pause',
    assetId: 67,
    width: 55,
    height: 72,
    isAnimation: false,
    fallbackImageId: 67,
  ),
  heart(
    wireName: 'heart',
    assetId: 44,
    width: 40,
    height: 40,
    isAnimation: false,
    fallbackImageId: 44,
  ),
  fire(
    wireName: 'fire',
    assetId: 39,
    width: 40,
    height: 40,
    isAnimation: false,
    fallbackImageId: 39,
  ),
  chrono(
    wireName: 'chrono',
    assetId: 40,
    width: 40,
    height: 40,
    isAnimation: false,
    fallbackImageId: 40,
  ),
  success(
    wireName: 'success',
    assetId: 4,
    width: 94,
    height: 39,
    isAnimation: true,
    fallbackImageId: 66,
  ),
  target(
    wireName: 'target',
    assetId: 10,
    width: 102,
    height: 99,
    isAnimation: true,
    fallbackImageId: 66,
  ),
  end(
    wireName: 'end',
    assetId: 11,
    width: 74,
    height: 92,
    isAnimation: true,
    fallbackImageId: 67,
  );

  const GlassesIcon({
    required this.wireName,
    required this.assetId,
    required this.width,
    required this.height,
    required this.isAnimation,
    required this.fallbackImageId,
  });

  /// Nom reçu dans le champ JSON `"icon"`.
  final String wireName;

  /// Identifiant de l'image ou de l'animation dans la configuration `ALooK` v11.
  final int assetId;

  /// Largeur en pixels de la ressource dans `ALooK`.
  final int width;

  /// Hauteur en pixels de la ressource dans `ALooK`.
  final int height;

  /// `true` si la ressource est une animation (`animDisplay`), `false` pour une image (`imgDisplay`).
  final bool isAnimation;

  /// Identifiant d'image de repli dans `ALooK` si l'animation n'est pas affichable.
  final int fallbackImageId;

  /// Abscisse centrée sur l'afficheur ActiveLook (304 × 256 px).
  int get centeredX => (GlassesLayout.displayW - width) ~/ 2;

  /// Ordonnée centrée sur l'afficheur ActiveLook (304 × 256 px).
  int get centeredY => (GlassesLayout.displayH - height) ~/ 2;

  static GlassesIcon? tryFromWire(Object? raw) {
    if (raw is! String) return null;
    for (final value in GlassesIcon.values) {
      if (value.wireName == raw) return value;
    }
    return null;
  }
}

/// Actions de pilotage du chrono du coach (`type: "chrono"`).
enum GlassesChronoAction {
  start('start'),
  pause('pause'),
  resume('resume'),
  stop('stop');

  const GlassesChronoAction(this.wireName);

  final String wireName;

  static GlassesChronoAction? tryFromWire(Object? raw) {
    if (raw is! String) return null;
    for (final value in GlassesChronoAction.values) {
      if (value.wireName == raw) return value;
    }
    return null;
  }
}

/// Mode de comptage du chrono du coach (`action: "start"`).
enum GlassesChronoMode {
  down('down'),
  up('up');

  const GlassesChronoMode(this.wireName);

  final String wireName;

  static GlassesChronoMode? tryFromWire(Object? raw) {
    if (raw is! String) return null;
    for (final value in GlassesChronoMode.values) {
      if (value.wireName == raw) return value;
    }
    return null;
  }
}

/// Message du coach à destination des lunettes Engo (topic LiveKit `engo_message`).
///
/// Enveloppe commune : `{"v":1,"id":"…","type":"text"|"icon"|"chrono","ts":<ms epoch>}`.
/// Tout message invalide ou de type inconnu est ignoré (`tryParse` retourne `null`).
sealed class GlassesMessage {
  static const int formatVersion = 1;
  static const String textType = 'text';
  static const String iconType = 'icon';
  static const String chronoType = 'chrono';

  /// Taille maximale du message reçu (octets).
  static const int maxMessageBytes = 1024;

  /// Longueur maximale du texte : police 2 (35 px de haut), 6 lignes au plus de 288 px de large,
  /// avec de la marge pour le retour à la ligne par mots.
  static const int maxChars = 70;

  static const int defaultTtlMs = 5000;
  static const int minTtlMs = 1000;
  static const int maxTtlMs = 10000;

  /// Valeur maximale du chrono en millisecondes (`99:59` = 5 999 000 ms).
  static const int maxChronoValueMs = 5999000;

  const GlassesMessage({
    required this.id,
    this.ts,
  });

  final String id;
  final int? ts;

  /// Décode et valide un message ; `null` si le message est invalide (ignoré sans erreur).
  static GlassesMessage? tryParse(Object? data) {
    if (data is! List<int> || data.isEmpty || data.length > maxMessageBytes) {
      return null;
    }
    final Object? json;
    try {
      json = jsonDecode(utf8.decode(data));
    } catch (_) {
      return null;
    }
    if (json is! Map<String, dynamic>) return null;
    if (_parseStrictInt(json['v']) != formatVersion) return null;

    final rawId = json['id'];
    if (rawId != null && rawId is! String) return null;
    final id = rawId is String ? rawId : '';

    final rawTs = json['ts'];
    int? ts;
    if (rawTs != null) {
      ts = _parseStrictInt(rawTs);
      if (ts == null || ts < 0) return null;
    }

    switch (json['type']) {
      case textType:
        return _parseText(json, id: id, ts: ts);
      case iconType:
        return _parseIcon(json, id: id, ts: ts);
      case chronoType:
        return _parseChrono(json, id: id, ts: ts);
      default:
        return null;
    }
  }

  static int? _parseStrictInt(Object? raw) {
    if (raw is int) return raw;
    if (raw is double && raw.isFinite && raw == raw.truncateToDouble()) {
      return raw.toInt();
    }
    return null;
  }

  static Duration? _parseTtl(Object? ttlRaw) {
    if (ttlRaw == null) {
      return const Duration(milliseconds: defaultTtlMs);
    }
    if (ttlRaw is! num || !ttlRaw.isFinite) return null;
    final clamped = ttlRaw.toInt().clamp(minTtlMs, maxTtlMs).toInt();
    return Duration(milliseconds: clamped);
  }

  static GlassesTextMessage? _parseText(
    Map<String, dynamic> json, {
    required String id,
    required int? ts,
  }) {
    final raw = json['text'];
    if (raw is! String) return null;
    final text = raw.trim();
    if (text.isEmpty) return null;

    final ttl = _parseTtl(json['ttl']);
    if (ttl == null) return null;

    return GlassesTextMessage(
      id: id,
      ts: ts,
      text: text.length > maxChars ? text.substring(0, maxChars) : text,
      ttl: ttl,
    );
  }

  static GlassesIconMessage? _parseIcon(
    Map<String, dynamic> json, {
    required String id,
    required int? ts,
  }) {
    final icon = GlassesIcon.tryFromWire(json['icon']);
    if (icon == null) return null;

    final ttl = _parseTtl(json['ttl']);
    if (ttl == null) return null;

    return GlassesIconMessage(
      id: id,
      ts: ts,
      icon: icon,
      ttl: ttl,
    );
  }

  static GlassesChronoMessage? _parseChrono(
    Map<String, dynamic> json, {
    required String id,
    required int? ts,
  }) {
    final action = GlassesChronoAction.tryFromWire(json['action']);
    if (action == null) return null;

    if (action == GlassesChronoAction.start) {
      final mode = GlassesChronoMode.tryFromWire(json['mode']);
      if (mode == null) return null;

      final rawValue = json['valueMs'];
      if (mode == GlassesChronoMode.down) {
        final parsed = _parseStrictInt(rawValue);
        if (parsed == null || parsed < 0 || parsed > maxChronoValueMs) {
          return null;
        }
        return GlassesChronoMessage(
          id: id,
          ts: ts,
          action: action,
          mode: mode,
          valueMs: parsed,
        );
      }

      // En mode `up`, on valide `valueMs` s'il est fourni (entier 0..5999000),
      // mais le chrono compte toujours depuis 0 quelle que soit la valeur envoyée.
      if (rawValue != null) {
        final parsed = _parseStrictInt(rawValue);
        if (parsed == null || parsed < 0 || parsed > maxChronoValueMs) {
          return null;
        }
      }
      return GlassesChronoMessage(
        id: id,
        ts: ts,
        action: action,
        mode: mode,
        valueMs: 0,
      );
    }

    // `pause`, `resume`, `stop` n'acceptent pas de champs `mode` ou `valueMs`.
    if (json.containsKey('mode') || json.containsKey('valueMs')) {
      return null;
    }

    return GlassesChronoMessage(
      id: id,
      ts: ts,
      action: action,
    );
  }
}

/// Message texte du coach (`type: "text"`).
final class GlassesTextMessage extends GlassesMessage {
  const GlassesTextMessage({
    required super.id,
    required this.text,
    required this.ttl,
    super.ts,
  });

  /// Texte brut nettoyé, tronqué à [GlassesMessage.maxChars].
  final String text;
  final Duration ttl;
}

/// Message picto / animation du coach (`type: "icon"`).
final class GlassesIconMessage extends GlassesMessage {
  const GlassesIconMessage({
    required super.id,
    required this.icon,
    required this.ttl,
    super.ts,
  });

  final GlassesIcon icon;
  final Duration ttl;
}

/// Commande de pilotage du chrono du coach (`type: "chrono"`).
final class GlassesChronoMessage extends GlassesMessage {
  const GlassesChronoMessage({
    required super.id,
    required this.action,
    this.mode,
    this.valueMs,
    super.ts,
  });

  final GlassesChronoAction action;
  final GlassesChronoMode? mode;
  final int? valueMs;
}

/// Payload publié par le mobile sportif sur le topic LiveKit `engo_status`.
///
/// ```json
/// {"v":1,"connected":true,"ts":1793189739144}
/// ```
class EngoStatusMessage {
  static const int formatVersion = 1;

  const EngoStatusMessage({
    required this.connected,
    required this.ts,
  });

  final bool connected;
  final int ts;

  Map<String, Object> toJson() => <String, Object>{
    'v': formatVersion,
    'connected': connected,
    'ts': ts,
  };

  List<int> toUtf8Bytes() => utf8.encode(jsonEncode(toJson()));
}

/// Les polices ActiveLook par défaut ne gèrent que l'ASCII : les caractères accentués sont
/// remplacés par leur équivalent sans accent, les autres caractères non pris en charge par `?`.
String toGlassesAscii(String text) {
  const map = <String, String>{
    'à': 'a', 'á': 'a', 'â': 'a', 'ã': 'a', 'ä': 'a', 'å': 'a',
    'À': 'A', 'Á': 'A', 'Â': 'A', 'Ã': 'A', 'Ä': 'A', 'Å': 'A',
    'ç': 'c', 'Ç': 'C',
    'è': 'e', 'é': 'e', 'ê': 'e', 'ë': 'e',
    'È': 'E', 'É': 'E', 'Ê': 'E', 'Ë': 'E',
    'ì': 'i', 'í': 'i', 'î': 'i', 'ï': 'i',
    'Ì': 'I', 'Í': 'I', 'Î': 'I', 'Ï': 'I',
    'ñ': 'n', 'Ñ': 'N',
    'ò': 'o', 'ó': 'o', 'ô': 'o', 'õ': 'o', 'ö': 'o',
    'Ò': 'O', 'Ó': 'O', 'Ô': 'O', 'Õ': 'O', 'Ö': 'O',
    'ù': 'u', 'ú': 'u', 'û': 'u', 'ü': 'u',
    'Ù': 'U', 'Ú': 'U', 'Û': 'U', 'Ü': 'U',
    'ý': 'y', 'ÿ': 'y', 'Ý': 'Y',
    'œ': 'oe', 'Œ': 'OE', 'æ': 'ae', 'Æ': 'AE', 'ß': 'ss',
    '’': "'", '‘': "'", '“': '"', '”': '"', '«': '"', '»': '"',
    '–': '-', '—': '-', '…': '...', '€': 'EUR', '°': 'o',
    ' ': ' ', '\t': ' ', '\n': ' ', '\r': ' ',
  };
  final out = StringBuffer();
  for (final rune in text.runes) {
    final char = String.fromCharCode(rune);
    final mapped = map[char];
    if (mapped != null) {
      out.write(mapped);
    } else if (rune >= 32 && rune < 127) {
      out.write(char);
    } else {
      out.write('?');
    }
  }
  return out.toString();
}

/// Largeurs des caractères de la police ActiveLook par défaut (Computer Modern Sans Serif,
/// proportionnelle). L'API ActiveLook n'offre aucune commande pour mesurer un texte ni pour le
/// centrer : la largeur d'une ligne est estimée ici, à partir de largeurs relatives (en em) et d'un
/// seul coefficient [emPx], à ajuster d'après ce qu'on mesure sur les lunettes.
class GlassesFontMetrics {
  /// Taille de l'em en pixels pour la police 2 (35 px de haut, soit environ 0,9 em).
  /// SEULE valeur à ajuster : si les messages paraissent trop à gauche ou à droite, ou coupés,
  /// mesurer la largeur réelle d'une ligne connue et corriger ce coefficient.
  static const double emPx = 39;

  static const List<double> _lower = [
    0.48, 0.52, 0.44, 0.52, 0.44, 0.30, 0.47, 0.52, 0.24, 0.27, 0.50, 0.24, 0.80, //
    0.52, 0.50, 0.52, 0.52, 0.34, 0.38, 0.36, 0.52, 0.50, 0.74, 0.50, 0.50, 0.45,
  ];
  static const List<double> _upper = [
    0.67, 0.56, 0.58, 0.64, 0.50, 0.47, 0.63, 0.64, 0.29, 0.39, 0.62, 0.44, 0.85, //
    0.64, 0.67, 0.50, 0.67, 0.57, 0.49, 0.56, 0.63, 0.67, 0.88, 0.67, 0.67, 0.55,
  ];

  /// Largeur relative (en em) d'un caractère ASCII.
  static double _em(int unit) {
    if (unit >= 97 && unit <= 122) return _lower[unit - 97];
    if (unit >= 65 && unit <= 90) return _upper[unit - 65];
    if (unit >= 48 && unit <= 57) return 0.52;
    switch (String.fromCharCode(unit)) {
      case ' ':
        return 0.33;
      case '.':
      case ',':
      case ':':
      case ';':
      case '!':
      case "'":
        return 0.26;
      case '-':
        return 0.33;
      case '?':
        return 0.45;
      case '(':
      case ')':
        return 0.39;
      default:
        return 0.55;
    }
  }

  /// Largeur estimée de [text] en pixels.
  static double textWidth(String text) {
    var em = 0.0;
    for (final unit in text.codeUnits) {
      em += _em(unit);
    }
    return em * emPx;
  }
}

/// Découpe [ascii] (déjà passé par [toGlassesAscii]) en lignes dont la largeur estimée ne dépasse
/// pas [maxWidth] pixels, en coupant aux espaces ; un mot plus large qu'une ligne est coupé. Au plus
/// [maxLines] lignes : au-delà, la dernière est tronquée par `..`.
List<String> wrapGlassesText(
  String ascii, {
  double maxWidth = GlassesLayout.usableWidth,
  int maxLines = GlassesLayout.maxLines,
}) {
  final lines = <String>[];
  var current = '';

  void flush() {
    if (current.isNotEmpty) lines.add(current);
    current = '';
  }

  for (var word in ascii.split(RegExp(r' +')).where((w) => w.isNotEmpty)) {
    while (GlassesFontMetrics.textWidth(word) > maxWidth) {
      // Mot plus large qu'une ligne : on en détache le plus long préfixe qui tient.
      var cut = word.length - 1;
      while (cut > 1 && GlassesFontMetrics.textWidth(word.substring(0, cut)) > maxWidth) {
        cut--;
      }
      flush();
      lines.add(word.substring(0, cut));
      word = word.substring(cut);
    }
    if (current.isEmpty) {
      current = word;
    } else if (GlassesFontMetrics.textWidth('$current $word') <= maxWidth) {
      current = '$current $word';
    } else {
      flush();
      current = word;
    }
  }
  flush();

  if (lines.length <= maxLines) return lines;
  final kept = lines.sublist(0, maxLines);
  var last = kept.last;
  while (last.length > 1 && GlassesFontMetrics.textWidth('$last..') > maxWidth) {
    last = last.substring(0, last.length - 1);
  }
  kept[maxLines - 1] = '$last..';
  return kept;
}

/// Une ligne de texte à envoyer aux lunettes : texte et point d'ancrage dans le repère de l'afficheur.
class GlassesLine {
  const GlassesLine(this.text, this.x, this.y);

  final String text;
  final int x;
  final int y;
}

/// Géométrie du message sur l'afficheur ActiveLook (304 × 256 pixels).
///
/// Police 2 : 35 px de haut (documentation ActiveLook : polices 0 à 3 = 24, 24, 35 et 49 px,
/// Computer Modern Sans Serif, proportionnelles). Avec la rotation 4 utilisée par l'appli, le
/// texte est tourné de 180° autour du point d'ancrage (x, y) : il s'étend vers les x décroissants
/// et vers les y décroissants. L'ancrage est donc le coin bas-droit de la boîte de texte dans le
/// repère de l'afficheur ; vu de l'utilisateur, l'écran est retourné (haut gauche de l'écran =
/// x et y grands).
///
/// Le message est centré à partir de son contenu : verticalement d'après le nombre de lignes,
/// horizontalement d'après la largeur estimée de chaque ligne ([GlassesFontMetrics]).
class GlassesLayout {
  static const int displayW = 304;
  static const int displayH = 256;
  static const int fontId = 2;
  static const int fontHeight = 35;
  static const int lineGap = 4;
  static const int margin = 8;

  /// Largeur utile entre les marges.
  static const double usableWidth = (displayW - 2 * margin) * 1.0;

  static const int linePitch = fontHeight + lineGap;

  /// Lignes qui tiennent entre les marges : (256 - 2 × 8) / 39 = 6.
  static const int maxLines = (displayH - 2 * margin) ~/ linePitch;

  /// Place [lines] au centre de l'afficheur : bloc centré verticalement, chaque ligne centrée
  /// horizontalement d'après sa largeur estimée.
  static List<GlassesLine> place(List<String> lines) {
    if (lines.isEmpty) return const [];
    final count = lines.length.clamp(1, maxLines).toInt();
    final blockHeight = count * fontHeight + (count - 1) * lineGap;
    final top = (displayH - blockHeight) / 2; // haut du bloc, côté utilisateur

    final placed = <GlassesLine>[];
    for (var i = 0; i < count; i++) {
      final width = GlassesFontMetrics.textWidth(lines[i]).clamp(0.0, usableWidth).toDouble();
      final viewerLeft = (displayW - width) / 2;
      final viewerTop = top + i * linePitch;
      placed.add(GlassesLine(
        lines[i],
        (displayW - viewerLeft).round(),
        (displayH - viewerTop).round(),
      ));
    }
    return placed;
  }
}
