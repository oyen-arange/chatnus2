// Platform file access stays behind this interface (AGENTS.md rule 8).
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';

import 'am_render.dart';

/// Same limit as am_core's parser (core/src/lib.rs MAX_BYTES), checked before reading.
const maxProjectBytes = 20 * 1024 * 1024;

class PickedProject {
  PickedProject(this.name, this.bytes, {this.mediaDir, this.more = const []});
  final String name;

  /// The project XML.
  final Uint8List bytes;

  /// A package's other projects, which share its media (AM imports them all).
  final List<Uint8List> more;

  /// The folder a package's media were unpacked to; null for a plain XML export.
  final String? mediaDir;
}

class ProjectTooLarge implements Exception {
  ProjectTooLarge(this.bytes);
  final int bytes;
  @override
  String toString() => 'File is $bytes bytes; the limit is $maxProjectBytes.';
}

abstract interface class ProjectSource {
  /// Let the user choose a project file and read it. Null if they cancel.
  /// The source file is only read, never written.
  Future<PickedProject?> pick();

  /// Downloads the XML export or project package [url] leads to, telling [onProgress] the
  /// bytes received and the size, null when the server does not say.
  Future<PickedProject> link(
    String url, {
    void Function(int received, int? total)? onProgress,
  });
}

/// Why a link cannot be imported, in words for the user.
class LinkFailure implements Exception {
  LinkFailure(this.message);
  final String message;
  @override
  String toString() => message;
}

/// [url] as a link to the file itself: Google Drive and Dropbox share pages become their
/// download links. Throws [LinkFailure] for links CatsLoveCut cannot follow.
Uri directLink(String url) {
  final u = Uri.tryParse(url.trim());
  if (u == null ||
      !(u.scheme == 'https' || u.scheme == 'http') ||
      u.host.isEmpty) {
    throw LinkFailure('Not a web link: $url');
  }
  // An AM share page names the package AM uploaded to its public storage; download that.
  final share = RegExp(
    r'^/am/share/u/([A-Za-z0-9_-]{1,128})/p/([A-Za-z0-9_-]{1,128})/?$',
  ).firstMatch(u.path);
  if (u.host.endsWith('alightcreative.com') && u.path.startsWith('/am/share')) {
    if (share == null) {
      throw LinkFailure('Not an Alight Motion project link: $url');
    }
    return Uri.parse(
      'https://firebasestorage.googleapis.com/v0/b/alight-creative.appspot.com/o/'
      'share%2Fu%2F${share.group(1)}%2Fp%2F${share.group(2)}%2Fprojectfiles.zip?alt=media',
    );
  }
  if (amShortLinks.contains(u.host)) return u.replace(scheme: 'https');
  if (u.host == 'drive.google.com') {
    final id =
        RegExp(r'/file/d/([^/]+)').firstMatch(u.path)?.group(1) ??
        u.queryParameters['id'];
    if (id != null) {
      return Uri.https('drive.google.com', '/uc', {
        'export': 'download',
        'id': id,
      });
    }
  }
  if (u.host.endsWith('dropbox.com')) {
    return u.replace(queryParameters: {...u.queryParameters, 'dl': '1'});
  }
  return u;
}

/// AM's short links redirect to an alightcreative.com share page.
const amShortLinks = {
  'alight.link',
  'alight.page.link',
  'alightcreative.page.link',
  'alight.to',
};

/// Packages are capped too, so a wrong link cannot fill the phone.
const maxPackageBytes = 2 * 1024 * 1024 * 1024;

/// System document picker: Storage Access Framework on Android, document picker on iOS.
class FilePickerSource implements ProjectSource {
  @override
  Future<PickedProject?> pick() async {
    // Any type: exports shared through chat apps do not always carry an XML MIME type.
    // The parser rejects files that are not XML.
    final file = await FilePicker.pickFile();
    if (file == null) return null;
    if (file.name.toLowerCase().endsWith('.amproj')) return _unpack(file);
    final length = await file.length();
    if (length != null && length > maxProjectBytes) {
      throw ProjectTooLarge(length);
    }
    return PickedProject(file.name, await file.readAsBytes());
  }

  /// A project package carries its media, so it is not held to [maxProjectBytes]; its XML is.
  /// Only the latest package stays unpacked.
  Future<PickedProject> _unpack(PlatformFile file) =>
      _unpackStream(file.name, file.readAsByteStream());

