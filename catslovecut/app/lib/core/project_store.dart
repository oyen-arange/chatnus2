// The user's projects on the phone, as AM keeps them: one folder each under the app's documents.
import 'dart:io';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';

import 'am_render.dart' show dedupeMedia, linkMedia;
import 'project_source.dart';

/// One stored project.
class StoredProject {
  StoredProject(this.id, {this.mediaDir, DateTime? modified})
    : modified = modified ?? DateTime.now();

  final String id;

  /// When the project file was last written; AM sorts and dates the list by it.
  final DateTime modified;

  /// The package's media, unpacked; null for a project without any.
  final String? mediaDir;

  @override
  bool operator ==(Object other) => other is StoredProject && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

abstract interface class ProjectStore {
  /// Every stored project, the last changed first.
  Future<List<StoredProject>> list();

  /// Keeps a picked or new project as a new one; a package's media move in with it.
  Future<StoredProject> add(PickedProject picked);

  Future<Uint8List> read(StoredProject p);

  /// Replaces the project's XML.
  Future<void> write(StoredProject p, Uint8List bytes);

  Future<void> delete(StoredProject p);

  /// A new project holding [xml] and a copy of [p]'s media, as AM's Duplicate.
  Future<StoredProject> duplicate(StoredProject p, Uint8List xml);

  /// The card picture kept for the project as a PNG; null once the project has changed.
  Future<Uint8List?> thumbnail(StoredProject p);

  Future<void> keepThumbnail(StoredProject p, Uint8List png);

  /// CatsLoveCut's version history (not in AM): when each kept earlier copy of the project's XML
  /// was taken, the newest first.
  Future<List<DateTime>> versions(StoredProject p);

  /// Puts the copy taken at [version] back, after keeping the current XML as a version too.
  Future<void> restore(StoredProject p, DateTime version);
}

/// How often [DiskProjectStore.write] keeps the old XML, and how many copies it keeps.
const versionEvery = Duration(minutes: 5);
const versionsKept = 20;

/// Projects as folders: `project.xml`, and `media/` when it came from a package.
class DiskProjectStore implements ProjectStore {
  DiskProjectStore(this.root);

  final Directory root;

  /// Where media files live once, linked from the projects' `media/` folders.
  String get pool => '${root.parent.path}/media_pool';

  /// Also pools the media of older projects, copied before they were linked, and drops pooled
  /// files no project uses; in the background, as it reads every new file once.
  static Future<ProjectStore> open() async {
    final docs = (await getApplicationDocumentsDirectory()).path;
    // A computer's Documents belongs to every app, so CatsLoveCut keeps to a folder of its own there.
    final desk = !Platform.isAndroid && !Platform.isIOS;
    final store = DiskProjectStore(
      Directory(desk ? '$docs/CatsLoveCut/projects' : '$docs/projects'),
    );
    if (desk) await store.adopt(Directory('$docs/projects'));
    if (store.root.existsSync()) {
      dedupeMedia(store.root.path, store.pool).ignore();
    }
    return store;
  }

  /// Moves in the projects that builds before 0.1.0 kept in [old], with their pooled media, and
  /// touches nothing else there. The media go first: a move cut short goes on at the next launch,
  /// before any clean-up can take them for unused.
  Future<void> adopt(Directory old) async {
    if (!old.existsSync()) return;
    String name(FileSystemEntity e) =>
        e.path.split(Platform.pathSeparator).last;
    final mine = old
        .listSync()
        .whereType<Directory>()
        .where(
          (d) =>
              RegExp(r'^\d{16}$').hasMatch(name(d)) &&
              File('${d.path}/project.xml').existsSync(),
        )
        .toList();
    if (mine.isEmpty) return;
    await root.create(recursive: true);
    final oldPool = Directory('${old.parent.path}/media_pool');
    if (oldPool.existsSync()) {
      await Directory(pool).create();
      for (final f in oldPool.listSync().whereType<File>()) {
        if (RegExp(r'^[0-9a-f]{16}-\d+(\.|$)').hasMatch(name(f))) {
          await f.rename('$pool/${name(f)}');
        }
      }
    }
    for (final d in mine) {
      await d.rename('${root.path}/${name(d)}');
    }
    // Repairs the links, which may name the old folder.
    await dedupeMedia(root.path, pool);
  }

  Directory _dir(StoredProject p) => Directory('${root.path}/${p.id}');
  File _xml(String id) => File('${root.path}/$id/project.xml');
  File _thumb(String id) => File('${root.path}/$id/card.png');
  Directory _versions(String id) => Directory('${root.path}/$id/versions');
  File _version(String id, DateTime at) =>
      File('${_versions(id).path}/${at.millisecondsSinceEpoch}.xml');

  // The folder may not exist yet: it is made when media is first added.
  StoredProject _project(String id) => StoredProject(
    id,
    mediaDir: '${root.path}/$id/media',
    modified: _xml(id).existsSync() ? _xml(id).lastModifiedSync() : null,
  );

