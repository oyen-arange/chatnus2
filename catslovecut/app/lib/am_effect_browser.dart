// AM's effect browser (EffectBrowserActivity, effect_browser_activity.xml), from
// re/notes/effect-browser-spec.md: recommended effects, recently used and favorites, the
// category grid, a category's effects, search, and the detail card that adds one. It pops the
// picked effect.
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'am_ui.dart';

const _s6 = Color(0xff3b3f54),
    _s8 = AmColors.s8,
    _s10 = Color(0xff262a3c),
    _a12 = Color(0xff0c0d13);

/// The categories in JS.wgr's order, by the `category` their effects name, with their thumb.
/// Recently Used never shows in the grid, and Experimental needs a preference CatsLoveCut lacks.
const _categories = [
  ('color', 'Color & Light', 'ic_category_thumbnail_colorlight'),
  ('drawing', 'Drawing & Edge', 'ic_category_thumbnail_drawingedge'),
  ('blur', 'Blur', 'ic_category_thumbnail_blur'),
  ('distort', 'Distortion/Warp', 'ic_category_thumbnail_warp'),
  ('procedural', 'Procedural', 'ic_category_thumbnail_procedural'),
  ('3d', '3D', 'ic_category_thumbnail_3d'),
  ('transform', 'Move/Transform', 'ic_category_thumbnail_movetransform'),
  ('repeat', 'Repeat', 'ic_category_thumbnail_repeat'),
  ('matte', 'Matte/Mask/Key', 'ic_category_thumbnail_mask'),
  ('opacity', 'Opacity/Visibility', 'ic_category_thumbnail_opacity'),
  ('text', 'Text', 'ic_category_thumbnail_text'),
  ('', 'Other', null),
];

/// The tags AM knows (gLa.gy), in its order, with their names.
const amEffectTags = {
  'auto': 'Auto',
  'bend': 'Bend',
  'blending': 'Blending',
  'block': 'Block',
  'blur': 'Blur',
  'channel': 'Channel',
  'classic': 'Classic',
  'color': 'Color',
  'colorGrading': 'Color Grading',
  'compositing': 'Compositing',
  'contour': 'Contour',
  'camera': 'Camera',
  'drawing': 'Drawing',
  'distortion': 'Distortion',
  'edge': 'Edge',
  'energy': 'Energy',
  'essentials': 'Essentials',
  'fractal': 'Fractal',
  'frame': 'Frame',
  'fun': 'Fun',
  'geometric': 'Geometric',
  'glitch': 'Glitch',
  'gradient': 'Gradient',
  'greenscreen': 'Green Screen',
  'key': 'Key',
  'kinetic': 'Kinetic',
  'lighting': 'Lighting',
  'line': 'Line',
  'lumaMap': 'Luma Map',
  'mask': 'Mask',
  'matte': 'Matte',
  'membersOnly': 'Members-Only',
  'neon': 'Neon',
  'noise': 'Noise',
  'opacity': 'Opacity',
  'outline': 'Outline',
  'parenting': 'Layer Parenting',
  'particle': 'Particle',
  'path': 'Path',
  'pattern': 'Pattern',
  'pop': 'Pop',
  'procedural': 'Procedural',
  'progress': 'Progress',
  'propAdjust': 'Property Adjust',
  'random': 'Random',
  'raster': 'Raster',
  'raymarch': 'Raymarch',
  'repeat': 'Repeat',
  'retro': 'Retro',
  'rhythmic': 'Rhythmic',
  'shake': 'Shake',
  'shape': 'Shape',
  'sharpen': 'Sharpen',
  'stroke': 'Stroke',
  'stylish': 'Stylish',
  'text': 'Text',
  'texture': 'Texture',
  '3d': '3D',
  '360': '360',
  'time': 'Time',
  'transform': 'Transform',
  'utility': 'Utility',
  'vr': 'VR',
  'vector': 'Vector',
  'visibility': 'Visibility',
  'warp': 'Warp',
};

/// The members-only effects (dZt.Vy).
const amPremiumEffects = {
  'com.alightcreative.effects.extrude',
  'com.alightcreative.effects.starpoly',
  'com.alightcreative.effects.pagecurl',
  'com.alightcreative.effects.lumastamper',
  'com.alightcreative.effects.softglow',
  'com.alightcreative.effects.edgeglow',
  'com.alightcreative.effects.ominoglass',
  'com.alightcreative.effects.ominodiff',
  'com.alightcreative.effects.hollowbox',
  'com.alightcreative.effects.electricedges',
  'com.alightcreative.effects.streaks-spin',
  'com.alightcreative.effects.streaks-zoom',
  'com.alightcreative.effects.glowscan',
  'com.alightcreative.effects.bendwarp',
  'com.alightcreative.effects.bumpmap',
  'com.alightcreative.effects.bumpmap2',
  'com.alightcreative.effects.vrplayer',
  'com.alightcreative.effects.stretchsegment',
  'com.alightcreative.effects.360-reorient-sphere',
  'com.alightcreative.fourcolorgradient',
  'com.alightcreative.effects.plus',
  'com.alightcreative.effects.octahedron',
  'com.alightcreative.effects.torus',
  'com.alightcreative.effects.box',
  'com.alightcreative.effects.ellipsoid',
  'com.alightcreative.effects.pyramid',
  'com.alightcreative.effects.heart',
  'com.alightcreative.effects.heart2',
  'com.alightcreative.effects.checkerdissolve',
  'com.alightcreative.effects.checkerdissolve2',
  'com.alightcreative.effects.polar',
  'com.alightcreative.effects.colortune2',
  'com.alightcreative.effects.colortune',
  'com.alightcreative.effects.cube2',
  'com.alightcreative.effects.cube',
  'com.alightcreative.effects.lensblur',
  'com.alightcreative.effects.spinblur',
  'com.alightcreative.effects.lensblur2',
  'com.alightcreative.effects.spinblur2',
  'com.alightcreative.effect.glass',
  'com.alightcreative.effect.glass2',
  'com.alightcreative.effects.fractalwarp',
  'com.alightcreative.effects.fractalwarp2',
  'com.alightcreative.effects.fractalwarp3',
  'com.alightcreative.effects.fractalwarp4',
  'com.alightcreative.effects.zoomblur',
  'com.alightcreative.effects.zoomblur2',
  'com.alightcreative.effects.zoomblur3',
  'com.alightcreative.internal.smoothbevel',
  'com.alightcreative.effects.lumakey3',
  'com.alightcreative.effects.lumakey2',
  'com.alightcreative.effects.lumakey',
  'com.alightcreative.effects.wavewarp2',
  'com.alightcreative.effects.clouds',
  'com.alightcreative.effects.clouds2',
  'com.alightcreative.effects.clouds3',
  'com.alightcreative.effects.noise',
  'com.alightcreative.effects.noise2',
  'com.alightcreative.effects.noise3',
  'com.alightcreative.effects.displacemap',
  'com.alightcreative.effects.displacemap2',
  'com.alightcreative.effects.displacemap3',
  'com.alightcreative.effects.displacemaprad',
  'com.alightcreative.contourgrad',
  'com.alightcreative.effects.curl',
  'com.alightcreative.effects.ridges',
  'com.alightcreative.effects.ridges2',
  'com.alightcreative.gradientmap',
  'com.alightcreative.effects.repeat.grid',
  'com.alightcreative.effects.pinchbulgeinside',
  'com.alightcreative.effects.lensflare',
  'com.alightcreative.effects.repeat.line',
  'com.alightcreative.effects.radialshadow',
  'com.alightcreative.effects.radialshadow2',
  'com.alightcreative.effects.repeat.path',
  'com.alightcreative.effects.ribbon',
  'com.alightcreative.effects.repeat.scatter',
  'com.alightcreative.effects.texttransform',
  'com.alightcreative.effects.timequant',
  'com.alightcreative.effects.turbulence',
  'com.alightcreative.effects.turbulence2',
  'com.alightcreative.effects.turbulentdisplace',
  'com.alightcreative.effects.turbulentdisplace2',
  'com.alightcreative.effects.turbulentdisplace3',
  'com.alightcreative.effects.lightning',
  'com.alightcreative.effects.channelmaphsv',
  'com.alightcreative.effects.textspacing',
  'com.alightcreative.effect.movealongpath',
  'com.alightcreative.effect.movealongpath2',
  'com.alightcreative.effect.movealongpath3',
};