  @override
  Future<PickedProject> link(
    String url, {
    void Function(int received, int? total)? onProgress,
  }) async {
    var uri = directLink(url);
    final c = HttpClient();
    try {
      if (amShortLinks.contains(uri.host)) {
        final r = await (await c.getUrl(uri)).close();
        await r.drain<void>();
        final to = r.redirects.isEmpty ? null : r.redirects.last.location;
        final page = to == null ? null : uri.resolveUri(to);
        if (page == null || !page.path.startsWith('/am/share')) {
          throw LinkFailure(
            'This Alight Motion link does not lead to a shared project.',
          );
        }
        uri = directLink(page.toString());
      }
      final r = await (await c.getUrl(uri)).close();
      if (r.statusCode != 200) {
        throw LinkFailure('The link answered HTTP ${r.statusCode}.');
      }
      if (r.contentLength > maxPackageBytes) {
        throw LinkFailure('The file is larger than 2 GB.');
      }
      // To a file, not memory: a package can be large.
      final tmp = File(
        '${(await getTemporaryDirectory()).path}/link-${DateTime.now().microsecondsSinceEpoch}',
      );
      try {
        final sink = tmp.openWrite();
        var got = 0;
        final total = r.contentLength < 0 ? null : r.contentLength;
        onProgress?.call(0, total);
        try {
          await for (final chunk in r) {
            got += chunk.length;
            onProgress?.call(got, total);
            if (got > maxPackageBytes) {
              throw LinkFailure('The file is larger than 2 GB.');
            }
            sink.add(chunk);
          }
        } finally {
          await sink.close();
        }
        final name = _fileName(r, uri);
        final raf = await tmp.open();
        final head = await raf.read(512);
        await raf.close();
        // A package is a zip (PK); an export is XML. Anything else is a web page.
        if (head.length > 4 && head[0] == 0x50 && head[1] == 0x4b) {
          return await _unpackStream(
            name.endsWith('.amproj') ? name : '$name.amproj',
            tmp.openRead(),
          );
        }
        final text = String.fromCharCodes(head).trimLeft().toLowerCase();
        if (text.startsWith('<?xml') || text.startsWith('<scene')) {
          if (got > maxProjectBytes) throw ProjectTooLarge(got);
          return PickedProject(
            name.endsWith('.xml') ? name : '$name.xml',
            await tmp.readAsBytes(),
          );
        }
      } finally {
        if (tmp.existsSync()) await tmp.delete();
      }
      throw LinkFailure(
        'The link leads to a web page, not to an .xml or .amproj file. Use a direct '
        'download link.',
      );
    } on SocketException catch (e) {
      throw LinkFailure('Could not reach ${uri.host}: ${e.message}');
    } finally {
      c.close();
    }
  }

  static String _fileName(HttpClientResponse r, Uri uri) {
    final cd = r.headers.value('content-disposition') ?? '';
    final m = RegExp("filename\\*?=(?:UTF-8'')?\"?([^\";]+)\"?").firstMatch(cd);
    if (m != null) return Uri.decodeComponent(m.group(1)!);
    final last = uri.pathSegments.where((s) => s.isNotEmpty).lastOrNull;
    return last ?? 'project';
  }

  /// Only the latest package stays unpacked.
  static Future<PickedProject> _unpackStream(
    String name,
    Stream<List<int>> data,
  ) async {
    final root = Directory('${(await getTemporaryDirectory()).path}/packages');
    if (root.existsSync()) await root.delete(recursive: true);
    final dir = Directory(
      '${root.path}/${DateTime.now().millisecondsSinceEpoch}',
    );
    await dir.create(recursive: true);
    final copy = File('${dir.path}/package.amproj');
    final sink = copy.openWrite();
    await sink.addStream(data);
    await sink.close();
    final media = '${dir.path}/media';
    final xmls = await unpackPackage(copy.path, media);
    await copy.delete();
    return PickedProject(
      name,
      xmls.first,
      mediaDir: media,
      more: xmls.sublist(1),
    );
  }
}

/// [name] made fit for a file name. Titles such as `Clip 9:16` hold characters Windows refuses,
/// and it drops a space or dot at the end.
String safeFileName(String name, {bool? windows}) =>
    windows ?? Platform.isWindows
    ? name
          .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_')
          .replaceFirst(RegExp(r'[. ]+$'), '')
    : name.replaceAll('/', '_');

/// Asks where to store [bytes] with the system save dialog; false if the user cancels.
/// A new file is always created, so the opened project is never overwritten.
Future<bool> saveProject(String name, Uint8List bytes) async =>
    await FilePicker.saveFile(
      fileName: safeFileName(name),
      bytes: bytes,
      mimeType: 'text/xml',
    ) !=
    null;
