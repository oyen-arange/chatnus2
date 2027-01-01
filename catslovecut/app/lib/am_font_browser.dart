// AM's font picking (re/notes/fonts-spec.md 5-6): the Edit Text bar's font name and mini list,
// and the Font Browser page.
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import 'am_fonts.dart';
import 'am_ui.dart';

/// [id]'s display name, drawn in that font once it has loaded ("?" for a font CatsLoveCut does not
/// know, "⚠️name" for one it cannot load, as fJx shows them).
class FontName extends StatelessWidget {
  const FontName(this.id, {super.key, this.size = 16, this.text});

  final String id;
  final double size;

  /// What to write instead of the name (the strip's "Abc").
  final String? text;

  @override
  Widget build(BuildContext context) {
    final p = parseFontId(id);
    final name = p == null
        ? '?'
        : (text ?? fontDisplayName(p.family, p.weight, p.italic)).trim();
    // AM's own Roboto 400 is the default face here too; nothing to load.
    final builtIn = fontFileName(id) == 'Roboto-400.ttf';
    return FutureBuilder(
      future: builtIn ? Future<String?>.value('Roboto') : flutterFont(id),
      builder: (context, s) => Text(
        s.connectionState == ConnectionState.done && s.data == null && p != null
            ? '⚠️$name'
            : name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.center,
        style: TextStyle(
          fontFamily: s.data,
          fontSize: size,
          color: s.data == null && s.connectionState != ConnectionState.done
              ? const Color(0x22ffffff)
              : AmColors.w1,
        ),
      ),
    );
  }
}

/// The Edit Text bar's font strip (t6, AFe): recent fonts then favorites, the current one
/// marked, and View All Fonts under it.
class FontStrip extends StatefulWidget {
  const FontStrip({super.key, required this.current, required this.onPick});

  final String current;
  final ValueChanged<String> onPick;

  @override
  State<FontStrip> createState() => _FontStripState();
}

class _FontStripState extends State<FontStrip> {
  List<String>? _recent, _favs;

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<void> _read() async {
    final r = await FontPrefs.recent(), f = await FontPrefs.favorites();
    if (mounted) {
      setState(() {
        _recent = r;
        _favs = f;
      });
    }
  }