/// AM's recommended ids when Remote Config gives none (JS.cC).
const amRecommendDefault = [
  'tile',
  'motionblur2',
  'oscillate',
  'chromakey',
  'textprogress',
  'wipe',
  'exposure',
  'squeeze',
  'displacemap2',
  'spherize',
  'textspacing',
  'fade',
  'flip2',
  'tilerotate',
  'brightcont2',
  'gaussianblur',
  'satvib',
  'wavewarp2',
  'dblur',
  'pulsate',
];

const _fxPrefix = 'com.alightcreative.effects.';

/// Whether effect [id] is members-only.
bool amIsPremium(String id) => amPremiumEffects.contains(id);

/// The browser's saved lists: recently used (newest first, at most 20, U+001F between, as
/// RecentStrings) and favorites, in files where AM keeps SharedPreferences.
class _Saved {
  static Future<File> _file(String name) async =>
      File('${(await getApplicationSupportDirectory()).path}/$name');

  static Future<List<String>> read(String name) async {
    try {
      final f = await _file(name);
      if (!f.existsSync()) return [];
      final s = await f.readAsString();
      return s.isEmpty ? [] : s.split('\u001f');
    } on Object {
      return [];
    }
  }

  static Future<void> write(String name, List<String> v) async =>
      (await _file(name)).writeAsString(v.join('\u001f'));
}

const _recentFile = 'recently_used_effects',
    _favFile = 'favorite_effects',
    _tagFile = 'recently_used_effect_tags';

/// Records [id] as used: to the front, without duplicates, at most 20 (EBA.n).
Future<void> _used(String id, [String file = _recentFile]) async {
  final r = await _Saved.read(file);
  await _Saved.write(file, [id, ...r.where((x) => x != id)].take(20).toList());
}

