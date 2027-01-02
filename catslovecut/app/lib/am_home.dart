// AM's home screen (MainActivity in 5.0.273), the parts that work without AM's servers.
// Sizes, colors and strings follow re/notes/home-spec.md; section numbers below point there.
import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';

import 'am_color_picker.dart' show AmPref, defaultLayerDuration;
import 'am_ui.dart';
import 'clc_theme.dart';
import 'core/am_core.dart';
import 'core/am_render.dart' show Viewer;
import 'core/project_source.dart';
import 'video_tool_page.dart';
import 'core/project_store.dart';
import 'media_import.dart';
import 'editor_page.dart';
import 'new_project.dart';
import 'template_editor_page.dart';
import 'motive_settings.dart';

typedef Inspector = Future<Inspection> Function(Uint8List bytes);
typedef Thumbnailer =
    Future<ui.Image> Function(Uint8List bytes, String? mediaDir);

/// Space Grotesk styles derived from AM's type scale; every caller passes its palette colour
/// so the same layout reads correctly on both neon themes.
TextStyle _sg(
  double size,
  FontWeight weight,
  double line, {
  required Color color,
  double letterSpacing = 0,
}) => TextStyle(
  fontFamily: 'SpaceGrotesk',
  fontSize: size,
  fontWeight: weight,
  height: line / size,
  letterSpacing: letterSpacing,
  color: color,
);

const _b = FontWeight.w700, _m = FontWeight.w500, _r = FontWeight.w400;

// 2.4: projectSortOrder; Date (newest first) unless Name was picked.
final _sortByName = AmPref('project_sort_name', false);

/// A stored project as the list shows it.
class _Entry {
  _Entry(this.project);
  StoredProject project;
  Uint8List bytes = Uint8List(0);

  /// Null while it is read, or when it cannot be read ([error] says why).
  Inspection? inspection;
  String? error;
  ui.Image? thumbnail;
  final key = GlobalKey();

  bool get isElement => inspection?.scene.type?.toLowerCase() == 'element';

  /// The sub tab AM lists it under (KS:71-87): an import's original is a template.
  _Kind get kind => isElement
      ? _Kind.element
      : (inspection?.scene.templateLink ?? '').isNotEmpty
      ? _Kind.template
      : _Kind.project;

  /// The title as AM shows it; "(No Title)" when blank (2.6).
  String get title {
    final t = inspection?.scene.title ?? '';
    return t.trim().isEmpty ? '(No Title)' : t;
  }
}

/// Home holds AM's Projects tab; Tools is Motive's own.
enum _Tab { home, tools }

/// The Projects tab's sub tabs in AM's order (2.3), with their list titles.
enum _Kind {
  project('Projects', 'Your projects'),
  template('Templates', 'Your templates'),
  element('Elements', 'Your elements');

  const _Kind(this.chip, this.title);
  final String chip, title;
}

class ProjectsPage extends StatefulWidget {
  const ProjectsPage({
    super.key,
    required this.source,
    required this.inspector,
    required this.store,
    this.opener = openEditor,
    this.thumbnailer,
    this.mediaPicker = pickMedia,
    this.updates,
  });

  final ProjectSource source;
  final Inspector inspector;
  final Future<ProjectStore> store;
  final EditorOpener opener;
  final Thumbnailer? thumbnailer;

  /// Compress Video's picker.
  final MediaPicker mediaPicker;

  /// Asks at launch for a newer release, to offer it; null asks nothing.
  final Future<Release?> Function()? updates;

  @override
  State<ProjectsPage> createState() => _ProjectsPageState();
}

class _ProjectsPageState extends State<ProjectsPage> {
  /// Null until the stored projects are listed.
  List<_Entry>? _entries;
  String? _busy, _failure;

  /// Bytes received and the size (null if unknown) of the link being downloaded.
  (int, int?)? _download;
  DateTime _downloadShown = DateTime(0);

  // Saves run one after another, so an older one never lands last.
  Future<void> _writes = Future.value();

  // AM starts on Projects (1.6, Il()).
  var _tab = _Tab.home;
  final _pager = PageController();

  /// A chip tap's slide is running; the pages it passes must not light their chips.
  bool _sliding = false;
  var _page = 0; // an index into _Kind
  final _selected = <_Entry>{};
  _Entry? _menuFor;
  var _sortOpen = false;
  var _drawerOpen = false;
  final _scaffold = GlobalKey<ScaffoldState>();
  final _tabBox = GlobalKey();