  @override
  Future<List<StoredProject>> list() async {
    if (!root.existsSync()) return [];
    final ids = [
      for (final d in root.listSync().whereType<Directory>())
        d.path.split(Platform.pathSeparator).last,
    ].where((id) => _xml(id).existsSync()).toList();
    final all = [for (final id in ids) _project(id)];
    all.sort((a, b) => b.modified.compareTo(a.modified));
    return all;
  }

  Future<String> _newId() async {
    var n = DateTime.now().microsecondsSinceEpoch;
    while (Directory('${root.path}/$n').existsSync()) {
      n++;
    }
    await Directory('${root.path}/$n').create(recursive: true);
    return '$n';
  }

  @override
  Future<StoredProject> add(PickedProject picked) async {
    final id = await _newId();
    final media = picked.mediaDir;
    if (media != null && Directory(media).existsSync()) {
      await _move(Directory(media), Directory('${root.path}/$id/media'));
    }
    await _xml(id).writeAsBytes(picked.bytes, flush: true);
    return _project(id);
  }

  @override
  Future<Uint8List> read(StoredProject p) => _xml(p.id).readAsBytes();

  /// A crash midway leaves the old file whole.
  @override
  Future<void> write(StoredProject p, Uint8List bytes) async {
    // Every edit saves; one copy per [versionEvery] keeps the history short and useful.
    final last = (await versions(p)).firstOrNull;
    if (last == null || DateTime.now().difference(last) >= versionEvery) {
      await _keepVersion(p);
    }
    final tmp = File('${_xml(p.id).path}.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(_xml(p.id).path);
    // The kept picture shows the old project.
    if (_thumb(p.id).existsSync()) await _thumb(p.id).delete();
  }

  @override
  Future<Uint8List?> thumbnail(StoredProject p) async =>
      _thumb(p.id).existsSync() ? _thumb(p.id).readAsBytes() : null;

  @override
  Future<void> keepThumbnail(StoredProject p, Uint8List png) =>
      _thumb(p.id).writeAsBytes(png, flush: true);

  @override
  Future<void> delete(StoredProject p) => _dir(p).delete(recursive: true);

  @override
  Future<List<DateTime>> versions(StoredProject p) async {
    final dir = _versions(p.id);
    if (!dir.existsSync()) return [];
    final out = [
      for (final f in dir.listSync().whereType<File>())
        if (int.tryParse(f.uri.pathSegments.last.replaceAll('.xml', ''))
            case final ms?)
          DateTime.fromMillisecondsSinceEpoch(ms),
    ]..sort((a, b) => b.compareTo(a));
    return out;
  }

  @override
  Future<void> restore(StoredProject p, DateTime version) async {
    final bytes = await _version(p.id, version).readAsBytes();
    await _keepVersion(p);
    final tmp = File('${_xml(p.id).path}.tmp');
    await tmp.writeAsBytes(bytes, flush: true);
    await tmp.rename(_xml(p.id).path);
    if (_thumb(p.id).existsSync()) await _thumb(p.id).delete();
  }

  /// Copies the current XML into `versions/` and drops the oldest past [versionsKept].
  // shortcut: a version names media by its project path; media a later edit stopped using can
  // be gone from the pool after a cleanup, and then shows as missing once restored.
  Future<void> _keepVersion(StoredProject p) async {
    if (!_xml(p.id).existsSync()) return;
    await _versions(p.id).create(recursive: true);
    var at = DateTime.now();
    while (_version(p.id, at).existsSync()) {
      at = at.add(const Duration(milliseconds: 1));
    }
    await _xml(p.id).copy(_version(p.id, at).path);
    for (final old in (await versions(p)).skip(versionsKept)) {
      await _version(p.id, old).delete();
    }
  }

  @override
  Future<StoredProject> duplicate(StoredProject p, Uint8List xml) async {
    final id = await _newId();
    final media = Directory(p.mediaDir!);
    if (media.existsSync()) {
      await for (final e in media.list(recursive: true)) {
        final rel = e.path.substring(media.path.length);
        if (e is File) {
          await linkMedia(e.path, '${root.path}/$id/media$rel', pool);
        }
      }
    }
    await _xml(id).writeAsBytes(xml, flush: true);
    return _project(id);
  }

  /// Rename when both sit on one file system, as cache and documents do on a phone; else copy.
  static Future<void> _move(Directory from, Directory to) async {
    try {
      await from.rename(to.path);
    } on FileSystemException {
      await for (final e in from.list(recursive: true)) {
        final rel = e.path.substring(from.path.length);
        if (e is Directory) {
          await Directory('${to.path}$rel').create(recursive: true);
        } else if (e is File) {
          await File('${to.path}$rel').parent.create(recursive: true);
          await e.copy('${to.path}$rel');
        }
      }
      await from.delete(recursive: true);
    }
  }
}
