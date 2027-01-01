// AM's fonts (re/notes/fonts-spec.md): the bundled Google Fonts catalog, font ids as text layers
// store them, downloads, imported fonts, and loading a font into Flutter for previews.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// One family of the catalog (F/Db.java): category 1 sans-serif, 2 serif, 3 display,
/// 4 handwriting, 5 monospace, 100 imported; language subset ids; variants.
class FontFamily {
  FontFamily(this.name, this.category, this.subsets, this.variants, this.urls);

  final String name;
  final int category;
  final List<int> subsets;
  final List<FontVariant> variants;

  /// Direct TTF links by variant code, for the families Google's font provider does not serve.
  final Map<int, String> urls;
}

/// A weight and style of a family; `code` is AM's v: weight / 100, plus 10 when italic.
class FontVariant {
  const FontVariant(this.family, this.weight, this.italic);

  final String family;
  final int weight;
  final bool italic;

  int get code => weight ~/ 100 + (italic ? 10 : 0);

  /// The id a text layer stores (`googlefonts?name=Roboto&weight=400[&italic=1]`), or
  /// `imported?name=<file>` for an imported font (weight 0).
  String get id => weight == 0
      ? 'imported?name=$family'
      : 'googlefonts?name=$family&weight=$weight${italic ? '&italic=1' : ''}';

  /// S.dO: "Roboto Bold Italic".
  String get displayName => fontDisplayName(family, weight, italic);
}

const _weightNames = {
  100: 'Thin',
  200: 'Extra Light',
  300: 'Light',
  400: 'Regular',
  500: 'Medium',
  600: 'Semi Bold',
  700: 'Bold',
  800: 'Extra Bold',
  900: 'Black',
};

String fontDisplayName(String family, int weight, bool italic) =>
    '$family ${weight == 0 ? '' : _weightNames[weight] ?? '$weight'}'
    '${italic ? ' Italic' : ''}';

/// A font id taken apart (cv.Db.cC): imported, or a Google family, weight (400 when absent)
/// and italic. Null for ids AM reports missing (systemfonts and unknown schemes).
({bool imported, String family, int weight, bool italic})? parseFontId(
  String id,
) {
  final q = id.indexOf('?');
  if (q < 0) return null;
  final scheme = id.substring(0, q);
  // The family keeps its spaces and is not URL-encoded, so split by hand.
  final args = <String, String>{
    for (final kv in id.substring(q + 1).split('&'))
      if (kv.contains('='))
        kv.substring(0, kv.indexOf('=')): kv.substring(kv.indexOf('=') + 1),
  };
  final name = args['name'];
  if (name == null || name.isEmpty) return null;
  return switch (scheme) {
    'imported' => (imported: true, family: name, weight: 0, italic: false),
    'googlefonts' || 'com.google.android.gms.fonts' => (
      imported: false,
      family: name,
      weight: int.tryParse(args['weight'] ?? '') ?? 400,
      italic: args['italic'] == '1',
    ),
    _ => null,
  };
}

/// The file the renderer looks the id up by (render/src/text.rs `font_file`).
String fontFileName(String id) {
  final p = parseFontId(id);
  if (p == null) return 'Roboto-400.ttf';
  if (p.imported) return p.family;
  return '${p.family}-${p.weight}${p.italic ? '-italic' : ''}.ttf';
}

/// The catalog, read once (res/raw/fontdb.json): 884 families in AM's "Popular" order.
Future<List<FontFamily>> fontCatalog() => _catalog ??= () async {
  final j =
      jsonDecode(await rootBundle.loadString('assets/am/fontdb.json'))
          as Map<String, dynamic>;
  return [
    for (final MapEntry(key: name, value: v)
        in (j['fonts'] as Map<String, dynamic>).entries)
      FontFamily(
        name,
        v['c'] as int,
        List<int>.from(v['s'] as List),
        [
          for (final c in v['v'] as List)
            FontVariant(name, (c as int) % 10 * 100, c > 9),
        ],
        {
          for (final MapEntry(:key, :value)
              in ((v['f'] as Map<String, dynamic>?) ?? const {}).entries)
            int.parse(key): value as String,
        },
      ),
  ];
}();
Future<List<FontFamily>>? _catalog;

Future<Directory> _dir(String name) async {
  final d = Directory('${(await getApplicationSupportDirectory()).path}/$name');
  await d.create(recursive: true);
  return d;
}

/// Where imported fonts (userfonts/) or downloaded ones (dlfonts/) are kept.
Future<Directory> fontsFolder({required bool imported}) =>
    _dir(imported ? 'userfonts' : 'dlfonts');