/// One effect as the browser shows it.
class _Fx {
  _Fx(this.raw, Set<String> assets)
    : id = raw['id'] as String,
      name = raw['name'] as String,
      desc = raw['desc'] as String? ?? '' {
    // VisualEffectParserKt: thumb/<slug of the English name>.webp, else the `thumb` attribute.
    final slug = name
        .trim()
        .replaceAll(RegExp('[^A-Za-z0-9]'), '-')
        .replaceAll(RegExp('-{2,}'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '')
        .toLowerCase()
        .replaceAll('-', '_');
    String? asset(String p) => assets.contains(p) ? p : null;
    final attr = raw['thumb'] as String?;
    thumb =
        asset('assets/am/thumb/$slug.webp') ??
        (attr == null
            ? null
            : asset('assets/am/${attr.replaceFirst('effects/', '')}'));
    bg = asset('assets/am/thumb/${slug}_bg.webp') ?? thumb;
    tags = amTags(raw);
  }

  final Map<String, dynamic> raw;
  final String id, name, desc;
  late final String? thumb, bg;
  late final List<String> tags;
  bool get premium => amIsPremium(id);
}

/// An effect's tags as AM ends up with them: the `tags` it knows plus the parser's automatic
/// one (VisualEffectParserKt:260-283), then fixTags (VisualEffectKt:1412-1433) drops
/// members-only and raster, adds raster back for effects with shaders and members-only for
/// premium ones.
List<String> amTags(Map<String, dynamic> e) {
  final id = e['id'] as String;
  final shader = e['shader'] == true;
  // shortcut: an external script counts as Property Adjust only for one source string AM
  // keeps obfuscated (GFaU.LrMaFEVjFNkzBP); external scripts get no automatic tag here.
  final auto = id.startsWith('com.alightcreative.effects.repeat.')
      ? 'repeat'
      : shader
      ? 'raster'
      : const {
          'com.alightcreative.effects.drawing.progress',
          'com.alightcreative.effects.drawing.strokecolor',
          'com.alightcreative.effects.drawing.stroketaper',
        }.contains(id)
      ? 'vector'
      : e['script'] == 'js'
      ? 'propAdjust'
      : null;
  final parsed = [
    for (final t in ((e['tags'] as String?) ?? '').split(','))
      if (amEffectTags.containsKey(t.trim())) t.trim(),
  ];
  if (auto != null && !parsed.contains(auto)) parsed.add(auto);
  return [
    for (final t in parsed)
      if (t != 'membersOnly' && t != 'raster') t,
    if (shader) 'raster',
    if (amIsPremium(id)) 'membersOnly',
  ];
}

/// Opens the browser over [context]; [effects] is the catalog, [recommend] the ids
/// [amRecommend] picked for the layer. Pops the chosen effect.
Future<Map<String, dynamic>?> showEffectBrowser(
  BuildContext context,
  List<Map<String, dynamic>> effects, {
  List<String> recommend = const [],
}) async {
  final assets = (await AssetManifest.loadFromAssetBundle(
    rootBundle,
  )).listAssets().toSet();
  if (!context.mounted) return null;
  // Search's allTag counts every effect, internal and deprecated ones too (srch:591-614).
  final used = {for (final e in effects) ...amTags(e)};
  final allTags = [
    for (final t in amEffectTags.keys)
      if (used.contains(t)) t,
  ];
  return Navigator.of(context).push(
    MaterialPageRoute(
      // The editor's theme (system font, as AM's dp text), not the start screen's.
      builder: (_) => Theme(
        data: amTextTheme(ThemeData(brightness: Brightness.dark)),
        child: MediaQuery.withNoTextScaling(
          child: _Browser(
            [
              for (final e in effects)
                if (e['browse'] == true) _Fx(e, assets),
            ]..sort(
              (a, b) => (a.raw['file'] as String? ?? '').compareTo(
                b.raw['file'] ?? '',
              ),
            ),
            recommend,
            allTags,
          ),
        ),
      ),
    ),
  );
}

/// The effects layer [kinds] and its state allow, per RS.aX: from AM's default list, of the
/// layer's effect types, not already on it, by affinity, padded to 6 from the type-filtered
/// ones.
List<String> amRecommend(
  List<Map<String, dynamic>> catalog, {
  required List<String> types,
  required Set<String> onLayer,
  required Set<String> affinity,
}) {
  final want = {for (final id in amRecommendDefault) '$_fxPrefix$id'};
  final typed = [
    for (final e in [
      ...catalog,
    ]..sort((a, b) => (a['file'] as String? ?? '').compareTo(b['file'] ?? '')))
      if (want.contains(e['id']) &&
          e['browse'] == true &&
          types.contains(e['type'] as String? ?? 'shader'))
        e,
  ];
  int score(Map<String, dynamic> e) {
    // VisualEffectKt.affinityFor.
    final list = [
      for (final a in ((e['affinity'] as String?) ?? '').split(','))
        if (a.trim().isNotEmpty) a.trim(),
    ];
    if (list.isEmpty) return 2;
    for (final a in list) {
      if (a.endsWith('!') && !affinity.contains(a.substring(0, a.length - 1))) {
        return 0;
      }
    }
    return list.any((a) => affinity.contains(a.replaceAll('!', ''))) ? 2 : 1;
  }

  final kept = [
    for (final e in typed)
      if (!onLayer.contains(e['id']) && score(e) > 0) e,
  ];
  // A stable sort, by affinity descending.
  final sorted = [for (final (i, e) in kept.indexed) (i, e)]
    ..sort(
      (a, b) =>
          score(b.$2) != score(a.$2) ? score(b.$2) - score(a.$2) : a.$1 - b.$1,
    );
  final out = [for (final (_, e) in sorted) e];
  if (out.length < 6) out.addAll(typed.take(6 - out.length));
  return [for (final e in out.take(6)) e['id'] as String];
}

class _Browser extends StatefulWidget {
  const _Browser(this.effects, this.recommend, this.allTags);
  final List<_Fx> effects;
  final List<String> recommend, allTags;

  @override
  State<_Browser> createState() => _BrowserState();
}

class _BrowserState extends State<_Browser> {
  /// The open category (index into [_shown]), or null on the main page.
  int? _cate;
  bool _search = false, _headerLine = false;

  /// The detail pager's list and start, over everything else.
  (List<_Fx>, int)? _detail;
  String? _searchTag;

  List<String> _recent = [], _favs = [];

  late final Map<String, _Fx> _byId = {for (final e in widget.effects) e.id: e};
  late final _known = {for (final c in _categories) c.$1};

  /// The categories with at least one effect, in order (Db:690-707).
  late final _shown = [
    for (final c in _categories)
      if (widget.effects.any((e) => _inCate(e, c.$1))) c,
  ];

  /// An "id/presetId" entry's effect id (substringBeforeLast("/")).
  static String _base(String r) =>
      r.contains('/') ? r.substring(0, r.lastIndexOf('/')) : r;

  bool _inCate(_Fx e, String cate) => cate.isEmpty
      ? !_known.contains(e.raw['category']) || e.raw['category'] == ''
      : e.raw['category'] == cate;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final r = await _Saved.read(_recentFile), f = await _Saved.read(_favFile);
    if (mounted) {
      setState(() {
        _recent = r;
        _favs = f;
      });
    }
  }

  /// EBA.T: records the effect as used and returns it to the editor.
  void _add(_Fx e) {
    _used(e.id).ignore();
    Navigator.of(context).pop(e.raw);
  }

  // shortcut: favorites keep the order they were added; AM shows its StringSet's hash order.
  void _toggleFav(String id) {
    final next = _favs.contains(id)
        ? _favs.where((x) => x != id).toList()
        : [..._favs, id];
    setState(() => _favs = next);
    _Saved.write(_favFile, next).ignore();
  }

  void _openDetail(List<_Fx> list, int i) =>
      setState(() => _detail = (list, i));

  void _openSearch([String? tag]) => setState(() {
    _search = true;
    _searchTag = tag;
    _detail = null;
  });