  bool get _selecting => _selected.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _sortByName.ready.then((_) => mounted ? setState(() {}) : null);
    _list();
    widget.updates?.call().then(_offerUpdate).ignore();
  }

  Future<void> _offerUpdate(Release? r) async {
    // Not over a project opened meanwhile; the next launch asks again.
    if (r == null || !mounted || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    if (!await _confirm(
      tr('Update available'),
      '${tr('New version')}: ${r.tag}\n${tr('This version')}: $appVersion',
      'OPEN GITHUB',
      cancel: 'LATER',
    )) {
      return;
    }
    try {
      await openUrl(r.url);
    } catch (e) {
      _fail('Could not open ${r.url}: $e');
    }
  }

  @override
  void dispose() {
    for (final e in _entries ?? const <_Entry>[]) {
      e.thumbnail?.dispose();
    }
    _pager.dispose();
    super.dispose();
  }

  Future<void> _list() async {
    try {
      final all = await (await widget.store).list();
      final entries = [for (final p in all) _Entry(p)];
      // Details of every card first, then the kept pictures, then the ones that need a render:
      // no card waits for another card's render.
      await Future.wait(entries.map(_inspect));
      if (!mounted) return;
      setState(() => _entries = entries);
      await Future.wait(entries.map((e) => _thumb(e, render: false)));
      for (final e in entries) {
        if (e.thumbnail == null) await _thumb(e);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _entries = [];
          _failure = 'Could not list your projects: $e';
        });
      }
    }
  }

  Future<void> _inspect(_Entry e) async {
    try {
      e.bytes = await (await widget.store).read(e.project);
      e.inspection = await widget.inspector(e.bytes);
      e.error = null;
    } catch (err) {
      e.inspection = null;
      e.error = 'Cannot read this project: $err';
    }
  }

  /// Reads [e]'s file again and redraws its card.
  Future<void> _read(_Entry e) async {
    await _inspect(e);
    if (!mounted) return;
    setState(() {});
    await _thumb(e);
  }

  /// Shows [e]'s kept picture; without one, and with [render], draws it and keeps it.
  Future<void> _thumb(_Entry e, {bool render = true}) async {
    final draw = widget.thumbnailer;
    if (draw == null || e.inspection == null) return;
    try {
      final store = await widget.store;
      final kept = await store.thumbnail(e.project);
      if (kept == null && !render) return;
      // Jangan buka viewer native untuk thumbnail saat editor sedang dibuka (race/crash di Android).
      if (kept == null && _opening) return;
      final image = kept == null
          ? await draw(e.bytes, e.project.mediaDir)
          : (await (await ui.instantiateImageCodec(kept)).getNextFrame()).image;
      if (kept == null) {
        // Not awaited: the card does not wait for the file.
        image
            .toByteData(format: ui.ImageByteFormat.png)
            .then((png) {
              if (png != null) {
                return store.keepThumbnail(e.project, png.buffer.asUint8List());
              }
            })
            .catchError((Object _) {});
      }
      if (!mounted) return image.dispose();
      setState(() {
        e.thumbnail?.dispose();
        e.thumbnail = image;
      });
    } catch (_) {} // A thumbnail that fails to draw leaves the plain square.
  }

  /// Takes the stores' modification times again, so the list order follows the files (2.14).
  Future<void> _restamp() async {
    final fresh = {for (final p in await (await widget.store).list()) p.id: p};
    for (final e in _entries ?? const <_Entry>[]) {
      e.project = fresh[e.project.id] ?? e.project;
    }
  }

  /// The Import card: a link to an XML export or project package, or a file on the phone.
  Future<void> _open() async {
    final choice = await showDialog<String>(
      context: context,
      builder: (_) => const _ImportDialog(),
    );
    if (choice == null || !mounted) return;
    if (choice == _ImportDialog.file) {
      return _landTemplates(
        await _import(widget.source.pick, asTemplate: true),
      );
    }
    setState(() {
      _busy = 'Downloadingâ€¦';
      _failure = null;
      _download = (0, null);
    });
    final added = await _import(
      () => widget.source.link(
        choice,
        onProgress: (got, total) {
          _download = (got, total);
          // A frame's worth of updates is enough for the bar.
          final now = DateTime.now();
          if (got != total &&
              now.difference(_downloadShown).inMilliseconds < 50) {
            return;
          }
          _downloadShown = now;
          if (mounted) setState(() {});
        },
      ),
      asTemplate: true,
    );
    await _landTemplates(added);
  }

  /// AM after an import (MA:4070-4090): one template opens in the template editor; more stay
  /// under Your Templates.
  Future<void> _landTemplates(List<_Entry> added) async {
    if (added.isEmpty || !mounted) return;
    // Exit from the template editor comes back to the template.
    _showKind(_Kind.template);
    if (added.length == 1) await _openTemplate(added.single);
  }

  void _showKind(_Kind k) {
    _showTab(_Tab.home);
    _page = k.index;
    // The pager may only be built in the next frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_pager.hasClients) _pager.jumpToPage(k.index);
    });
  }

  /// Opening a template (MA.XMy, bi6): its pictures and videos can be swapped in AM's template
  /// editor first, on a copy without the templateLink. Only Continue to Timeline keeps that
  /// copy, under Projects; Exit drops it. A template with no media goes straight to the
  /// timeline, as in AM.
  Future<void> _openTemplate(_Entry e) async {
    if (_opening) return;
    _opening = true;
    final copy = setSceneAttr(e.bytes, 'templateLink', null);
    Viewer? viewer;
    var media = false;
    try {
      viewer = await _openViewer(e, copy);
      media = mediaSlots(await viewer.layers(0)).isNotEmpty;
    } catch (err) {
      viewer?.close();
      _opening = false;
      return _fail('Could not open ${e.title}: $err');
    }
    _opening = false;
    if (!mounted || !media) {
      viewer.close();
      if (mounted) await _keepFromTemplate(e, copy, const {});
      return;
    }
    final result = await Navigator.of(context).push<TemplateResult>(
      MaterialPageRoute(
        builder: (_) =>
            TemplateEditorPage(viewer: viewer!, mediaDir: e.project.mediaDir),
      ),
    );
    if (result != null && mounted) {
      await _keepFromTemplate(e, result.xml, result.files);
    }
  }

  /// Continue to Timeline: [xml] becomes a project with the template's media and the [files]
  /// picked in the template editor, and opens in the editor.
  Future<void> _keepFromTemplate(
    _Entry template,
    Uint8List xml,
    Map<String, String> files,
  ) async {
    final _Entry added;
    try {
      final store = await widget.store;
      final p = await store.duplicate(template.project, xml);
      for (final f in files.entries) {
        final to = File('${p.mediaDir}/${f.key}');
        await to.parent.create(recursive: true);
        // Moved, not copied: the cache and the projects share a file system on a phone.
        try {
          await File(f.value).rename(to.path);
        } on FileSystemException {
          await File(f.value).copy(to.path);
          await File(f.value).delete();
        }
      }
      added = _Entry(p)..bytes = xml;
      await _inspect(added);
    } catch (err) {
      return _fail('Could not keep the project: $err');
    }
    if (!mounted) return;
    setState(() => _entries = [added, ...?_entries]);
    _thumb(added);
    _showKind(_Kind.project);
    await _edit(added);
  }

  /// AM's create-project sheet: an empty project, opened in the editor at once as AM does.
  Future<void> _create() async {
    final taken = {for (final e in _entries ?? const <_Entry>[]) e.title};
    final added = await _import(
      () => showNewProjectSheet(context, taken: taken),
      thumb: false,
    );
    if (added.isNotEmpty && mounted) await _edit(added.single);
  }

  /// Keeps the projects [pick] gives as new stored projects; none if cancelled or unreadable.
  /// With [asTemplate], AM's import: each is kept under Your Templates with a templateLink.
  Future<List<_Entry>> _import(
    Future<PickedProject?> Function() pick, {
    bool asTemplate = false,
    bool thumb = true,
  }) async {
    try {
      final picked = await pick();
      setState(() => _download = null);
      if (picked == null) return const []; // Cancelled: keep what was shown.
      setState(() {
        _busy = 'Reading ${picked.name}â€¦';
        _failure = null;
      });
      // Refuses what AM could not read.
      for (final x in [picked.bytes, ...picked.more]) {
        await widget.inspector(x);
      }
      final store = await widget.store;
      final link = picked.name.toLowerCase().endsWith('.xml')
          ? 'xml:${picked.name}'
          : 'package:${picked.name}';
      final original = asTemplate
          ? setSceneAttr(picked.bytes, 'templateLink', link)
          : picked.bytes;
      final first = await store.add(
        PickedProject(picked.name, original, mediaDir: picked.mediaDir),
      );
      final added = [_Entry(first)..bytes = original];
      // A package's other projects, each with its own copy of the package's media.
      for (final x in picked.more) {
        final xOriginal = asTemplate
            ? setSceneAttr(x, 'templateLink', link)
            : x;
        added.add(
          _Entry(await store.duplicate(first, xOriginal))..bytes = xOriginal,
        );
      }
      for (final e in added) {
        await _inspect(e);
      }
      if (!mounted) return const [];
      setState(() {
        _busy = null;
        _entries = [...added.reversed, ...?_entries];
      });
      if (thumb) added.forEach(_thumb);
      return added;
    } on InspectFailure catch (e) {
      _fail('Not a readable Alight Motion XML export: $e');
    } on LinkFailure catch (e) {
      _fail(e.message);
    } on ProjectTooLarge catch (e) {
      _fail(e.toString());
    } catch (e) {
      _fail('Could not open the file: $e');
    } finally {
      if (mounted && _download != null) setState(() => _download = null);
    }
    return const [];
  }

  void _fail(String message) {
    logError('Home: $message');
    if (mounted) {
      setState(() {
        _busy = null;
        _failure = message;
      });
    }
  }

  bool _opening = false;

  /// Opens [bytes], [e]'s XML. Taps do nothing meanwhile, so a slow open shows the busy card.
  Future<Viewer> _openViewer(_Entry e, Uint8List bytes) async {
    final slow = Timer(const Duration(milliseconds: 300), () {
      if (mounted) setState(() => _busy = 'Opening ${e.title}â€¦');
    });
    try {
      return await widget.opener(bytes, e.project.mediaDir);
    } finally {
      if (!slow.isActive && mounted) setState(() => _busy = null);
      slow.cancel();
    }
  }

  Future<void> _edit(_Entry e, {bool export = false}) async {
    if (_opening) return; // A second tap while the first project loads.
    _opening = true;
    final store = await widget.store;
    // AM loads the project before its editor slides in; on failure the editor opens it again
    // and shows why.
    Viewer? viewer;
    try {
      viewer = await _openViewer(e, e.bytes);
    } catch (_) {}
    _opening = false;
    if (!mounted) {
      viewer?.close();
      return;
    }
    await Navigator.of(context).push(
      reshapeRoute<void>(
        (_) => EditorPage(
          viewer: viewer,
          name: '${e.title}.xml',
          bytes: e.bytes,
          mediaDir: e.project.mediaDir,
          opener: widget.opener,
          startWithExport: export,
          onChanged: (xml) =>
              _writes = _writes.then((_) => store.write(e.project, xml)),
        ),
      ),
    );
    await _writes.catchError(
      (Object err) => _fail('Could not keep edits: $err'),
    );
    if (!mounted) return;
    // Only a written file moves up the list, as in AM: its time is the file's.
    await _restamp();
    await _read(e);
  }

  // ---- Selection, row menu and their actions (2.9 to 2.12)

  void _toggle(_Entry e) => setState(() {
    _menuFor = null;
    if (!_selected.remove(e)) _selected.add(e);
  });

  void _clearSelection() => setState(_selected.clear);

  List<_Entry> _targets() => _selected.isEmpty
      ? [?_menuFor]
      : [
          for (final e in _entries ?? const <_Entry>[])
            if (_selected.contains(e)) e,
        ];

  /// AM's message under the dialog title: the titles, at most 15 with "â€¦" in the middle.
  static String _titles(List<_Entry> es) {
    final t = [for (final e in es) e.title];
    if (t.length <= 15) return t.join('\n');
    return [...t.take(7), 'â€¦', ...t.skip(t.length - 7)].join('\n');
  }

  static String _count(String verb, List<_Entry> es) {
    final kinds = es.map((e) => e.kind).toSet();
    final noun = kinds.length == 1 && kinds.single != _Kind.project
        ? kinds.single.name
        : 'project';
    return '$verb ${es.length} $noun${es.length == 1 ? '' : 's'}';
  }

  Future<bool> _confirm(
    String title,
    String message,
    String action, {
    String cancel = 'CANCEL',
  }) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) {
          final c = ctx.clc;
          return AlertDialog(
            backgroundColor: c.surfaceRaised,
            surfaceTintColor: Colors.transparent,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
              side: BorderSide(color: c.borderStrong),
            ),
            title: Text(
              title,
              style: TextStyle(
                fontFamily: 'SpaceGrotesk',
                fontSize: 19,
                fontWeight: FontWeight.w700,
                color: c.ink,
              ),
            ),
            content: Text(
              message,
              style: TextStyle(
                fontFamily: 'SpaceGrotesk',
                fontSize: 14.5,
                height: 1.45,
                color: c.muted,
              ),
            ),
            actions: [
              for (final (label, value) in [(cancel, false), (action, true)])
                TextButton(
                  onPressed: () => Navigator.of(ctx).pop(value),
                  style: TextButton.styleFrom(
                    foregroundColor: value ? c.acid : c.muted,
                    textStyle: const TextStyle(
                      fontFamily: 'SpaceGrotesk',
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.4,
                    ),
                  ),
                  child: Text(tr(label)),
                ),
            ],
          );
        },
      ) ==
      true;

  Future<void> _deleteSelected() async {
    final es = _targets();
    setState(() => _menuFor = null);
    if (es.isEmpty ||
        !await _confirm(_count('Delete', es), _titles(es), 'DELETE')) {
      return;
    }
    final store = await widget.store;
    try {
      for (final e in es) {
        await store.delete(e.project);
      }
    } catch (err) {
      _fail('Could not delete: $err');
    }
    if (!mounted) return;
    setState(() {
      for (final e in es) {
        e.thumbnail?.dispose();
      }
      _entries = _entries?.where((x) => !es.contains(x)).toList();
      _selected.clear();
    });
  }

  /// AM's Duplicate: "<title> Copy", or the first free "<title> Copy N" (2.10.1).
  /// Motive's version history (not in AM): the copies the store kept while [e] was edited;
  /// picking one puts it back, after keeping the project as it is now.
  Future<void> _versionHistory(_Entry e) async {
    setState(() => _menuFor = null);
    final store = await widget.store;
    final List<DateTime> versions;
    try {
      versions = await store.versions(e.project);
    } catch (err) {
      _fail('Could not read the history: $err');
      return;
    }
    if (!mounted) return;
    final pick = await showDialog<DateTime>(
      context: context,
      builder: (ctx) {
        final c = ctx.clc;
        return AlertDialog(
          backgroundColor: c.surfaceRaised,
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(color: c.borderStrong),
          ),
          title: Text(
            tr('Version History'),
            style: TextStyle(
              fontFamily: 'SpaceGrotesk',
              fontSize: 19,
              fontWeight: FontWeight.w700,
              color: c.ink,
            ),
          ),
          content: versions.isEmpty
              ? Text(
                  'No earlier versions yet. While you edit, CatsLoveCut keeps one '
                  'every ${versionEvery.inMinutes} minutes, up to $versionsKept.',
                  style: TextStyle(
                    fontFamily: 'SpaceGrotesk',
                    fontSize: 14.5,
                    height: 1.45,
                    color: c.muted,
                  ),
                )
              : SizedBox(
                  width: double.maxFinite,
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final v in versions)
                        ListTile(
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          title: Text(
                            versionLabel(v, DateTime.now()),
                            style: TextStyle(
                              fontFamily: 'SpaceGrotesk',
                              fontSize: 14.5,
                              fontWeight: FontWeight.w600,
                              color: c.ink,
                            ),
                          ),
                          trailing: Icon(
                            Icons.restore_rounded,
                            size: 19,
                            color: c.acid,
                          ),
                          onTap: () => Navigator.of(ctx).pop(v),
                        ),
                    ],
                  ),
                ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              style: TextButton.styleFrom(
                foregroundColor: c.acid,
                textStyle: const TextStyle(
                  fontFamily: 'SpaceGrotesk',
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.4,
                ),
              ),
              child: Text(tr('CLOSE')),
            ),
          ],
        );
      },
    );
    if (pick == null ||
        !mounted ||
        !await _confirm(
          tr('Restore this version?'),
          tr(
            'The project as it is now stays in the history, so you can go back.',
          ),
          'RESTORE',
        )) {
      return;
    }
    try {
      await store.restore(e.project, pick);
      e.project = StoredProject(e.project.id, mediaDir: e.project.mediaDir);
      e.thumbnail = null;
      await _read(e);
    } catch (err) {
      _fail('Could not restore: $err');
    }
  }

  Future<void> _duplicateSelected() async {
    final es = _targets();
    setState(() => _menuFor = null);
    if (es.isEmpty ||
        !await _confirm(_count('Duplicate', es), _titles(es), 'DUPLICATE')) {
      return;
    }
    final store = await widget.store;
    final taken = {for (final e in _entries ?? const <_Entry>[]) e.title};
    try {
      for (final e in es) {
        final name = duplicateTitle(e.title, taken);
        taken.add(name);
        final xml = retitle(e.bytes, name);
        final p = await store.duplicate(e.project, xml);
        final copy = _Entry(p)..bytes = xml;
        await _inspect(copy);
        if (!mounted) return;
        setState(() => _entries = [copy, ...?_entries]);
        _thumb(copy);
      }
    } catch (err) {
      _fail('Could not duplicate: $err');
    }
  }

  /// One project: AM's Export & Share. Several: AM offers only XML for those, so each is
  /// saved as XML.
  Future<void> _exportSelected() async {
    final es = _targets();
    setState(() => _menuFor = null);
    if (es.length == 1) return _edit(es.single, export: true);
    for (final e in es) {
      try {
        if (!await saveProject('${e.title}.xml', e.bytes)) return;
      } catch (err) {
        _fail('Could not save ${e.title}: $err');
        return;
      }
    }
  }

  void _showTab(_Tab t) => setState(() {
    _tab = t;
    _selected.clear();
    _menuFor = null;
    _sortOpen = false;
  });

  Future<void> _showPage(int i) async {
    setState(() {
      _page = i;
      _sortOpen = false;
    });
    _sliding = true;
    await _pager.animateToPage(
      i,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
    );
    _sliding = false;
  }

  List<_Entry> _sorted(Iterable<_Entry> es) {
    final out = es.toList();
    if (_sortByName.value) {
      out.sort(
        (a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()),
      );
    } else {
      out.sort((a, b) => b.project.modified.compareTo(a.project.modified));
    }
    return out;
  }

  // ---- Build


  @override
  Widget build(BuildContext context) {
    // Back closes these first (1.7); the drawer is counted here, or Android's back would leave
    // the app with the drawer open.
    final busy = _menuFor != null || _sortOpen || _selecting || _drawerOpen;
    final c = context.clc;
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    return PhoneWidth(
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: (c.isDark
                ? SystemUiOverlayStyle.light
                : SystemUiOverlayStyle.dark)
            .copyWith(
              statusBarColor: Colors.transparent,
              systemNavigationBarColor: Colors.transparent,
            ),
        child: Theme(
          data: clcThemeData(c),
          child: PopScope(
            canPop: !busy,
            onPopInvokedWithResult: (didPop, _) {
              if (didPop) return;
              setState(() {
                if (_drawerOpen) {
                  _scaffold.currentState?.closeDrawer();
                } else if (_menuFor != null) {
                  _menuFor = null;
                } else if (_sortOpen) {
                  _sortOpen = false;
                } else {
                  _selected.clear();
                }
              });
            },
            child: Scaffold(
              key: _scaffold,
              backgroundColor: c.bg,
              drawer: _SettingsDrawer(store: widget.store, onRestored: _list),
              onDrawerChanged: (open) => setState(() => _drawerOpen = open),
              // The bars run down under the gesture strip, so no grey band shows below them.
              body: ClcGridBackground(
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            gradient: RadialGradient(
                              center: const Alignment(0.95, -1.0),
                              radius: 1.05,
                              colors: [
                                c.acid.withValues(
                                  alpha: c.isDark ? 0.13 : 0.15,
                                ),
                                c.acid.withValues(alpha: 0),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    SafeArea(
                      bottom: false,
                      child: Stack(
                        children: [
                          Column(
                            children: [
                              _selecting
                                  ? _SelectionHeader(
                                      count: _selected.length,
                                      onCancel: _clearSelection,
                                    )
                                  : _TopBar(
                                      onMenu: () => _scaffold.currentState
                                          ?.openDrawer(),
                                    ),
                              Expanded(
                                child: IndexedStack(
                                  index: _tab.index,
                                  children: [_projectsTab(), _toolsTab()],
                                ),
                              ),
                              SizedBox(height: 98 + bottomInset),
                            ],
                          ),
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                _selecting
                                    ? _SelectionBar(
                                        onExport: _exportSelected,
                                        onDuplicate: _duplicateSelected,
                                        onDelete: _deleteSelected,
                                      )
                                    : _TabBar(
                                        tab: _tab,
                                        onTab: _showTab,
                                        onCreate: _create,
                                      ),
                                Container(
                                  height: bottomInset,
                                  color: c.bg,
                                ),
                              ],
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
      ),
    );
  }

  // ---- Tools: local video tools, not in AM

  VideoTool? _toolBusy;

  Widget _toolsTab() {
    final c = context.clc;
    return SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
    child: Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Container(
        margin: const EdgeInsets.only(bottom: 16),
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [c.surfaceRaised, c.surface],
          ),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: c.borderStrong),
        ),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ClcEyebrow(tr('Video toolkit'), color: c.acid),
                  const SizedBox(height: 5),
                  Text(
                    tr('Quick tools'),
                    style: _sg(22, _b, 28, color: c.ink, letterSpacing: -0.5),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    tr('Trim, merge, resize or compress without opening a project.'),
                    style: _sg(12.5, _r, 17.5, color: c.muted),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: c.bg,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: c.border),
              ),
              alignment: Alignment.center,
              child: Icon(
                Icons.handyman_rounded,
                size: 24,
                color: c.acid,
              ),
            ),
          ],
        ),
      ),
      for (final (tool, icon, text) in const [
        (
          VideoTool.compress,
          Icons.compress,
          'Make a video smaller: pick its resolution and quality, then save or share it.',
        ),
        (
          VideoTool.trim,
          Icons.content_cut,
          'Keep only part of a video: pick where it starts and ends.',
        ),
        (
          VideoTool.ratio,
          Icons.aspect_ratio,
          'Turn a video into 9:16, 1:1, 4:5 or 16:9, filled or with bars.',
        ),
        (
          VideoTool.merge,
          Icons.video_library_outlined,
          'Join several videos into one, in the order you choose.',
        ),
      ])
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: _ToolCard(
            icon: icon,
            title: tr(tool.title),
            text: tr(text),
            busy: _toolBusy == tool,
            onTap: () => _openTool(tool),
          ),
        ),
    ],
  ),
  );
  }

  /// Copies the picked videos (several for Merge) into a temporary folder and opens [tool] on
  /// them. Nothing is kept as a project, and the folder goes when the tool's page closes.
  Future<void> _openTool(VideoTool tool) async {
    if (_toolBusy != null || _opening) return;
    final List<({String name, Stream<List<int>> data})> picked;
    try {
      if (tool == VideoTool.merge) {
        final files = await FilePicker.pickFiles(type: FileType.video);
        picked = [
          for (final f in files) (name: f.name, data: f.xFile.openRead()),
        ];
      } else {
        final one = await widget.mediaPicker(false);
        picked = [?one];
      }
    } catch (e) {
      return _toolFailed('Could not open the file picker: $e');
    }
    if (picked.isEmpty || !mounted) return;
    if (tool == VideoTool.merge && picked.length < 2) {
      return _toolFailed(tr('Pick at least two videos to merge.'));
    }
    setState(() => _toolBusy = tool);
    final dir = Directory(
      '${(await getTemporaryDirectory()).path}/tool-${DateTime.now().millisecondsSinceEpoch}',
    )..createSync(recursive: true);
    try {
      final videos = <ToolVideo>[];
      for (final (i, p) in picked.indexed) {
        final safe = p.name.replaceAll(RegExp(r'[/\\:]'), '_');
        // Numbered, so two picks with one name stay two files.
        videos.add(
          await copyToolVideo(
            p.name,
            picked.length > 1 ? '${i}_$safe' : safe,
            p.data,
            dir,
          ),
        );
      }
      if (!mounted) return;
      setState(() => _toolBusy = null);
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => VideoToolPage(
            tool: tool,
            videos: videos,
            opener: widget.opener,
            dir: dir,
          ),
        ),
      );
    } catch (e) {
      _toolFailed('${tr('Could not make the video:')} $e');
    } finally {
      if (mounted && _toolBusy != null) setState(() => _toolBusy = null);
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    }
  }

  void _toolFailed(String message) {
    logError('Tools: $message');
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Widget _projectsTab() {
    return Stack(
      key: _tabBox,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: _sortOpen ? () => setState(() => _sortOpen = false) : null,
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: _UploadCard(onUpload: _open),
              ),
              if (_busy != null || _failure != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: _busy != null
                      ? _Card(
                          child: Row(
                            children: [
                              if (_download == null) ...[
                                const SizedBox.square(
                                  dimension: 24,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 3,
                                  ),
                                ),
                                const SizedBox(width: 16),
                              ],
                              Expanded(
                                child: switch (_download) {
                                  null => _BodyText(_busy!),
                                  (final got, final total) => _DownloadBar(
                                    got: got,
                                    total: total,
                                  ),
                                },
                              ),
                            ],
                          ),
                        )
                      : _ErrorCard(_failure!),
                ),
              const SizedBox(height: 24),
              Align(
                alignment: Alignment.centerLeft,
                child: _SubTabs(
                  page: _page,
                  enabled: !_selecting,
                  onPage: _showPage,
                ),
              ),
              const SizedBox(height: 24),
              Expanded(
                child: PageView(
                  controller: _pager,
                  physics: _selecting
                      ? const NeverScrollableScrollPhysics()
                      : null,
                  onPageChanged: (i) {
                    if (_sliding) return;
                    setState(() {
                      _page = i;
                      _sortOpen = false;
                    });
                  },
                  children: [for (final k in _Kind.values) _listPage(k)],
                ),
              ),
            ],
          ),
        ),
        if (_menuFor case final e?) _rowMenu(e),
      ],
    );
  }

  Widget _listPage(_Kind kind) {
    final c = context.clc;
    final all = _entries;
    if (all == null) return const Center(child: CircularProgressIndicator());
    final items = _sorted(
      all.where(
        (e) => e.inspection == null ? kind == _Kind.project : e.kind == kind,
      ),
    );
    final elements = kind == _Kind.element;
    // AM's empty Your Templates keeps its header (2.13); its Explore Templates button is online.
    if (items.isEmpty && kind != _Kind.template) {
      return _busy != null ? const SizedBox() : _EmptyState(elements: elements);
    }
    final byDate = !_sortByName.value;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: SizedBox(
            height: 24,
            child: Row(
              children: [
                Container(
                  width: 3,
                  height: 17,
                  decoration: BoxDecoration(
                    color: c.acid,
                    borderRadius: BorderRadius.circular(2),
                    boxShadow: [
                      BoxShadow(color: c.halo, blurRadius: 8, spreadRadius: 0.5),
                    ],
                  ),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    tr(kind.title),
                    style: _sg(19, _b, 24, color: c.ink),
                  ),
                ),
                Material(
                  color: Colors.transparent,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(9),
                    onTap: _selecting
                        ? null
                        : () => setState(() => _sortOpen = !_sortOpen),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: c.surface,
                        borderRadius: BorderRadius.circular(9),
                        border: Border.all(color: c.border),
                      ),
                      child: Row(
                        children: [
                          Text(
                            tr(byDate ? 'Sort by Date' : 'Sort by Name'),
                            style: _sg(12, _m, 16, color: c.muted),
                          ),
                          const SizedBox(width: 4),
                          AmIcon(
                            'ic_project_list_sort_menu',
                            width: 14,
                            height: 14,
                            color: c.muted,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Expanded(
          child: Stack(
            children: [
              if (items.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 24,
                  ),
                  child: Text(
                    'No templates found.',
                    style: _sg(16, _r, 20, color: c.muted),
                  ),
                ),
              _ProjectList(
                items: items,
                byDate: byDate,
                scrollable: !_sortOpen && _menuFor == null,
                row: (e) => _ProjectRow(
                  key: e.key,
                  entry: e,
                  selecting: _selecting,
                  selected: _selected.contains(e),
                  onTap: _sortOpen || _menuFor != null
                      ? null
                      : _selecting
                      ? () => _toggle(e)
                      : e.inspection == null
                      ? null
                      : e.kind == _Kind.template
                      ? () => _openTemplate(e)
                      : () => _edit(e),
                  onLongPress: _sortOpen || _menuFor != null
                      ? null
                      : () => _toggle(e),
                  onMenu: () => setState(() {
                    _sortOpen = false;
                    _menuFor = e;
                  }),
                ),
              ),
              if (_sortOpen)
                Positioned(
                  top: 0,
                  right: 16,
                  child: LayoutBuilder(
                    builder: (context, _) => _SortMenu(
                      width: (MediaQuery.sizeOf(context).width - 32) * 0.6,
                      byName: _sortByName.value,
                      onPick: (name) => setState(() {
                        _sortByName.set(name);
                        _sortOpen = false;
                      }),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  /// 2.9: the tab dimmed, a copy of the row where it was, and the menu under it, or above it
  /// when there is no room below.
  Widget _rowMenu(_Entry e) {
    final row = e.key.currentContext?.findRenderObject() as RenderBox?;
    final box = _tabBox.currentContext?.findRenderObject() as RenderBox?;
    if (row == null || box == null || !row.attached) return const SizedBox();
    final top = row.localToGlobal(Offset.zero, ancestor: box).dy;
    final items = [
      ('Select', 'ic_project_list_menu_select', () => _toggle(e)),
      ('Export', 'ic_project_list_menu_export', _exportSelected),
      ('Duplicate', 'ic_project_list_menu_duplicate', _duplicateSelected),
      ('Version History', 'ic_clock_black_24dp', () => _versionHistory(e)),
      ('Delete', 'ic_project_list_menu_delete', _deleteSelected),
    ];
    final menuHeight = 48.0 * items.length;
    final below = top + 104 + menuHeight <= box.size.height;
    final width = (box.size.width - 32) * 0.7;
    final c = context.clc;
    void close() => setState(() => _menuFor = null);
    return Positioned.fill(
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              onTap: close,
              child: ColoredBox(
                color: c.bg.withValues(alpha: c.isDark ? 0.80 : 0.72),
              ),
            ),
          ),
          Positioned(
            left: 16,
            right: 16,
            top: top,
            child: _ProjectRow(entry: e, onMenu: close),
          ),
          Positioned(
            right: 16,
            top: below ? top + 104 : top - 8 - menuHeight,
            width: width,
            child: Container(
              decoration: BoxDecoration(
                color: c.surfaceRaised,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: c.borderStrong),
                boxShadow: [
                  BoxShadow(
                    color: c.shadow,
                    blurRadius: 30,
                    offset: const Offset(0, 14),
                  ),
                ],
              ),
              clipBehavior: Clip.antiAlias,
              child: Material(
                color: c.surfaceRaised,
                child: Column(
                  children: [
                    for (final (label, icon, act) in items)
                      InkWell(
                        onTap: act,
                        child: SizedBox(
                          height: 48,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    tr(label),
                                    style: _sg(
                                      15,
                                      _m,
                                      20,
                                      color: label == 'Delete'
                                          ? c.danger
                                          : c.ink,
                                    ),
                                  ),
                                ),
                                AmIcon(
                                  icon,
                                  width: 22,
                                  height: 22,
                                  color: label == 'Delete'
                                      ? c.danger
                                      : c.muted,
                                ),
                              ],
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
    );
  }
}

/// A version's time as the history lists it: "Today 15:42", "Yesterday 09:05" or
/// "13 Dec 2026 15:42".
String versionLabel(DateTime v, DateTime now) {
  String two(int n) => n.toString().padLeft(2, '0');
  final time = '${two(v.hour)}:${two(v.minute)}';
  final days = DateTime(
    now.year,
    now.month,
    now.day,
  ).difference(DateTime(v.year, v.month, v.day)).inDays;
  if (days == 0) return '${tr('Today')} $time';
  if (days == 1) return '${tr('Yesterday')} $time';
  const months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];
  return '${v.day} ${months[v.month - 1]} ${v.year} $time';
}

/// AM's duplicate name: "<title> Copy", then "<title> Copy 2" and up.
// shortcut: AM's second pattern hides in a pairip constant; "Copy N" is a guess, check on AM.
String duplicateTitle(String title, Set<String> taken) {
  final first = '$title Copy';
  if (!taken.contains(first)) return first;
  for (var n = 2; n <= 1000; n++) {
    if (!taken.contains('$first $n')) return '$first $n';
  }
  return first;
}

/// [xml] with the root scene's `title` set to [title].
Uint8List retitle(Uint8List xml, String title) =>
    setSceneAttr(xml, 'title', title);

/// [xml] with the root scene's attribute [name] set to [value], escaped, or removed when null.
Uint8List setSceneAttr(Uint8List xml, String name, String? value) {
  final s = String.fromCharCodes(xml);
  final open = RegExp(r'<scene\b[^>]*>').firstMatch(s);
  if (open == null) return xml;
  final tag = open.group(0)!;
  final attr = RegExp('\\s$name\\s*=\\s*("[^"]*"|\'[^\']*\')');
  final esc = value
      ?.replaceAll('&', '&amp;')
      .replaceAll('"', '&quot;')
      .replaceAll('<', '&lt;');
  final next = esc == null
      ? tag.replaceFirst(attr, '')
      : attr.hasMatch(tag)
      ? tag.replaceFirst(attr, ' $name="$esc"')
      : tag.replaceFirst('<scene', '<scene $name="$esc"');
  return Uint8List.fromList(
    s.replaceRange(open.start, open.end, next).codeUnits,
  );
}

/// "December 11, 2026", as FormatStyle.LONG writes the date in English (2.5).
String longDate(DateTime d) {
  const months = [
    'January', 'February', 'March', 'April', 'May', 'June', 'July', //
    'August', 'September', 'October', 'November', 'December',
  ];
  return '${months[d.month - 1]} ${d.day}, ${d.year}';
}

/// AM's size label (Av.Hf9): 876b, 1.3KB, 12KB; a decimal only when it is not zero and the
/// whole part is under 1000.
String sizeLabel(int bytes) {
  if (bytes < 1024) return '${bytes}b';
  var v = bytes / 1024;
  var unit = 'KB';
  for (final u in ['MB', 'GB']) {
    if (v < 1024) break;
    v /= 1024;
    unit = u;
  }
  final tenth = (v * 10).floor() / 10;
  final whole = tenth.floor();
  return tenth != whole && whole < 1000
      ? '${tenth.toStringAsFixed(1)}$unit'
      : '$whole$unit';
}

// ---- Bars

/// A small square hairline button used in the header (menu, AI, settings).
class _TopIconButton extends StatelessWidget {
  const _TopIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.clc;
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        child: Material(
          color: c.surface,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(12),
            child: Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: c.border),
              ),
              alignment: Alignment.center,
              child: Icon(icon, size: 21, color: c.ink),
            ),
          ),
        ),
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({required this.onMenu});

  final VoidCallback onMenu;

  @override
  Widget build(BuildContext context) {
    final c = context.clc;
    return Container(
      height: 64,
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
      child: Row(
        children: [
          _TopIconButton(
            key: const ValueKey('top-menu'),
            icon: Icons.menu_rounded,
            tooltip: 'Menu',
            onTap: onMenu,
          ),
          const SizedBox(width: 11),
          const Flexible(
            child: ClcBrand(logoSize: 30, fontSize: 21, monoNeon: true),
          ),
          const Spacer(),
          Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(
              color: c.acid.withValues(alpha: 0.75),
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: c.halo.withValues(alpha: 0.45),
                  blurRadius: 10,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 1.5: replaces the top bar while projects are selected.
class _SelectionHeader extends StatelessWidget {
  const _SelectionHeader({required this.count, required this.onCancel});

  final int count;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final c = context.clc;
    return Container(
      height: 64,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          Container(
            width: 4,
            height: 22,
            decoration: BoxDecoration(
              color: c.acid,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 10),
          Text(
            '$count selected',
            style: _sg(20, _b, 24, color: c.ink),
          ),
          const Spacer(),
          Material(
            color: c.surface,
            borderRadius: BorderRadius.circular(11),
            child: InkWell(
              borderRadius: BorderRadius.circular(11),
              onTap: onCancel,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(11),
                  border: Border.all(color: c.border),
                ),
                child: Text(
                  'Cancel',
                  style: _sg(14, _m, 18, color: c.ink),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Home + raised center action + Tools. The bar floats above the page in a rounded hairline
/// panel; the acid plus button is the only element allowed a strong glow.
class _TabBar extends StatelessWidget {
  const _TabBar({
    required this.tab,
    required this.onTab,
    required this.onCreate,
  });

  final _Tab tab;
  final ValueChanged<_Tab> onTab;
  final VoidCallback onCreate;

  Widget _item(_Tab t, String label, IconData on, IconData off) {
    return Builder(
      builder: (context) {
        final c = context.clc;
        final active = t == tab;
        return Expanded(
          child: Semantics(
            button: true,
            selected: active,
            label: tr(label),
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: () => onTab(t),
                borderRadius: BorderRadius.circular(16),
                child: SizedBox(
                  height: 58,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 180),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: active
                              ? c.acid.withValues(alpha: c.isDark ? 0.13 : 0.20)
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Icon(
                          active ? on : off,
                          size: 23,
                          color: active ? c.acid : c.muted,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        tr(label),
                        maxLines: 1,
                        style: _sg(
                          12,
                          active ? _b : _m,
                          15,
                          color: active ? c.ink : c.muted,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.clc;
    return SizedBox(
      height: 98,
      child: Stack(
        alignment: Alignment.bottomCenter,
        children: [
          Container(
            height: 70,
            margin: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 4),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [c.surfaceRaised, c.nav],
              ),
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: c.borderStrong),
              boxShadow: [
                BoxShadow(
                  color: c.shadow,
                  blurRadius: 28,
                  offset: const Offset(0, 12),
                ),
              ],
            ),
            child: Row(
              children: [
                _item(
                  _Tab.home,
                  'Home',
                  Icons.home_rounded,
                  Icons.home_outlined,
                ),
                const SizedBox(width: 86),
                _item(
                  _Tab.tools,
                  'Tools',
                  Icons.handyman_rounded,
                  Icons.handyman_outlined,
                ),
              ],
            ),
          ),
          Positioned(
            bottom: 22,
            child: Tooltip(
              message: tr('New project'),
              child: Semantics(
                button: true,
                label: tr('New project'),
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    key: const ValueKey('create-project'),
                    behavior: HitTestBehavior.opaque,
                    onTap: onCreate,
                    child: Container(
                      width: 64,
                      height: 64,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [
                            Color.lerp(c.acid, Colors.white, 0.18)!,
                            c.acid,
                          ],
                        ),
                        border: Border.all(
                          color: c.isDark
                              ? Colors.white.withValues(alpha: 0.55)
                              : Colors.white,
                          width: 2,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: c.halo,
                            blurRadius: 26,
                            spreadRadius: 1,
                            offset: const Offset(0, 8),
                          ),
                          BoxShadow(
                            color: c.shadow,
                            blurRadius: 10,
                            offset: const Offset(0, 4),
                          ),
                        ],
                      ),
                      child: Icon(
                        Icons.add_rounded,
                        size: 34,
                        color: c.acidInk,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 1.5: the action bar while projects are selected.
class _SelectionBar extends StatelessWidget {
  const _SelectionBar({
    required this.onExport,
    required this.onDuplicate,
    required this.onDelete,
  });

  final VoidCallback onExport, onDuplicate, onDelete;

  @override
  Widget build(BuildContext context) {
    final c = context.clc;
    return Container(
      height: 70,
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 10),
      decoration: BoxDecoration(
        color: c.surfaceRaised,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: c.borderStrong),
        boxShadow: [
          BoxShadow(
            color: c.shadow,
            blurRadius: 26,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        color: Colors.transparent,
        child: Row(
          children: [
            for (final (icon, label, act) in [
              ('ic_project_export', 'Export', onExport),
              ('ic_project_duplicate', 'Duplicate', onDuplicate),
              ('ic_project_delete', 'Delete', onDelete),
            ])
              Expanded(
                child: InkWell(
                  onTap: act,
                  child: SizedBox(
                    height: 70,
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        AmIcon(
                          icon,
                          width: 22,
                          height: 22,
                          color: label == 'Delete' ? c.danger : c.acid,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          tr(label),
                          maxLines: 1,
                          style: _sg(
                            12,
                            _m,
                            15,
                            color: label == 'Delete' ? c.danger : c.ink,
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
    );
  }
}

// ---- Projects tab parts

/// 2.3: Projects, Templates and Elements as a segmented neon control.
class _SubTabs extends StatelessWidget {
  const _SubTabs({
    required this.page,
    required this.enabled,
    required this.onPage,
  });

  final int page;
  final bool enabled;
  final ValueChanged<int> onPage;

  @override
  Widget build(BuildContext context) {
    final c = context.clc;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        spacing: 8,
        children: [
          for (final (i, label) in [
            for (final k in _Kind.values) (k.index, tr(k.chip)),
          ])
            Expanded(
              child: Semantics(
                button: true,
                selected: i == page && enabled,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOutCubic,
                  height: 42,
                  decoration: BoxDecoration(
                    color: !enabled
                        ? c.surfaceAlt
                        : i == page
                        ? (c.isDark ? const Color(0xff243418) : c.ink)
                        : c.surface,
                    borderRadius: BorderRadius.circular(13),
                    border: Border.all(
                      color: i == page && enabled
                          ? c.acid.withValues(alpha: c.isDark ? 0.72 : 0.9)
                          : c.border,
                    ),
                    boxShadow: i == page && enabled
                        ? [
                            BoxShadow(
                              color: c.halo.withValues(alpha: 0.42),
                              blurRadius: 18,
                              offset: const Offset(0, 5),
                            ),
                          ]
                        : null,
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Material(
                    type: MaterialType.transparency,
                    child: InkWell(
                      onTap: enabled ? () => onPage(i) : null,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(4, 0, 4, 0),
                        child: Center(
                          child: Text(
                            label,
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.fade,
                            style: _sg(
                              14,
                              i == page && enabled ? _b : _m,
                              20,
                              letterSpacing: 0.1,
                              color: i == page && enabled
                                  ? Colors.white
                                  : enabled
                                  ? c.muted
                                  : c.faint,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _SortMenu extends StatelessWidget {
  const _SortMenu({
    required this.width,
    required this.byName,
    required this.onPick,
  });

  final double width;
  final bool byName;
  final ValueChanged<bool> onPick;

  @override
  Widget build(BuildContext context) {
    final c = context.clc;
    return Container(
      width: width,
      decoration: BoxDecoration(
        color: c.surfaceRaised,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: c.borderStrong),
        boxShadow: [
          BoxShadow(
            color: c.shadow,
            blurRadius: 28,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        color: c.surfaceRaised,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final (label, name) in [('Name', true), ('Date', false)])
              InkWell(
                onTap: () => onPick(name),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 13,
                  ),
                  child: Row(
                    children: [
                      Text(
                        tr(label),
                        style: _sg(15, _m, 20, color: c.ink),
                      ),
                      const Spacer(),
                      Container(
                        width: 20,
                        height: 20,
                        decoration: BoxDecoration(
                          color: byName == name ? c.acid : Colors.transparent,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: byName == name ? c.acid : c.borderStrong,
                            width: 1.5,
                          ),
                        ),
                        child: byName == name
                            ? Icon(
                                Icons.check_rounded,
                                size: 14,
                                color: c.acidInk,
                              )
                            : null,
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 2.5: rows 12 dp apart, a date over the first row of each day when sorted by date, and a
/// fade at the top once scrolled.
class _ProjectList extends StatefulWidget {
  const _ProjectList({
    required this.items,
    required this.byDate,
    required this.scrollable,
    required this.row,
  });

  final List<_Entry> items;
  final bool byDate, scrollable;
  final Widget Function(_Entry) row;

  @override
  State<_ProjectList> createState() => _ProjectListState();
}

class _ProjectListState extends State<_ProjectList> {
  var _scrolled = false;

  @override
  Widget build(BuildContext context) {
    final c = context.clc;
    final items = widget.items;
    String day(int i) => longDate(items[i].project.modified);
    return Stack(
      children: [
        NotificationListener<ScrollUpdateNotification>(
          onNotification: (n) {
            final s = n.metrics.pixels > 0;
            if (s != _scrolled) setState(() => _scrolled = s);
            return false;
          },
          child: ListView.separated(
            physics: widget.scrollable
                ? null
                : const NeverScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            itemCount: items.length,
            separatorBuilder: (_, _) => const SizedBox(height: 12),
            itemBuilder: (_, i) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (widget.byDate && (i == 0 || day(i) != day(i - 1)))
                  Padding(
                    padding: EdgeInsets.only(
                      top: i == 0 ? 0 : 10,
                      bottom: 10,
                      left: 2,
                    ),
                    child: Row(
                      children: [
                        Container(
                          width: 5,
                          height: 5,
                          decoration: BoxDecoration(
                            color: c.faint,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          day(i),
                          style: _sg(
                            12,
                            _m,
                            18,
                            color: c.muted,
                            letterSpacing: 0.3,
                          ),
                        ),
                      ],
                    ),
                  ),
                widget.row(items[i]),
              ],
            ),
          ),
        ),
        if (_scrolled)
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            height: 22,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      c.bg.withValues(alpha: 0.95),
                      c.bg.withValues(alpha: 0),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 2.6 to 2.8: one project card, 96 dp high, drawn as a flat neon tile.
class _ProjectRow extends StatelessWidget {
  const _ProjectRow({
    super.key,
    required this.entry,
    this.selecting = false,
    this.selected = false,
    this.onTap,
    this.onLongPress,
    this.onMenu,
  });

  final _Entry entry;
  final bool selecting, selected;
  final VoidCallback? onTap, onLongPress, onMenu;

  @override
  Widget build(BuildContext context) {
    final c = context.clc;
    final e = entry;
    if (e.error case final err?) {
      return _ErrorCard(err, onDelete: onLongPress);
    }
    final scene = e.inspection?.scene;
    final w = int.tryParse(scene?.width ?? '');
    final h = int.tryParse(scene?.height ?? '');
    final (ratio, res) = _ratio(w, h);
    final fps = double.tryParse(scene?.fps ?? '');
    final ms = int.tryParse(scene?.totalTime ?? '');
    final active = selecting && selected;
    final card = Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: active ? c.acid : c.border,
          width: active ? 1.4 : 1,
        ),
        boxShadow: [
          BoxShadow(
            color: c.shadow,
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        color: c.surface,
        child: Stack(
          children: [
            Semantics(
              button: true,
              label: 'Edit ${e.title}',
              excludeSemantics: true,
              child: InkWell(
                onTap: onTap,
                onLongPress: onLongPress,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(10, 8, 38, 8),
                  child: Row(
                    children: [
                      _Thumb(
                        image: e.thumbnail,
                        ms: ms,
                        xml: (scene?.templateLink ?? '').startsWith('xml:'),
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              e.inspection == null ? '' : e.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: _sg(15.5, _b, 20, color: c.ink),
                            ),
                            const SizedBox(height: 7),
                            SizedBox(
                              width: 176,
                              child: Column(
                                spacing: 4,
                                children: [
                                  Row(
                                    children: [
                                      if (ratio != null)
                                        _Detail('ic_project_list_ratio', ratio),
                                      _Detail('ic_project_list_res', res),
                                    ],
                                  ),
                                  Row(
                                    children: [
                                      _Detail(
                                        'ic_project_list_size',
                                        sizeLabel(e.bytes.length),
                                      ),
                                      _Detail(
                                        'ic_project_list_fps',
                                        fps == null
                                            ? '?fps'
                                            : '${fps == fps.roundToDouble() ? fps.round() : fps.toStringAsFixed(2)}fps',
                                      ),
                                    ],
                                  ),
                                ],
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
            Positioned(
              right: 2,
              top: 24,
              width: 44,
              height: 44,
              child: IconButton(
                tooltip: 'More',
                onPressed: selecting ? null : onMenu,
                icon: AmIcon(
                  'ic_more_horiz_white_24dp',
                  width: 22,
                  height: 22,
                  color: c.muted,
                ),
              ),
            ),
            if (selecting && !selected)
              Positioned.fill(
                right: 38,
                child: IgnorePointer(
                  child: ColoredBox(
                    color: c.surface.withValues(alpha: 0.62),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    return SizedBox(
      height: 96,
      child: Stack(
        children: [
          Positioned(
            left: 2,
            top: 0,
            bottom: 0,
            child: Center(
              child: SizedBox.square(
                dimension: 22,
                // The row's tap selects it, as in AM; the circle only shows the state.
                child: IgnorePointer(
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    decoration: BoxDecoration(
                      color: active ? c.acid : Colors.transparent,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: active ? c.acid : c.borderStrong,
                        width: 1.6,
                      ),
                    ),
                    child: active
                        ? Icon(Icons.check_rounded, size: 15, color: c.acidInk)
                        : null,
                  ),
                ),
              ),
            ),
          ),
          AnimatedPositioned(
            duration: const Duration(milliseconds: 300),
            curve: Curves.easeOutCubic,
            left: selecting ? 38 : 0,
            right: selecting ? -38 : 0,
            top: 0,
            bottom: 0,
            child: card,
          ),
        ],
      ),
    );
  }

  /// AM's ratio and resolution labels (row:3183-3204), integer math as in AM.
  static (String?, String) _ratio(int? w, int? h) {
    if (w == null || h == null) return (null, '?');
    if (w == h * 16 ~/ 9) return ('16:9', '${h}p');
    if (w == h * 9 ~/ 16) return ('9:16', '${w}p');
    if (w == h * 4 ~/ 3) return ('4:3', '${h}p');
    if (w == h) return ('1:1', '${w}p');
    return (null, '${w}x$h');
  }
}

/// 2.7: the thumbnail square with its duration tag.
class _Thumb extends StatelessWidget {
  const _Thumb({required this.image, required this.ms, this.xml = false});

  final ui.Image? image;
  final int? ms;

  /// AM's blue "XML" tag on an original imported from XML (PI isXml).
  final bool xml;

  /// hh:mm:ss, always three groups.
  static String durationLabel(int ms) {
    final s = ms ~/ 1000;
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(s ~/ 3600)}:${two(s ~/ 60 % 60)}:${two(s % 60)}';
  }

  @override
  Widget build(BuildContext context) {
    final c = context.clc;
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Container(
        width: 80,
        height: 80,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [c.surfaceAlt, c.bg],
          ),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: c.border),
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (image != null)
              RawImage(image: image, fit: BoxFit.contain)
            else
              Center(
                child: Opacity(
                  opacity: c.isDark ? 0.26 : 0.22,
                  child: const ClcLogo(size: 32, glow: false),
                ),
              ),
            if (xml)
              Positioned(
                left: 5,
                top: 5,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: c.acid,
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Text(
                    'XML',
                    style: _sg(9.5, _b, 11, color: c.acidInk, letterSpacing: 0.5),
                  ),
                ),
              ),
            if (ms != null)
              Positioned(
                left: 5,
                bottom: 5,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: c.isDark
                        ? const Color(0xcc050806)
                        : const Color(0xcc10160f),
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Text(
                    durationLabel(ms!),
                    style: _sg(10, _m, 13, color: Colors.white),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _Detail extends StatelessWidget {
  const _Detail(this.icon, this.text);

  final String icon, text;

  @override
  Widget build(BuildContext context) {
    final c = context.clc;
    return Expanded(
      child: SizedBox(
        height: 16,
        child: Row(
          children: [
            AmIcon(icon, width: 14, height: 14, color: c.muted),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _sg(11.5, _r, 16, color: c.muted),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 2.13: an empty folder with the brand mark as a quiet watermark rather than AM's tall
/// empty-state illustration.
class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.elements});

  final bool elements;

  @override
  // Centered in the page, and scrolls when the page is too short for it.
  Widget build(BuildContext context) {
    final c = context.clc;
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 35),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: box.maxHeight),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 96,
                height: 96,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: c.surface,
                  border: Border.all(color: c.border),
                  boxShadow: [
                    BoxShadow(
                      color: c.halo.withValues(alpha: c.isDark ? 0.22 : 0.28),
                      blurRadius: 30,
                      spreadRadius: 1,
                    ),
                  ],
                ),
                alignment: Alignment.center,
                child: Opacity(
                  opacity: c.isDark ? 0.62 : 0.72,
                  child: const ClcLogo(size: 54),
                ),
              ),
              const SizedBox(height: 24),
              Text(
                elements ? 'No elements... yet!' : 'No projects... yet!',
                textAlign: TextAlign.center,
                style: _sg(23, _b, 30, color: c.ink, letterSpacing: -0.5),
              ),
              const SizedBox(height: 8),
              Text.rich(
                TextSpan(
                  text: 'Unleash your imagination,\n',
                  children: [
                    TextSpan(
                      text: elements ? 'create an element' : 'create a project',
                      style: TextStyle(fontWeight: _b, color: c.ink),
                    ),
                  ],
                ),
                textAlign: TextAlign.center,
                style: _sg(14, _r, 20, color: c.muted),
              ),
              const SizedBox(height: 20),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  color: c.surface,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: c.border),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.add_rounded, size: 15, color: c.acid),
                    const SizedBox(width: 5),
                    Text(
                      tr('Tap + to start'),
                      style: _sg(12, _m, 16, color: c.muted),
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

/// A Tools tab row: what the tool does, and a spinner while it gets ready.
class _ToolCard extends StatelessWidget {
  const _ToolCard({
    required this.icon,
    required this.title,
    required this.text,
    required this.busy,
    required this.onTap,
  });

  final IconData icon;
  final String title, text;
  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.clc;
    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: c.border),
        boxShadow: [
          BoxShadow(
            color: c.shadow,
            blurRadius: 18,
            offset: const Offset(0, 7),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        color: c.surface,
        child: InkWell(
          onTap: busy ? null : onTap,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
            child: Row(
              children: [
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    color: c.acid.withValues(alpha: c.isDark ? 0.13 : 0.22),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: c.acid.withValues(alpha: 0.5),
                    ),
                  ),
                  child: busy
                      ? Padding(
                          padding: const EdgeInsets.all(14),
                          child: CircularProgressIndicator(
                            strokeWidth: 2.6,
                            color: c.acid,
                          ),
                        )
                      : Icon(icon, size: 26, color: c.acid),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 4,
                    children: [
                      Text(title, style: _sg(15.5, _b, 20, color: c.ink)),
                      Text(
                        text,
                        style: _sg(12.5, _r, 17.5, color: c.muted),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: c.bg,
                    shape: BoxShape.circle,
                    border: Border.all(color: c.border),
                  ),
                  alignment: Alignment.center,
                  child: Icon(
                    Icons.arrow_outward_rounded,
                    size: 16,
                    color: c.muted,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The hero import tile at the top of Home.
class _UploadCard extends StatelessWidget {
  const _UploadCard({required this.onUpload});

  final VoidCallback onUpload;

  @override
  Widget build(BuildContext context) {
    final c = context.clc;
    return Container(
      height: 108,
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [c.surfaceRaised, c.surface],
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: c.borderStrong),
        boxShadow: [
          BoxShadow(
            color: c.shadow,
            blurRadius: 26,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned(
            right: -28,
            top: -38,
            child: Container(
              width: 130,
              height: 130,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    c.acid.withValues(alpha: c.isDark ? 0.16 : 0.22),
                    c.acid.withValues(alpha: 0),
                  ],
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
            child: Row(
              children: [
                Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    color: c.bg,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: c.acid.withValues(alpha: 0.55),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: c.halo.withValues(alpha: 0.35),
                        blurRadius: 16,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  alignment: Alignment.center,
                  child: const ClcLogo(size: 38),
                ),
                const SizedBox(width: 13),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ClcEyebrow(tr('Start here'), color: c.acid),
                      const SizedBox(height: 4),
                      Text(
                        tr('Import project'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: _sg(18, _b, 23, color: c.ink, letterSpacing: -0.3),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        tr('XML or .amproj package'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: _sg(11.5, _r, 15, color: c.muted),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                TextButton(
                  onPressed: onUpload,
                  style: TextButton.styleFrom(
                    backgroundColor: c.acid,
                    foregroundColor: c.acidInk,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    minimumSize: const Size(0, 42),
                    padding: const EdgeInsets.symmetric(horizontal: 15),
                    textStyle: const TextStyle(
                      fontFamily: 'SpaceGrotesk',
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(tr('Import')),
                      const SizedBox(width: 3),
                      Icon(
                        Icons.arrow_forward_rounded,
                        size: 16,
                        color: c.acidInk,
                      ),
                    ],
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

class _ErrorCard extends StatelessWidget {
  const _ErrorCard(this.message, {this.onDelete});

  final String message;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final c = context.clc;
    return _Card(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline_rounded, color: c.danger),
          const SizedBox(width: 12),
          Expanded(child: _BodyText(message)),
          if (onDelete != null)
            IconButton(
              tooltip: 'Select',
              onPressed: onDelete,
              icon: Icon(Icons.check_circle_outline_rounded, color: c.ink),
            ),
        ],
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = context.clc;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: c.border),
      ),
      child: child,
    );
  }
}

class _BodyText extends StatelessWidget {
  const _BodyText(this.text);

  final String text;

  @override
  Widget build(BuildContext context) =>
      Text(text, style: _sg(14, _r, 19.5, color: context.clc.ink));
}

// ---- Drawer and About (3.2, 3.3)

/// The project/settings drawer. Low Quality Preview, Demo Mode and Audio Resampling are left
/// out because CatsLoveCut has nothing behind them; the rest of AM's rows need its servers.
class _SettingsDrawer extends StatefulWidget {
  const _SettingsDrawer({required this.store, required this.onRestored});

  final Future<ProjectStore> store;

  /// Reads the project list again, after Restore added projects.
  final VoidCallback onRestored;

  @override
  State<_SettingsDrawer> createState() => _SettingsDrawerState();
}

class _SettingsDrawerState extends State<_SettingsDrawer> {
  // MainActivity:175, the choices of the Default Layer Duration popup, in seconds.
  static const _durations = [
    1,
    2,
    3,
    4,
    5,
    6,
    7,
    8,
    9,
    10,
    15,
    20,
    25,
    30,
    45,
    60,
  ];

  @override
  void initState() {
    super.initState();
    defaultLayerDuration.ready.then((_) => mounted ? setState(() {}) : null);
  }

  /// A settings group row with a value box that opens a menu of [choices].
  Widget _menuRow<T>(
    String label,
    String shown,
    List<(T, String)> choices,
    T current,
    ValueChanged<T> onPick, {
    double valueWidth = 120,
  }) {
    final c = context.clc;
    return Container(
      height: 46,
      padding: const EdgeInsets.only(left: 13, right: 6),
      decoration: BoxDecoration(
        color: c.surfaceRaised,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.border),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: c.ink,
              ),
            ),
          ),
          Builder(
            builder: (box) => Material(
              color: c.bg,
              borderRadius: BorderRadius.circular(9),
              child: InkWell(
                borderRadius: BorderRadius.circular(9),
                onTap: () async {
                  final r = box.findRenderObject()! as RenderBox;
                  final at = r.localToGlobal(Offset.zero);
                  final picked = await showMenu<T>(
                    context: context,
                    color: c.surfaceRaised,
                    elevation: 12,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                      side: BorderSide(color: c.borderStrong),
                    ),
                    position: RelativeRect.fromLTRB(
                      at.dx,
                      at.dy + r.size.height,
                      at.dx + r.size.width,
                      0,
                    ),
                    items: [
                      for (final (v, text) in choices)
                        CheckedPopupMenuItem(
                          value: v,
                          checked: v == current,
                          child: Text(
                            text,
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              color: c.ink,
                            ),
                          ),
                        ),
                    ],
                  );
                  if (picked != null) onPick(picked);
                },
                child: Container(
                  width: valueWidth,
                  height: 34,
                  padding: const EdgeInsets.symmetric(horizontal: 9),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(9),
                    border: Border.all(color: c.border),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          shown,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: c.ink,
                          ),
                        ),
                      ),
                      Icon(
                        Icons.expand_more_rounded,
                        size: 17,
                        color: c.muted,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Opens a page that works on the projects folder; the in-memory store of tests has none.
  Future<void> _diskPage(
    NavigatorState nav,
    Widget Function(DiskProjectStore s) page,
  ) async {
    final s = await widget.store;
    if (s is DiskProjectStore) {
      await nav.push(MaterialPageRoute<void>(builder: (_) => page(s)));
    }
  }

  /// Theme row: a two-way neon switch between Dark and Light. Both are dark/light neon
  /// palettes; the pick is saved on this device.
  Widget _themeRow(ClcColors c) => Container(
    padding: const EdgeInsets.fromLTRB(13, 10, 8, 10),
    decoration: BoxDecoration(
      color: c.surfaceRaised,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: c.border),
    ),
    child: Row(
      children: [
        Icon(Icons.contrast_rounded, size: 18, color: c.acid),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            tr('Theme'),
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: c.ink,
            ),
          ),
        ),
        ValueListenableBuilder<ThemeMode>(
          valueListenable: clcThemeMode,
          builder: (context, mode, _) {
            final dark = mode != ThemeMode.light;
            return Container(
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                color: c.bg,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: c.border),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _themeOption(
                    c,
                    key: const ValueKey('theme-dark'),
                    label: tr('Dark'),
                    icon: Icons.dark_mode_rounded,
                    selected: dark,
                    onTap: () {
                      setClcThemeMode(ThemeMode.dark);
                      setState(() {});
                    },
                  ),
                  _themeOption(
                    c,
                    key: const ValueKey('theme-light'),
                    label: tr('Light'),
                    icon: Icons.light_mode_rounded,
                    selected: !dark,
                    onTap: () {
                      setClcThemeMode(ThemeMode.light);
                      setState(() {});
                    },
                  ),
                ],
              ),
            );
          },
        ),
      ],
    ),
  );

  Widget _themeOption(
    ClcColors c, {
    required Key key,
    required String label,
    required IconData icon,
    required bool selected,
    required VoidCallback onTap,
  }) => Material(
    key: key,
    color: selected ? c.acid : Colors.transparent,
    borderRadius: BorderRadius.circular(7),
    child: InkWell(
      borderRadius: BorderRadius.circular(7),
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 170),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(7),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: selected ? c.acidInk : c.muted),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: selected ? c.acidInk : c.muted,
              ),
            ),
          ],
        ),
      ),
    ),
  );

  /// AM's settings row for the default layer duration.
  Widget _durationRow() {
    final secs = defaultLayerDuration.value ~/ 1000;
    return _menuRow<int>(
      tr('Default Layer Duration'),
      '${secs}s',
      [for (final s in _durations) (s, '${s}s')],
      secs,
      (picked) => setState(() => defaultLayerDuration.set(picked * 1000)),
      valueWidth: 76,
    );
  }

  Widget _section(ClcColors c, String label) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 16, 4, 7),
    child: ClcEyebrow(tr(label), color: c.faint),
  );

  Widget _row(
    BuildContext context,
    ClcColors c,
    IconData icon,
    String label,
    VoidCallback onTap,
  ) => Padding(
    padding: const EdgeInsets.only(top: 7),
    child: Material(
      color: c.surfaceRaised,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () {
          Navigator.of(context).pop(); // Close the drawer first.
          onTap();
        },
        child: Container(
          height: 46,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.border),
          ),
          child: Row(
            children: [
              Icon(icon, size: 18, color: c.muted),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: c.ink,
                  ),
                ),
              ),
              Icon(Icons.chevron_right_rounded, size: 18, color: c.faint),
            ],
          ),
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final nav = Navigator.of(context);
    final c = context.clc;
    return Drawer(
      width: 300,
      backgroundColor: c.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.horizontal(right: Radius.circular(24)),
        side: BorderSide(color: c.borderStrong),
      ),
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 14, 10, 10),
              child: Row(
                children: [
                  const Expanded(
                    child: ClcBrand(logoSize: 34, fontSize: 22),
                  ),
                  IconButton(
                    tooltip: tr('Close'),
                    onPressed: () => Navigator.of(context).pop(),
                    icon: Icon(Icons.close_rounded, size: 21, color: c.muted),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
              child: Row(
                children: [
                  ClcEyebrow(tr('Settings'), color: c.acid),
                  const SizedBox(width: 10),
                  Expanded(child: Divider(color: c.border)),
                  const SizedBox(width: 10),
                  Text(
                    'v$appVersion',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: c.faint,
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                children: [
                  _section(c, 'Appearance'),
                  _themeRow(c),
                  const SizedBox(height: 7),
                  _durationRow(),
                  const SizedBox(height: 7),
                  _menuRow(
                    tr('Language'),
                    appIndonesian.value ? 'Indonesia' : 'English',
                    const [(false, 'English'), (true, 'Indonesia')],
                    appIndonesian.value,
                    setIndonesian,
                  ),
                  _section(c, 'Projects'),
                  _row(
                    context,
                    c,
                    Icons.folder_outlined,
                    tr('Storage'),
                    () => _diskPage(nav, (s) => StoragePage(store: s)),
                  ),
                  _row(
                    context,
                    c,
                    Icons.settings_backup_restore_rounded,
                    tr('Backup & Restore'),
                    () => _diskPage(
                      nav,
                      (s) =>
                          BackupPage(store: s, onRestored: widget.onRestored),
                    ),
                  ),
                  _row(
                    context,
                    c,
                    Icons.text_fields_rounded,
                    tr('Fonts'),
                    () => nav.push(
                      MaterialPageRoute<void>(
                        builder: (_) => const FontsPage(),
                      ),
                    ),
                  ),
                  _row(
                    context,
                    c,
                    Icons.insights_rounded,
                    tr('Usage Stats'),
                    () => _diskPage(nav, (s) => UsageStatsPage(store: s)),
                  ),
                  _section(c, 'App'),
                  _row(
                    context,
                    c,
                    Icons.bug_report_outlined,
                    tr('Error Log'),
                    () => nav.push(
                      MaterialPageRoute<void>(
                        builder: (_) => const ErrorLogPage(),
                      ),
                    ),
                  ),
                  _row(
                    context,
                    c,
                    Icons.system_update_alt_rounded,
                    tr('Check for Updates'),
                    () => nav.push(
                      MaterialPageRoute<void>(
                        builder: (_) => const UpdatePage(),
                      ),
                    ),
                  ),
                  _row(
                    context,
                    c,
                    Icons.info_outline_rounded,
                    tr('About'),
                    () => nav.push(
                      MaterialPageRoute<void>(
                        builder: (_) => const AboutPage(),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
              child: Row(
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      color: c.acid,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 7),
                  Flexible(
                    child: Text(
                      'CatsLoveCut Neon Studio',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.4,
                        color: c.faint,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// CatsLoveCut's About page: the brand, the version, and the platform details the app can
/// read without AM's servers.
class AboutPage extends StatefulWidget {
  const AboutPage({super.key});

  @override
  State<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends State<AboutPage> {
  Map<String, Object?>? _info;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (!Platform.isAndroid) {
      _info = {'system': Platform.operatingSystemVersion};
      return;
    }
    const MethodChannel('motive/media')
        .invokeMapMethod<String, Object?>('about')
        .then(
          (m) => mounted ? setState(() => _info = m ?? {}) : null,
          onError: (Object e) =>
              mounted ? setState(() => _error = 'Not available: $e') : null,
        );
  }

  @override
  Widget build(BuildContext context) {
    final c = context.clc;
    final i = _info;
    String bytes(String free, String total) =>
        i?[free] is int && i?[total] is int
        ? '${sizeLabel(i![free] as int)} available / ${sizeLabel(i[total] as int)} total'
        : '';
    final rows = [
      ('Version', (i?['version'] as String?)?.trim().isNotEmpty == true
          ? i!['version'] as String
          : appVersion),
      ('Device', i?['device'] as String? ?? ''),
      ('System', i?['system'] as String? ?? ''),
      ('RAM', bytes('ramFree', 'ramTotal')),
      ('Storage', bytes('storageFree', 'storageTotal')),
      (
        'Languages',
        ui.PlatformDispatcher.instance.locales
            .map((l) => l.toLanguageTag())
            .join(','),
      ),
    ].where((r) => r.$2.isNotEmpty).toList();
    return PhoneWidth(
      child: Theme(
        data: clcThemeData(c),
        child: Scaffold(
          backgroundColor: c.bg,
          body: ClcGridBackground(
            child: SafeArea(
              child: Column(
                children: [
                  Container(
                    height: 60,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    decoration: BoxDecoration(
                      border: Border(bottom: BorderSide(color: c.border)),
                    ),
                    child: Row(
                      children: [
                        IconButton(
                          tooltip: 'Back',
                          onPressed: () => Navigator.of(context).pop(),
                          icon: Icon(
                            Icons.arrow_back_rounded,
                            color: c.ink,
                          ),
                        ),
                        const SizedBox(width: 4),
                        Text(
                          tr('About'),
                          style: _sg(19, _b, 24, color: c.ink),
                        ),
                        const Spacer(),
                        ClcEyebrow('CatsLoveCut', color: c.faint),
                      ],
                    ),
                  ),
                  Expanded(
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(20, 28, 20, 28),
                      children: [
                        Center(
                          child: Container(
                            width: 112,
                            height: 112,
                            decoration: BoxDecoration(
                              color: c.surface,
                              borderRadius: BorderRadius.circular(32),
                              border: Border.all(color: c.borderStrong),
                              boxShadow: [
                                BoxShadow(
                                  color: c.halo.withValues(alpha: 0.30),
                                  blurRadius: 36,
                                  spreadRadius: 1,
                                ),
                              ],
                            ),
                            alignment: Alignment.center,
                            child: const ClcLogo(size: 70),
                          ),
                        ),
                        const SizedBox(height: 20),
                        Center(
                          child: Text(
                            'CatsLoveCut',
                            style: _sg(
                              30,
                              _b,
                              36,
                              color: c.ink,
                              letterSpacing: -0.9,
                            ),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Center(
                          child: Text(
                            tr('Neon video & motion studio'),
                            style: _sg(13, _r, 18, color: c.muted),
                          ),
                        ),
                        const SizedBox(height: 28),
                        if (i == null && _error == null)
                          Center(
                            child: CircularProgressIndicator(color: c.acid),
                          )
                        else if (_error != null)
                          Text(
                            _error!,
                            style: TextStyle(color: c.danger, fontSize: 13),
                          )
                        else
                          Container(
                            decoration: BoxDecoration(
                              color: c.surface,
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(color: c.border),
                            ),
                            padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                            child: Column(
                              children: [
                                for (final (index, (label, value))
                                    in rows.indexed) ...[
                                  if (index > 0) Divider(color: c.border),
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 12,
                                    ),
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        SizedBox(
                                          width: 86,
                                          child: Text(
                                            tr(label),
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w600,
                                              color: c.muted,
                                            ),
                                          ),
                                        ),
                                        Expanded(
                                          child: Text(
                                            value,
                                            textAlign: TextAlign.right,
                                            style: TextStyle(
                                              fontSize: label == 'Version'
                                                  ? 14
                                                  : 12.5,
                                              fontWeight: label == 'Version'
                                                  ? FontWeight.w700
                                                  : FontWeight.w500,
                                              color: c.ink,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        const SizedBox(height: 20),
                        Center(
                          child: Text(
                            tr('Made with Space Grotesk and a little neon.'),
                            textAlign: TextAlign.center,
                            style: _sg(11.5, _r, 16, color: c.faint),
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
    );
  }
}

/// Import: paste a link to an .xml or .amproj file, or choose one on the phone. Pops the link,
/// [file], or null.
class _ImportDialog extends StatefulWidget {
  const _ImportDialog();

  static const file = '\u0000file';

  @override
  State<_ImportDialog> createState() => _ImportDialogState();
}

class _ImportDialogState extends State<_ImportDialog> {
  final _link = TextEditingController();

  @override
  void dispose() {
    _link.dispose();
    super.dispose();
  }

  void _go() {
    final url = _link.text.trim();
    if (url.isNotEmpty) Navigator.of(context).pop(url);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.clc;
    return AlertDialog(
      backgroundColor: c.surfaceRaised,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(color: c.borderStrong),
      ),
      title: Text(
        tr('Import project'),
        style: TextStyle(
          fontFamily: 'SpaceGrotesk',
          fontSize: 19,
          fontWeight: FontWeight.w700,
          color: c.ink,
        ),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Paste a link to a project package (.amproj) or an XML export, or choose a '
            'file on this phone.',
            style: _sg(13.5, _r, 19, color: c.muted),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _link,
            autofocus: true,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.go,
            onSubmitted: (_) => _go(),
            onChanged: (_) => setState(() {}),
            style: _sg(14.5, _r, 20, color: c.ink),
            decoration: InputDecoration(
              hintText: 'https://',
              isDense: true,
              prefixIcon: Icon(Icons.link_rounded, size: 19, color: c.muted),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(_ImportDialog.file),
          style: TextButton.styleFrom(foregroundColor: c.ink),
          child: const Text('Choose File'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          style: TextButton.styleFrom(foregroundColor: c.muted),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _link.text.trim().isEmpty ? null : _go,
          style: FilledButton.styleFrom(
            minimumSize: const Size(0, 40),
            padding: const EdgeInsets.symmetric(horizontal: 16),
          ),
          child: Text(tr('Import')),
        ),
      ],
    );
  }
}

/// How far a link's download is: the bytes so far against the size, and a bar (moving on its
/// own when the server gives no size).
class _DownloadBar extends StatelessWidget {
  const _DownloadBar({required this.got, required this.total});

  final int got;
  final int? total;

  @override
  Widget build(BuildContext context) {
    final total = this.total;
    final value = total == null || total == 0 ? null : got / total;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _BodyText(
          total == null
              ? 'Downloadingâ€¦ ${sizeLabel(got)}'
              : 'Downloadingâ€¦ ${sizeLabel(got)} / ${sizeLabel(total)}',
        ),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(3),
          child: LinearProgressIndicator(
            value: value,
            minHeight: 6,
            semanticsLabel: 'Download progress',
          ),
        ),
      ],
    );
  }
}