/// Imported fonts (userfonts/): one family each, named after the file.
Future<List<FontFamily>> importedFonts() async {
  final d = await _dir('userfonts');
  final files = d.listSync().whereType<File>().where(
    (f) => f.path.endsWith('.ttf') || f.path.endsWith('.otf'),
  );
  return [
    for (final f in files)
      FontFamily(f.uri.pathSegments.last, 100, const [], [
        FontVariant(f.uri.pathSegments.last, 0, false),
      ], const {}),
  ];
}

/// Copies a picked font file into userfonts/ (FontBrowserActivity import); false when a file
/// of that name is already there, as AM skips it.
Future<bool> importFont(String name, Stream<List<int>> data) async {
  final ext = name.toLowerCase().endsWith('.otf') ? 'otf' : 'ttf';
  final base = name.contains('.')
      ? name.substring(0, name.lastIndexOf('.'))
      : name;
  final f = File('${(await _dir('userfonts')).path}/$base.$ext');
  if (f.existsSync()) return false;
  final sink = f.openWrite();
  await sink.addStream(data);
  await sink.close();
  return true;
}

final _inFlight = <String, Future<File>>{};

/// The font file for [id], downloaded the first time: from the catalog's own link when it
/// has one, else through Google Fonts' CSS API, which names the TTF on fonts.gstatic.com (AM
/// asks Google Play Services, which CatsLoveCut cannot use). Throws when the family is unknown or
/// the download fails.
Future<File> fontFile(String id) => _inFlight[id] ??= () async {
  try {
    final p = parseFontId(id);
    if (p == null) throw 'not a font CatsLoveCut knows: $id';
    if (p.imported) {
      final f = File('${(await _dir('userfonts')).path}/${p.family}');
      if (!f.existsSync()) throw 'the imported font ${p.family} is gone';
      return f;
    }
    final f = File('${(await _dir('dlfonts')).path}/${fontFileName(id)}');
    if (f.existsSync() && f.lengthSync() > 0) return f;
    final fam = (await fontCatalog())
        .where((x) => x.name == p.family)
        .firstOrNull;
    if (fam == null) throw 'the font ${p.family} is not in the catalog';
    final code = p.weight ~/ 100 + (p.italic ? 10 : 0);
    var url = fam.urls[code]?.replaceFirst('http://', 'https://');
    if (url == null) {
      final css = utf8.decode(
        await _get(
          'https://fonts.googleapis.com/css?family='
          '${Uri.encodeComponent(p.family)}:${p.weight}${p.italic ? 'italic' : ''}',
        ),
      );
      url = RegExp(r'url\((https://[^)]+\.ttf)\)').firstMatch(css)?.group(1);
      if (url == null) throw 'Google Fonts has no TTF for ${p.family}';
    }
    final bytes = await _get(url);
    if (bytes.isEmpty) throw 'Network error';
    final tmp = File('${f.path}.part');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(f.path);
    return f;
  } finally {
    _inFlight.remove(id);
  }
}();

Future<Uint8List> _get(String url) async {
  // No browser User-Agent, so the CSS API answers with TrueType links.
  final c = HttpClient()..userAgent = null;
  try {
    final r = await (await c.getUrl(Uri.parse(url))).close();
    if (r.statusCode != 200) throw 'HTTP ${r.statusCode} for $url';
    final b = BytesBuilder(copy: false);
    await r.forEach(b.add);
    return b.takeBytes();
  } finally {
    c.close();
  }
}

final _loaded = <String, Future<String?>>{};

/// A Flutter font family name showing [id], loaded on first use; null when it cannot load.
Future<String?> flutterFont(String id) => _loaded[id] ??= () async {
  try {
    final f = await fontFile(id);
    final family = 'amfont:$id';
    await (FontLoader(
      family,
    )..addFont(f.readAsBytes().then(ByteData.sublistView))).load();
    return family;
  } catch (_) {
    _loaded.remove(id);
    return null;
  }
}();

/// AM's recently used fonts (RecentStrings, newest first, 20) and favorites, kept in files.
class FontPrefs {
  static Future<File> _file(String n) async =>
      File('${(await getApplicationSupportDirectory()).path}/$n');

  static Future<List<String>> _read(String n) async {
    try {
      final f = await _file(n);
      return f.existsSync()
          ? List<String>.from(jsonDecode(await f.readAsString()) as List)
          : [];
    } catch (_) {
      return [];
    }
  }

  static Future<void> _write(String n, List<String> v) async =>
      (await _file(n)).writeAsString(jsonEncode(v));

  static Future<List<String>> recent() => _read('font_recent.json');
  static Future<List<String>> favorites() => _read('font_favorites.json');

  static Future<void> used(String id) async {
    final r = await recent();
    await _write(
      'font_recent.json',
      [id, ...r.where((x) => x != id)].take(20).toList(),
    );
  }

  static Future<void> setFavorite(String id, bool on) async {
    final f = (await favorites()).where((x) => x != id).toList();
    await _write('font_favorites.json', on ? [...f, id] : f);
  }
}