  bool _back() {
    if (_detail != null) {
      setState(() => _detail = null);
    } else if (_search) {
      setState(() => _search = false);
    } else if (_cate != null) {
      setState(() {
        _cate = null;
        _headerLine = false;
      });
    } else {
      return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final sub = _cate != null;
    return PopScope(
      canPop: _detail == null && !_search && !sub,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _back();
      },
      child: Scaffold(
        backgroundColor: AmColors.s9,
        body: SafeArea(
          child: Stack(
            children: [
              Column(
                children: [
                  SizedBox(
                    height: 44,
                    child: Stack(
                      children: [
                        Row(
                          children: [
                            _iconButton(
                              sub ? 'ac_ic_back' : 'ic_close_black_24dp',
                              sub ? 'Back' : 'Close',
                              sub ? _back : () => Navigator.of(context).pop(),
                            ),
                            Expanded(
                              child: Text(
                                sub ? _shown[_cate!].$2 : 'Effect Browser',
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  color: AmColors.w1,
                                  fontSize: 17,
                                ),
                              ),
                            ),
                            // The search button is INVISIBLE on a category page, keeping its room.
                            Visibility(
                              visible: !sub,
                              maintainSize: true,
                              maintainAnimation: true,
                              maintainState: true,
                              child: _iconButton(
                                'ic_search_white_24dp',
                                'Search',
                                _openSearch,
                              ),
                            ),
                          ],
                        ),
                        if (_headerLine)
                          const Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            child: ColoredBox(
                              color: _s10,
                              child: SizedBox(height: 0.5),
                            ),
                          ),
                      ],
                    ),
                  ),
                  Expanded(
                    child: sub
                        ? _SubList(
                            key: ValueKey(_cate),
                            effects:
                                [
                                  for (final e in widget.effects)
                                    if (_inCate(e, _shown[_cate!].$1)) e,
                                ]..sort(
                                  (a, b) => a.name.toLowerCase().compareTo(
                                    b.name.toLowerCase(),
                                  ),
                                ),
                            hasPrev: _cate! > 0,
                            hasNext: _cate! < _shown.length - 1,
                            onPrev: () => setState(() => _cate = _cate! - 1),
                            onNext: () => setState(() => _cate = _cate! + 1),
                            onScroll: (y) {
                              if ((y != 0) != _headerLine) {
                                setState(() => _headerLine = y != 0);
                              }
                            },
                            onTap: _openDetail,
                          )
                        : _mainPage(),
                  ),
                ],
              ),
              if (_search)
                Positioned.fill(
                  child: _Search(
                    effects: widget.effects,
                    allTags: widget.allTags,
                    recent: _recent,
                    tag: _searchTag,
                    onBack: () => setState(() => _search = false),
                    onTap: _openDetail,
                  ),
                ),
              if (_detail case (final list, final at))
                Positioned.fill(
                  child: _DetailPager(
                    effects: list,
                    start: at,
                    favs: _favs,
                    onClose: () => setState(() => _detail = null),
                    onAdd: _add,
                    onFav: _toggleFav,
                    onTag: _openSearch,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _mainPage() {
    final recent = [for (final r in _recent) ?_byId[_base(r)]];
    final favs = [for (final r in _favs) ?_byId[_base(r)]];
    final reco = [for (final id in widget.recommend) ?_byId[id]];
    return SingleChildScrollView(
      child: Column(
        children: [
          _RecommendStrip(effects: reco, onTap: (i) => _openDetail(reco, i)),
          if (recent.isNotEmpty || favs.isNotEmpty)
            _RecentFav(
              recent: recent,
              favs: favs,
              onTap: _add,
              onLong: _openDetail,
            ),
          ColoredBox(
            color: _a12,
            child: GridView(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              padding: EdgeInsets.zero,
              // 65 dp items with CB(1 dp) on every side.
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: 2,
                mainAxisExtent: 67,
              ),
              children: [
                for (final (i, c) in _shown.indexed)
                  Padding(
                    padding: const EdgeInsets.all(1),
                    child: _Pressable(
                      onTap: () => setState(() => _cate = i),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          if (c.$3 case final img?)
                            Opacity(
                              opacity: 0.7,
                              child: AmIcon(img, fit: BoxFit.cover),
                            ),
                          const ColoredBox(color: Color(0x7f202332)),
                          Center(
                            child: Text(
                              c.$2,
                              style: const TextStyle(
                                color: AmColors.w1,
                                fontSize: 15,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

Widget _iconButton(String icon, String tip, VoidCallback onTap) => Tooltip(
  message: tip,
  child: Semantics(
    button: true,
    label: tip,
    child: InkResponse(
      onTap: onTap,
      radius: 22,
      child: SizedBox(
        width: 44,
        height: 44,
        child: Center(child: AmIcon(icon, color: AmColors.w1)),
      ),
    ),
  ),
);

/// A tap target with no ripple, as AM's plain item views.
class _Pressable extends StatelessWidget {
  const _Pressable({required this.onTap, required this.child, this.onLong});
  final VoidCallback onTap;
  final VoidCallback? onLong;
  final Widget child;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      onLongPress: onLong,
      child: child,
    ),
  );
}

/// A thumbnail with 5 dp corners and the members badge at its top right (badgeSpacer): AM
/// autoplays animated ones, as Image.asset does.
Widget _thumb(_Fx e, double size, {Color bg = Colors.transparent}) => SizedBox(
  width: size + 6,
  height: size + 8,
  child: Stack(
    clipBehavior: Clip.none,
    children: [
      Positioned(
        left: 0,
        top: 8,
        width: size,
        height: size,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(5),
          child: ColoredBox(
            color: bg,
            child: e.thumb == null
                ? null
                : Image.asset(
                    e.thumb!,
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                  ),
          ),
        ),
      ),
      // shortcut: CatsLoveCut has no membership, so premium effects show the members badge as
      // they do for a member; the lock badge never shows.
      if (e.premium)
        Positioned(
          left: size + 5 - 23,
          top: 8 - 5.0,
          width: 23,
          height: 23,
          child: const AmIcon('ic_members_small'),
        ),
    ],
  ),
);

/// The recommended strip (recommandList): 186 dp on S10, 121 × 153 dp items, with A11 fades at
/// whichever end can still scroll.
class _RecommendStrip extends StatefulWidget {
  const _RecommendStrip({required this.effects, required this.onTap});
  final List<_Fx> effects;
  final ValueChanged<int> onTap;

  @override
  State<_RecommendStrip> createState() => _RecommendStripState();
}

class _RecommendStripState extends State<_RecommendStrip> {
  final _scroll = ScrollController();
  bool _left = false, _right = true;

  void _fades() {
    if (!_scroll.hasClients) return;
    final p = _scroll.position;
    final l = p.pixels > p.minScrollExtent, r = p.pixels < p.maxScrollExtent;
    if (l != _left || r != _right) {
      setState(() {
        _left = l;
        _right = r;
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_fades);
    WidgetsBinding.instance.addPostFrameCallback((_) => _fades());
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  static Widget _fade({required bool flip}) => IgnorePointer(
    child: Container(
      width: 80,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: flip ? Alignment.centerLeft : Alignment.centerRight,
          end: flip ? Alignment.centerRight : Alignment.centerLeft,
          colors: const [Color(0x00141620), Color(0xff141620)],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 186,
    child: Stack(
      children: [
        ColoredBox(
          color: _s10,
          child: ListView(
            controller: _scroll,
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.zero,
            children: [
              for (final (i, e) in widget.effects.indexed)
                // CB(7.5, 7.5, 16.5, 16.5).
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7.5,
                    vertical: 16.5,
                  ),
                  child: _Pressable(
                    onTap: () => widget.onTap(i),
                    child: SizedBox(
                      width: 121,
                      height: 153,
                      child: Column(
                        children: [
                          _thumb(e, 115, bg: AmColors.w1),
                          Expanded(
                            child: Center(
                              child: Text(
                                e.name,
                                maxLines: 2,
                                textAlign: TextAlign.center,
                                overflow: TextOverflow.clip,
                                style: const TextStyle(
                                  color: AmColors.w1,
                                  fontSize: 10,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (_left)
          Positioned(left: 0, top: 0, bottom: 0, child: _fade(flip: false)),
        if (_right)
          Positioned(right: 0, top: 0, bottom: 0, child: _fade(flip: true)),
      ],
    ),
  );
}

/// Recently used, then favorites, as pages of a 2-row grid (recentAndFavPager, 210 dp on S9)
/// with a dot per page. A tap adds at once; a long press opens the detail card.
class _RecentFav extends StatefulWidget {
  const _RecentFav({
    required this.recent,
    required this.favs,
    required this.onTap,
    required this.onLong,
  });
  final List<_Fx> recent, favs;
  final ValueChanged<_Fx> onTap;
  final void Function(List<_Fx>, int) onLong;

  @override
  State<_RecentFav> createState() => _RecentFavState();
}

class _RecentFavState extends State<_RecentFav> {
  int _page = 0;

  @override
  Widget build(BuildContext context) => Container(
    height: 210,
    color: AmColors.s9,
    child: LayoutBuilder(
      builder: (context, box) {
        // Db.jkK: columns of 62 dp items with at least 15 dp between them.
        final width = box.maxWidth - 20;
        final cols = math.max(1, width ~/ (15 / 2 + 62));
        final size = cols * 2;
        final hasRecent = widget.recent.isNotEmpty;
        final pages = (hasRecent ? 1 : 0) + (widget.favs.length / size).ceil();
        List<_Fx> page(int i) {
          if (hasRecent && i == 0) return widget.recent.take(8).toList();
          // Db:194-195, as AM computes it.
          final start = (i == 0 ? 0 : i - 1) * size;
          return widget.favs.sublist(
            math.min(start, widget.favs.length),
            math.min(start + size, widget.favs.length),
          );
        }

        final side = math.max(0.0, ((width - 62 * cols) / cols - 1) / 2);
        return Stack(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              child: PageView.builder(
                itemCount: pages,
                onPageChanged: (p) => setState(() => _page = p),
                itemBuilder: (context, p) {
                  final list = page(p);
                  return Wrap(
                    direction: Axis.vertical,
                    children: [
                      for (final (i, e) in list.indexed)
                        Padding(
                          padding: EdgeInsets.symmetric(horizontal: side),
                          child: _Pressable(
                            onTap: () => widget.onTap(e),
                            onLong: () => widget.onLong(list, i),
                            child: SizedBox(
                              width: 62,
                              height: 82,
                              child: Column(
                                children: [
                                  _thumb(e, 55),
                                  Expanded(
                                    child: Center(
                                      child: Text(
                                        e.name,
                                        maxLines: 2,
                                        textAlign: TextAlign.center,
                                        style: const TextStyle(
                                          color: AmColors.w1,
                                          fontSize: 9,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 5,
              height: 9,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  for (var p = 0; p < pages; p++)
                    SizedBox(
                      width: 12,
                      child: Center(
                        child: AmIcon(
                          hasRecent && p == 0
                              ? (p == _page
                                    ? 'ic_pageindicator_recent_select'
                                    : 'ic_pageindicator_recent')
                              : (p == _page
                                    ? 'ic_pageindicator_favorite_select'
                                    : 'ic_pageindicator_favorite'),
                          height: 9,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    ),
  );
}

/// A category's effects (sub_effect_list_frag): a grid of 88 dp items on S9, with prev and next
/// at the bottom.
class _SubList extends StatelessWidget {
  const _SubList({
    super.key,
    required this.effects,
    required this.hasPrev,
    required this.hasNext,
    required this.onPrev,
    required this.onNext,
    required this.onScroll,
    required this.onTap,
  });
  final List<_Fx> effects;
  final bool hasPrev, hasNext;
  final VoidCallback onPrev, onNext;
  final ValueChanged<double> onScroll;
  final void Function(List<_Fx>, int) onTap;

  static Widget _nav(String icon, String tip, bool on, VoidCallback onTap) =>
      Semantics(
        button: true,
        enabled: on,
        label: tip,
        child: GestureDetector(
          onTap: on ? onTap : null,
          child: SizedBox(
            width: 40,
            height: 50,
            child: Center(
              // selector_nor_w1_pre_p7_act_p7_dis_s3.
              child: AmIcon(
                icon,
                color: on ? AmColors.w1 : const Color(0xff626575),
              ),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: AmColors.s9,
    child: NotificationListener<ScrollNotification>(
      onNotification: (n) {
        onScroll(n.metrics.pixels);
        return false;
      },
      child: LayoutBuilder(
        builder: (context, box) {
          // M.us: columns of 88 dp with at least 15 dp between.
          final w = box.maxWidth - 30;
          final cols = math.max(1, w ~/ (15 + 88));
          final side = ((w - 88 * cols) / cols) / 2;
          return CustomScrollView(
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(15, 10, 15, 0),
                sliver: SliverToBoxAdapter(
                  child: Wrap(
                    children: [
                      for (final (i, e) in effects.indexed)
                        Padding(
                          padding: EdgeInsets.symmetric(horizontal: side),
                          child: _Pressable(
                            onTap: () => onTap(effects, i),
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(
                                minHeight: 109,
                                maxHeight: 135,
                              ),
                              child: SizedBox(
                                width: 88,
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    _thumb(e, 80),
                                    SizedBox(
                                      width: 80,
                                      child: Text(
                                        e.name,
                                        maxLines: 2,
                                        textAlign: TextAlign.center,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          color: AmColors.w1,
                                          fontSize: 10,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              SliverFillRemaining(
                hasScrollBody: false,
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      _nav(
                        'ic_exportpreview_prev',
                        'Previous category',
                        hasPrev,
                        onPrev,
                      ),
                      _nav(
                        'ic_exportpreview_next',
                        'Next category',
                        hasNext,
                        onNext,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    ),
  );
}

/// A tag chip (effect_tag_item): 12 dp W1 on effect_tag_bg (S9, a 0.8 dp A12 outline, 10 dp
/// corners), 23 dp tall. [inField] is the bitmap search puts in its text (eu8.T): W1 round rect
/// with S9 inset 1 dp.
Widget _tagChip(String tag, VoidCallback onTap, {bool inField = false}) =>
    _Pressable(
      onTap: onTap,
      child: Container(
        height: 23,
        padding: const EdgeInsets.symmetric(horizontal: 15),
        decoration: BoxDecoration(
          color: AmColors.s9,
          border: Border.all(
            color: inField ? AmColors.w1 : _a12,
            width: inField ? 1 : 0.8,
          ),
          borderRadius: BorderRadius.circular(inField ? 11.5 : 10),
        ),
        // Centered vertically; as wide as the text.
        child: Center(
          widthFactor: 1,
          child: Text(
            amEffectTags[tag] ?? tag,
            style: const TextStyle(color: AmColors.w1, fontSize: 12),
          ),
        ),
      ),
    );

/// Search (effect_search_frag): suggested tags, tags matching the text, and the effects ranked
/// by tag and text matches.
class _Search extends StatefulWidget {
  const _Search({
    required this.effects,
    required this.allTags,
    required this.recent,
    required this.onBack,
    required this.onTap,
    this.tag,
  });
  final List<_Fx> effects;
  final List<String> recent, allTags;
  final String? tag;
  final VoidCallback onBack;
  final void Function(List<_Fx>, int) onTap;

  @override
  State<_Search> createState() => _SearchState();
}

class _SearchState extends State<_Search> {
  final _edit = TextEditingController();
  late final List<String> _tags = [?widget.tag];
  String _text = '';

  /// Whether the result list shows instead of the suggestions: set by results, cleared only by
  /// the clear icon (pY), as AM leaves an emptied list up.
  bool _showResults = false;
  List<String> _suggested = const [];

  @override
  void initState() {
    super.initState();
    _suggest();
  }

  /// srch:513-556: the tags of recently used effects, then recently tapped tags, their first 2
  /// and their first 1 again; each tag counted, most first, top 5.
  Future<void> _suggest() async {
    final recentTags = await _Saved.read(_tagFile);
    final byId = {for (final e in widget.effects) e.id: e};
    final tokens = [
      for (final r in widget.recent) ...?byId[r]?.tags,
      ...recentTags,
      ...recentTags.take(2),
      ...recentTags.take(1),
    ];
    final all = widget.allTags;
    final counts = {for (final t in all) t: tokens.where((x) => x == t).length};
    final order = {for (final (i, t) in all.indexed) t: i};
    final sorted = [...all]
      ..sort(
        (a, b) => counts[b] != counts[a]
            ? counts[b]! - counts[a]!
            : order[a]! - order[b]!,
      );
    if (mounted) setState(() => _suggested = sorted.take(5).toList());
  }

  /// r4Y: adds a tapped tag and records it as recently used.
  void _addTag(String t, {bool clearText = false}) {
    setState(() {
      _tags.add(t);
      if (clearText) {
        _edit.clear();
        _text = '';
      }
    });
    _used(t, _tagFile).ignore();
  }

  int _m(String s) {
    // kc9: equals 3, prefix 2, contains 1.
    if (_text.isEmpty) return 0;
    final a = s.toLowerCase(), b = _text.toLowerCase();
    return a == b
        ? 3
        : a.startsWith(b)
        ? 2
        : a.contains(b)
        ? 1
        : 0;
  }

  List<_Fx> get _results {
    if (_text.isEmpty) return const [];
    bool hit(_Fx e) {
      final t = _text.toLowerCase();
      return e.name.toLowerCase().contains(t) ||
          e.desc.toLowerCase().contains(t);
    }

    final pool = <_Fx>{
      for (final t in _tags)
        for (final e in widget.effects)
          if (e.tags.contains(t)) e,
    }.toList();
    final found = (pool.isEmpty ? widget.effects : pool).where(hit).toList();
    int score(_Fx e) =>
        7 * _tags.where(e.tags.contains).length +
        3 * _m(e.name) +
        2 * _m(e.name) +
        _m(e.desc);
    final ranked = [for (final (i, e) in found.indexed) (i, e)]
      ..sort(
        (a, b) => score(b.$2) != score(a.$2)
            ? score(b.$2) - score(a.$2)
            : a.$1 - b.$1,
      );
    return [for (final (_, e) in ranked) e];
  }

  @override
  void dispose() {
    _edit.dispose();
    super.dispose();
  }

  /// The text with every occurrence of the search text in Y1.
  TextSpan _lit(String s, double size, Color color, {bool first = false}) {
    final t = _text.toLowerCase();
    final style = TextStyle(color: color, fontSize: size);
    if (t.isEmpty) return TextSpan(text: s, style: style);
    final out = <TextSpan>[];
    var i = 0;
    final low = s.toLowerCase();
    while (true) {
      final j = low.indexOf(t, i);
      if (j < 0) break;
      out
        ..add(TextSpan(text: s.substring(i, j)))
        ..add(
          TextSpan(
            text: s.substring(j, j + t.length),
            style: const TextStyle(color: AmColors.y1),
          ),
        );
      i = j + t.length;
      if (first) break;
    }
    out.add(TextSpan(text: s.substring(i)));
    return TextSpan(style: style, children: out);
  }

  @override
  Widget build(BuildContext context) {
    final matching = _text.isEmpty
        ? const <String>[]
        : ([
            for (final t in widget.allTags)
              if ((amEffectTags[t] ?? t).toLowerCase().contains(
                _text.toLowerCase(),
              ))
                t,
          ]..sort(
            (a, b) => amEffectTags[a]!
                .toLowerCase()
                .indexOf(_text.toLowerCase())
                .compareTo(
                  amEffectTags[b]!.toLowerCase().indexOf(_text.toLowerCase()),
                ),
          ));
    final results = _results;
    if (results.isNotEmpty) _showResults = true;
    final showResults = _showResults;
    // sp sizes follow the phone's font scale; dp ones do not.
    final sp = MediaQuery.textScalerOf(context);
    return Material(
      color: _s8,
      child: Column(
        children: [
          SizedBox(
            height: 44,
            child: Row(
              children: [
                _iconButton('ac_ic_back', 'Back', widget.onBack),
                Expanded(
                  child: Container(
                    // 44 dp header less 4 dp above and below.
                    height: 36,
                    margin: const EdgeInsets.symmetric(horizontal: 10),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    decoration: BoxDecoration(
                      color: _s6,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(
                      children: [
                        const AmIcon('ic_effectbrowser_search', width: 20),
                        const SizedBox(width: 5),
                        // shortcut: AM puts chosen tags in the text as image spans; here they
                        // are chips before the field, removed with a tap.
                        for (final t in _tags)
                          Padding(
                            padding: const EdgeInsets.only(right: 3),
                            child: _tagChip(
                              t,
                              () => setState(() => _tags.remove(t)),
                              inField: true,
                            ),
                          ),
                        Expanded(
                          child: TextField(
                            controller: _edit,
                            autofocus: true,
                            maxLines: 1,
                            cursorColor: AmColors.w1,
                            style: const TextStyle(
                              color: AmColors.w1,
                              fontSize: 15,
                            ),
                            decoration: const InputDecoration(
                              isDense: true,
                              border: InputBorder.none,
                            ),
                            onChanged: (s) => setState(() => _text = s.trim()),
                          ),
                        ),
                        const SizedBox(width: 5),
                        _Pressable(
                          onTap: () => setState(() {
                            _edit.clear();
                            _text = '';
                            _tags.clear();
                            _showResults = false;
                          }),
                          child: Semantics(
                            label: 'Clear search',
                            child: AmIcon(
                              'ic_effectbrowser_search_delete',
                              width: 20,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (matching.isNotEmpty)
            Container(
              height: 24,
              margin: const EdgeInsets.only(top: 10, left: 10),
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  for (final t in matching)
                    Padding(
                      padding: const EdgeInsets.only(right: 10),
                      child: _tagChip(t, () => _addTag(t, clearText: true)),
                    ),
                ],
              ),
            ),
          Expanded(
            child: showResults
                ? ListView(
                    padding: const EdgeInsets.only(top: 5),
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    children: [
                      for (final (i, e) in results.indexed)
                        _Pressable(
                          onTap: () {
                            FocusScope.of(context).unfocus();
                            widget.onTap(results, i);
                          },
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(15, 0, 15, 5),
                            child: SizedBox(
                              height: 88,
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  _thumb(e, 80),
                                  const SizedBox(width: 2),
                                  Expanded(
                                    child: Padding(
                                      padding: const EdgeInsets.only(top: 8),
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text.rich(
                                            _lit(
                                              e.name,
                                              sp.scale(17),
                                              AmColors.w1,
                                              first: true,
                                            ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                          const SizedBox(height: 3),
                                          Expanded(
                                            child: Text.rich(
                                              _lit(e.desc, 11, AmColors.w1),
                                              maxLines: 3,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                    ],
                  )
                : Align(
                    alignment: Alignment.topCenter,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 20),
                      // CB(0, 0, 10, 10) around each chip, each its own width.
                      child: Column(
                        children: [
                          for (final t in _suggested)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 10),
                              child: _tagChip(t, () => _addTag(t)),
                            ),
                        ],
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

/// The detail pager (effect_detail_pager_frag) over the browser: one card per effect of the
/// list it came from, the first sliding up over a 30% black.
class _DetailPager extends StatefulWidget {
  const _DetailPager({
    required this.effects,
    required this.start,
    required this.favs,
    required this.onClose,
    required this.onAdd,
    required this.onFav,
    required this.onTag,
  });
  final List<_Fx> effects;
  final int start;
  final List<String> favs;
  final VoidCallback onClose;
  final ValueChanged<_Fx> onAdd;
  final ValueChanged<String> onFav, onTag;

  @override
  State<_DetailPager> createState() => _DetailPagerState();
}

class _DetailPagerState extends State<_DetailPager>
    with SingleTickerProviderStateMixin {
  late final _page = PageController(initialPage: widget.start);
  late final _anim = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 200),
  )..forward();

  @override
  void dispose() {
    _page.dispose();
    _anim.dispose();
    super.dispose();
  }

  void _close() => _anim.reverse().whenComplete(() {
    if (mounted) widget.onClose();
  });

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _anim,
    builder: (context, _) => Stack(
      children: [
        // bgView, Bl1_a30; taps on it reach each card's own close below.
        Positioned.fill(
          child: ColoredBox(color: Color.fromRGBO(0, 0, 0, 0.3 * _anim.value)),
        ),
        PageView(
          controller: _page,
          children: [
            for (final (i, e) in widget.effects.indexed)
              _Card(
                effect: e,
                slide: i == widget.start ? 1 - _anim.value : 0,
                favs: widget.favs,
                onClose: _close,
                onAdd: widget.onAdd,
                onFav: widget.onFav,
                onTag: widget.onTag,
              ),
          ],
        ),
      ],
    ),
  );
}

/// One effect's card (effect_detail_frag): its image fading into S8, name, description and
/// tags, then "Standard Settings" to add it, with a favorite star.
// shortcut: preset rows (only Wave Warp has presets) and the Guide link (it opens a web page,
// which needs a URL launcher CatsLoveCut lacks) are left out.
class _Card extends StatelessWidget {
  const _Card({
    required this.effect,
    required this.slide,
    required this.favs,
    required this.onClose,
    required this.onAdd,
    required this.onFav,
    required this.onTag,
  });
  final _Fx effect;

  /// How far down the card still is, 1 to 0, as its height fraction.
  final double slide;
  final List<String> favs;
  final VoidCallback onClose;
  final ValueChanged<_Fx> onAdd;
  final ValueChanged<String> onFav, onTag;

  @override
  Widget build(BuildContext context) {
    final e = effect;
    final size = MediaQuery.sizeOf(context);
    final fav = favs.contains(e.id);
    final tags = [...e.tags]
      ..sort(
        (a, b) => amEffectTags[a]!.toLowerCase().compareTo(
          amEffectTags[b]!.toLowerCase(),
        ),
      );
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onClose,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: FractionalTranslation(
          translation: Offset(0, slide),
          child: ConstrainedBox(
            // A phone's width at most, so a desk window does not blow the card up.
            constraints: BoxConstraints(
              maxHeight: size.height * 0.8,
              maxWidth: 480,
            ),
            child: GestureDetector(
              onTap: () {},
              child: Container(
                padding: const EdgeInsets.fromLTRB(1, 1, 1, 0),
                decoration: const BoxDecoration(
                  color: _a12,
                  borderRadius: BorderRadius.vertical(top: Radius.circular(8)),
                ),
                child: ClipRRect(
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(10),
                  ),
                  child: SingleChildScrollView(
                    child: LayoutBuilder(
                      builder: (context, box) {
                        final w = box.maxWidth;
                        // OW: the image is 1:1; the add rows sit below a 4:3 ratio view and at
                        // the bottom; the text holder is bottom-aligned above them, at most 75%
                        // of the screen width tall.
                        const rows = 1;
                        final height = math.max(w, w * 0.75 + rows * 70.5);
                        return SizedBox(
                          height: height,
                          child: Stack(
                            children: [
                              Positioned(
                                left: 0,
                                top: 0,
                                width: w,
                                height: w,
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    if (e.bg != null)
                                      Image.asset(e.bg!, fit: BoxFit.cover),
                                    // VqB: S8 at 70% at the top to opaque S8 at the bottom.
                                    const DecoratedBox(
                                      decoration: BoxDecoration(
                                        gradient: LinearGradient(
                                          begin: Alignment.topCenter,
                                          end: Alignment.bottomCenter,
                                          colors: [Color(0xb2292d40), _s8],
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Positioned(
                                left: 0,
                                right: 0,
                                top: 0,
                                bottom: rows * 70.5,
                                child: Align(
                                  alignment: Alignment.bottomCenter,
                                  child: ConstrainedBox(
                                    constraints: BoxConstraints(
                                      maxHeight: size.width * 0.75,
                                    ),
                                    child: Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        15,
                                        50,
                                        15,
                                        15,
                                      ),
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text.rich(
                                            TextSpan(
                                              text: e.name,
                                              children: [
                                                if (e.premium)
                                                  const WidgetSpan(
                                                    alignment:
                                                        PlaceholderAlignment
                                                            .middle,
                                                    child: Padding(
                                                      padding: EdgeInsets.only(
                                                        left: 2,
                                                      ),
                                                      child: AmIcon(
                                                        'ic_members_small',
                                                      ),
                                                    ),
                                                  ),
                                              ],
                                            ),
                                            style: const TextStyle(
                                              color: AmColors.w1,
                                              fontSize: 20,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                          Flexible(
                                            child: Text(
                                              e.desc,
                                              maxLines: 10,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(
                                                color: AmColors.w1,
                                                fontSize: 16,
                                              ),
                                            ),
                                          ),
                                          SizedBox(
                                            height: 31,
                                            child: ListView(
                                              scrollDirection: Axis.horizontal,
                                              children: [
                                                for (final t in tags)
                                                  // CB(0, 8, 4, 4).
                                                  Padding(
                                                    padding:
                                                        const EdgeInsets.fromLTRB(
                                                          0,
                                                          4,
                                                          8,
                                                          4,
                                                        ),
                                                    child: _tagChip(
                                                      t,
                                                      () => onTag(t),
                                                    ),
                                                  ),
                                              ],
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                              Positioned(
                                left: 0,
                                right: 0,
                                bottom: 0,
                                child: _addRow(e, fav),
                              ),
                              Positioned(
                                left: 0,
                                top: 0,
                                child: _iconButton(
                                  'ac_ic_cancel',
                                  'Close',
                                  onClose,
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// add_effect_item: 70.5 dp, S6, the add icon, "Standard Settings", a divider and the star.
  Widget _addRow(_Fx e, bool fav) => Container(
    height: 70.5,
    color: _s6,
    child: Stack(
      children: [
        const Positioned(
          left: 0,
          right: 0,
          top: 0,
          child: ColoredBox(color: _a12, child: SizedBox(height: 0.5)),
        ),
        Row(
          children: [
            Expanded(
              child: _Pressable(
                onTap: () => onAdd(e),
                child: const Row(
                  children: [
                    SizedBox(width: 15),
                    AmIcon('ic_ac_add_mini', width: 18, height: 18),
                    SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Standard Settings',
                        style: TextStyle(
                          color: AmColors.w1,
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    SizedBox(width: 10),
                  ],
                ),
              ),
            ),
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: ColoredBox(
                color: _s10,
                child: SizedBox(width: 1, height: 70.5 - 24),
              ),
            ),
            Semantics(
              button: true,
              label: fav ? 'Remove from favorites' : 'Add to favorites',
              child: GestureDetector(
                onTap: () => onFav(e.id),
                child: SizedBox(
                  width: 56,
                  height: 56,
                  child: Center(
                    child: AmIcon(
                      fav ? 'ic_favorite_select' : 'ic_effect_favorite_add',
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    ),
  );
}