  /// wGw/fJx.t6: n recent fonts (fewer when there are favorites), with the current font put
  /// first when it is not shown already, then every favorite.
  List<(String, String?)> _items() {
    String label(String id) {
      final p = parseFontId(id);
      return p == null ? id : fontDisplayName(p.family, p.weight, p.italic);
    }

    final favs = [...?_favs]..sort((a, b) => label(a).compareTo(label(b)));
    final recent = [
      for (final r in _recent ?? const <String>[])
        if (!favs.take(3).contains(r)) r,
    ];
    final n = favs.isEmpty ? recent.length : (6 - favs.length).clamp(3, 99);
    var part = recent.take(n).toList();
    final cur = widget.current;
    if (!part.contains(cur) && !favs.take(3).contains(cur)) {
      part = [cur, ...recent.take(n < 1 ? 0 : n - 1)];
    }
    return [
      for (final (i, id) in part.indexed) (id, i == 0 ? 'recent' : null),
      for (final (i, id) in favs.indexed) (id, i == 0 ? 'fav' : null),
    ];
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Container(
        height: 68,
        color: const Color(0xff2a2f36),
        child: _recent == null
            ? const SizedBox()
            : ListView(
                scrollDirection: Axis.horizontal,
                children: [for (final (id, head) in _items()) _cell(id, head)],
              ),
      ),
      Padding(
        padding: const EdgeInsets.all(4),
        child: ActionChip(
          avatar: const AmIcon('ac_media_addpopup_view_all', width: 14),
          label: const Text('View All Fonts'),
          backgroundColor: AmColors.s8,
          labelStyle: const TextStyle(color: AmColors.w1, fontSize: 12),
          onPressed: () async {
            final id = await Navigator.of(context).push<String>(
              MaterialPageRoute(builder: (_) => const FontBrowserPage()),
            );
            if (id != null) widget.onPick(id);
            _read();
          },
        ),
      ),
    ],
  );

  Widget _cell(String id, String? head) {
    final on = id == widget.current;
    final p = parseFontId(id);
    return Tooltip(
      message: p == null ? id : fontDisplayName(p.family, p.weight, p.italic),
      child: GestureDetector(
        onTap: () => widget.onPick(id),
        child: Container(
          width: head == null ? 65 : 85,
          margin: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(5),
            border: on ? Border.all(color: AmColors.y1) : null,
          ),
          child: Row(
            children: [
              if (head != null)
                Padding(
                  padding: const EdgeInsets.only(left: 2),
                  child: head == 'recent'
                      ? const AmIcon('ic_recent', width: 20)
                      : const AmIcon('ac_fav_on', width: 20),
                ),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    FontName(id, size: 20, text: 'Abc'),
                    Text(
                      p == null
                          ? id
                          : fontDisplayName(p.family, p.weight, p.italic),
                      maxLines: 2,
                      textAlign: TextAlign.center,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 9,
                        color: on ? AmColors.y1 : AmColors.w1,
                      ),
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
}

/// FontBrowserActivity: every variant of the catalog (and imported fonts) in two columns,
/// filtered by the drawer, with search. Pops the picked font id.
class FontBrowserPage extends StatefulWidget {
  const FontBrowserPage({super.key});

  @override
  State<FontBrowserPage> createState() => _FontBrowserPageState();
}

class _FontBrowserPageState extends State<FontBrowserPage> {
  List<FontFamily>? _all;
  Set<String> _favs = {};
  // fontFilter*: none checked shows every category. 110 is Favorite, 100 Imported.
  final _cats = <int>{};
  bool _alphabetical = false;
  int _language = 0;
  String? _query;
  final _search = TextEditingController();
  final _scaffold = GlobalKey<ScaffoldState>();
  String? _loading;

  static const _catNames = {
    2: 'Serif',
    1: 'Sans Serif',
    3: 'Display',
    4: 'Handwriting',
    5: 'Monospace',
    110: 'Favorite',
    100: 'Imported',
  };
  static const _languages = {
    1: 'Latin', 13: 'Greek', 14: 'Hebrew', 16: 'Cyrillic', 20: 'Arabic', //
    23: 'Thai',
    31: 'Korean',
    32: 'Japanese',
    19: 'Devanagari',
    18: 'Vietnamese',
  };

  @override
  void initState() {
    super.initState();
    _read();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _read() async {
    final cat = await fontCatalog(), imp = await importedFonts();
    final favs = await FontPrefs.favorites();
    if (mounted) {
      setState(() {
        _all = [...imp, ...cat];
        _favs = favs.toSet();
      });
    }
  }

  /// Hb7: families filtered by search (word starts), sorted, expanded into variants, then
  /// kept by category or favorite and language.
  List<FontVariant> _variants() {
    final q = _query?.toLowerCase().trim() ?? '';
    final fams = [
      for (final f in _all ?? const <FontFamily>[])
        if (q.isEmpty ||
            f.name.toLowerCase().startsWith(q) ||
            f.name.toLowerCase().contains(' $q'))
          f,
    ];
    if (_alphabetical) fams.sort((a, b) => a.name.compareTo(b.name));
    final cats = _cats.where((c) => c != 110).toSet();
    final selected = cats.isEmpty && !_cats.contains(110)
        ? {1, 2, 3, 4, 5, 100}
        : cats;
    return [
      for (final f in fams)
        for (final v in f.variants)
          if ((_cats.contains(110) && _favs.contains(v.id)) ||
              (selected.contains(f.category) &&
                  (_language == 0 || f.subsets.contains(_language))))
            v,
    ];
  }

  String get _title {
    if (_cats.isEmpty) {
      return _language == 0 ? 'All Fonts' : '${_languages[_language]} Fonts';
    }
    if (_cats.length == 1 && _language == 0) {
      return '${_catNames[_cats.single]} Fonts';
    }
    return 'Fonts (Filtered)';
  }

  Future<void> _pick(FontVariant v) async {
    setState(() => _loading = v.id);
    try {
      await fontFile(v.id);
      await FontPrefs.used(v.id);
      if (mounted) Navigator.of(context).pop(v.id);
    } catch (e) {
      if (!mounted) return;
      setState(() => _loading = null);
      await showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Could not load font'),
          content: Text(
            'The font you selected is not available. Please check your internet '
            'connection.\n\n$e',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(c).pop(),
              child: const Text('OK'),
            ),
          ],
        ),
      );
    }
  }

  Future<void> _toggleFav(FontVariant v) async {
    final on = !_favs.contains(v.id);
    if (on) {
      // AM adds a favorite only once the font loads.
      try {
        await fontFile(v.id);
      } catch (_) {
        return;
      }
    }
    await FontPrefs.setFavorite(v.id, on);
    if (mounted) setState(() => on ? _favs.add(v.id) : _favs.remove(v.id));
  }

  Future<void> _import() async {
    final picked = await FilePicker.pickFiles();
    final failed = <String>[];
    for (final f in picked) {
      final n = f.name.toLowerCase();
      if (!n.endsWith('.ttf') && !n.endsWith('.otf')) {
        failed.add(f.name);
        continue;
      }
      await importFont(f.name, f.xFile.openRead());
    }
    await _read();
    if (failed.isNotEmpty && mounted) {
      await showDialog<void>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Import Failed'),
          content: Text(
            'This is not a font file, or is a font format that your operating '
            'system does not support.\n\n${failed.join(', ')}',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(c).pop(),
              child: const Text('OK'),
            ),
          ],
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final list = _all == null ? null : _variants();
    final hasImported = _all?.any((f) => f.category == 100) ?? false;
    return Scaffold(
      key: _scaffold,
      backgroundColor: const Color(0xff262a3c),
      onDrawerChanged: (_) => setState(() {
        _query = null;
        _search.clear();
      }),
      drawer: Drawer(
        backgroundColor: AmColors.a9,
        child: SafeArea(
          child: ListView(
            children: [
              ListTile(
                leading: const AmIcon('ac_ic_import'),
                title: const Text(
                  'Import Fonts',
                  style: TextStyle(color: AmColors.w1),
                ),
                onTap: () {
                  Navigator.of(context).pop();
                  _import();
                },
              ),
              for (final MapEntry(key: c, value: name) in _catNames.entries)
                if (c != 100 || hasImported)
                  CheckboxListTile(
                    dense: true,
                    value: _cats.contains(c),
                    title: Text(
                      name,
                      style: const TextStyle(color: AmColors.w1),
                    ),
                    onChanged: (on) => setState(
                      () => on == true ? _cats.add(c) : _cats.remove(c),
                    ),
                  ),
              const Divider(color: AmColors.w1, indent: 10, endIndent: 10),
              ListTile(
                dense: true,
                title: const Text(
                  'Sorting',
                  style: TextStyle(color: AmColors.w1),
                ),
                trailing: DropdownButton<bool>(
                  value: _alphabetical,
                  dropdownColor: AmColors.a11,
                  style: const TextStyle(color: AmColors.w1),
                  items: const [
                    DropdownMenuItem(value: false, child: Text('Popular')),
                    DropdownMenuItem(value: true, child: Text('Alphabetical')),
                  ],
                  onChanged: (v) => setState(() => _alphabetical = v ?? false),
                ),
              ),
              ListTile(
                dense: true,
                title: const Text(
                  'Languages',
                  style: TextStyle(color: AmColors.w1),
                ),
                trailing: DropdownButton<int>(
                  value: _language,
                  dropdownColor: AmColors.a11,
                  style: const TextStyle(color: AmColors.w1),
                  items: [
                    const DropdownMenuItem(
                      value: 0,
                      child: Text('All Languages'),
                    ),
                    for (final MapEntry(:key, :value) in _languages.entries)
                      DropdownMenuItem(value: key, child: Text(value)),
                  ],
                  onChanged: (v) => setState(() => _language = v ?? 0),
                ),
              ),
            ],
          ),
        ),
      ),
      body: SafeArea(
        child: Stack(
          children: [
            Column(
              children: [
                Container(
                  height: 42,
                  decoration: const BoxDecoration(
                    border: Border(
                      bottom: BorderSide(color: Color(0x19ffffff), width: 0.5),
                    ),
                  ),
                  child: Row(
                    children: [
                      if (_query == null) ...[
                        IconButton(
                          tooltip: 'Filters',
                          onPressed: () => _scaffold.currentState?.openDrawer(),
                          icon: const AmIcon('ac_ic_hamburger_menu'),
                        ),
                        Expanded(
                          child: Text(
                            _title,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              fontSize: 14,
                              color: AmColors.w1,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Search',
                          onPressed: () => setState(() => _query = ''),
                          icon: const AmIcon('ic_search_white_24dp'),
                        ),
                      ] else ...[
                        const SizedBox(width: 12),
                        Expanded(
                          child: TextField(
                            controller: _search,
                            autofocus: true,
                            style: const TextStyle(
                              color: AmColors.y1,
                              fontSize: 14,
                            ),
                            decoration: const InputDecoration(
                              hintText: 'Type Here to Search',
                              hintStyle: TextStyle(color: Color(0x4dffffff)),
                              border: InputBorder.none,
                            ),
                            onChanged: (q) => setState(() => _query = q),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Cancel search',
                          onPressed: () => setState(() {
                            _query = null;
                            _search.clear();
                          }),
                          icon: const AmIcon('ac_ic_cancel'),
                        ),
                      ],
                    ],
                  ),
                ),
                Expanded(
                  child: list == null
                      ? const Center(
                          child: CircularProgressIndicator(color: AmColors.y1),
                        )
                      : list.isEmpty
                      ? const Center(
                          child: Text(
                            'No fonts found',
                            style: TextStyle(color: AmColors.w1),
                          ),
                        )
                      : GridView.builder(
                          gridDelegate:
                              const SliverGridDelegateWithFixedCrossAxisCount(
                                crossAxisCount: 2,
                                mainAxisExtent: 100,
                              ),
                          itemCount: list.length,
                          itemBuilder: (context, i) => _cell(list[i]),
                        ),
                ),
              ],
            ),
            if (_loading != null)
              Center(
                child: Container(
                  width: 200,
                  height: 120,
                  decoration: BoxDecoration(
                    color: const Color(0xff35394e),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: const Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        'Loading Font',
                        style: TextStyle(fontSize: 12, color: AmColors.w1),
                      ),
                      SizedBox(height: 12),
                      CircularProgressIndicator(color: AmColors.y1),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// fontbrowser_item: the preview (AM's picture of the font, or the name in the font for
  /// imported ones), the name, and the favorite star.
  Widget _cell(FontVariant v) {
    final name = v.displayName.trim();
    final fav = _favs.contains(v.id);
    return InkWell(
      onTap: () => _pick(v),
      child: Container(
        decoration: BoxDecoration(
          border: Border.all(color: const Color(0x19ffffff), width: 0.5),
        ),
        child: Stack(
          children: [
            Column(
              children: [
                SizedBox(
                  height: 46,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 10, 10, 0),
                    child: v.weight == 0
                        ? FontName(v.id, size: 20, text: 'Abcdefg')
                        : _Thumb(name, v.id),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, color: AmColors.w1),
                ),
              ],
            ),
            Positioned(
              right: 0,
              bottom: 0,
              child: IconButton(
                tooltip: fav ? 'Remove favorite' : 'Add favorite',
                onPressed: () => _toggleFav(v),
                icon: AmIcon(fav ? 'ac_fav_on' : 'ac_fav_off', width: 20),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Hb7: the bundled picture (assets/fontthumb), else AM's online one, else the name in the font.
class _Thumb extends StatelessWidget {
  const _Thumb(this.name, this.id);

  final String name, id;

  @override
  Widget build(BuildContext context) => Image.asset(
    'assets/am/fontthumb/$name.webp',
    height: 27,
    fit: BoxFit.contain,
    errorBuilder: (context, e, s) => Image.network(
      'https://alight-fonts.firebaseapp.com/appdata/fontthumbs/20180905A/webp/'
      '${Uri.encodeComponent(name)}.webp',
      height: 27,
      fit: BoxFit.contain,
      errorBuilder: (context, e, s) => FontName(id, size: 20, text: 'Abcdefg'),
    ),
  );
}
