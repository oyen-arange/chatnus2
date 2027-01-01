import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';

import 'am_editor_bars.dart';
import 'am_ui.dart';
import 'export_page.dart' show sizeLabel;
import 'rendered_video.dart';

/// The type CatsLoveCut gives an `.amproj`; AM takes any type for a file with that ending.
const amprojMime = 'application/octet-stream';

abstract final class _C {
  static const ht = Color(0xff1e2239);
  static const s5 = Color(0xff53565e);
}

/// Shows [file] on [ExportResultPage]: Save puts it in the gallery (on a desk, a folder the
/// person picks) and Share opens the share sheet (on a desk, the file manager).
Future<void> showExportResult(
  BuildContext context,
  File file, {
  required String mime,
}) async {
  const media = MethodChannel('motive/media');
  final desktop = Platform.isMacOS || Platform.isWindows || Platform.isLinux;
  final name = file.uri.pathSegments.last;
  await Navigator.of(context).push<void>(
    MaterialPageRoute(
      builder: (_) => ExportResultPage(
        file: file,
        mime: mime,
        onSave: () async {
          // A desk has no gallery: the file goes to a folder the person picks.
          if (desktop) {
            final dir = await FilePicker.pickDirectory(
              dialogTitle: 'Save $name to',
            );
            if (dir == null) return null;
            await file.copy('${dir.toFilePath()}/$name');
            return dir.toFilePath();
          }
          final where = await media.invokeMethod<String>('saveMedia', {
            'path': file.path,
            'name': name,
            'mime': mime,
          });
          // Photos, or Files for what Photos does not take; null when cancelled there.
          if (Platform.isIOS) return where;
          return switch (mime) {
            'video/mp4' => 'Movies/CatsLoveCut',
            'application/zip' || amprojMime => 'Download/CatsLoveCut',
            _ => 'Pictures/CatsLoveCut',
          };
        },
        // A desk shows the file in its file manager, to drag or send from there.
        onShare: () => desktop
            ? Process.run(
                Platform.isMacOS
                    ? 'open'
                    : Platform.isWindows
                    ? 'explorer'
                    : 'xdg-open',
                Platform.isMacOS
                    ? ['-R', file.path]
                    : Platform.isWindows
                    ? ['/select,', file.path.replaceAll('/', r'\')]
                    : [file.parent.path],
              )
            : media.invokeMethod<void>('share', {
                'path': file.path,
                // AM's importer takes a package only as application/zip.
                'mime': mime == amprojMime ? 'application/zip' : mime,
              }),
      ),
    ),
  );
}

/// AM's export preview (activity_export_preview.xml): the exported file, played or shown, with
/// Save, Share and Close. Nothing reaches the gallery until Save is tapped.
class ExportResultPage extends StatefulWidget {
  const ExportResultPage({
    super.key,
    required this.file,
    required this.mime,
    required this.onSave,
    required this.onShare,
  });

  final File file;

  /// video/mp4 plays, [amprojMime] (a project package) shows its name and size, application/zip (an image sequence) shows its frames one at a time,
  /// and anything else is shown as an image (a GIF animates).
  final String mime;

  bool get video => mime == 'video/mp4';

  /// Stores the file in the gallery and returns where, for the message.
  /// Where the file went; null when the person cancelled.
  final Future<String?> Function() onSave;
  final Future<void> Function() onShare;

  @override
  State<ExportResultPage> createState() => _ExportResultPageState();
}

class _ExportResultPageState extends State<ExportResultPage> {
  VideoPlayerController? _player;
  String? _playError;
  bool _saving = false, _saved = false;

  @override
  void initState() {
    super.initState();
    if (widget.video) {
      final p = Platform.isWindows
          ? RenderedVideoController(widget.file)
          : VideoPlayerController.file(widget.file);
      _player = p;
      p.initialize().then(
        (_) {
          if (mounted) setState(() {});
        },
        onError: (Object e) {
          if (mounted) setState(() => _playError = 'Cannot play the video: $e');
        },
      );
      p.addListener(() {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  void dispose() {
    _player?.dispose();
    super.dispose();
  }

  void _message(String text) => showAmToast(context, text);

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      final where = await widget.onSave();
      if (where == null) return;
      if (mounted) setState(() => _saved = true);
      _message('Saved to $where');
    } catch (e) {
      _message('Could not save: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _share() async {
    try {
      await widget.onShare();
    } catch (e) {
      _message('Could not share: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return PhoneWidth(
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light,
        child: Scaffold(
          backgroundColor: _C.ht,
          body: SafeArea(
            child: Column(
              children: [
                SizedBox(
                  height: 42,
                  child: Center(
                    child: Text(
                      switch (widget.mime) {
                        'video/mp4' => 'Share Video',
                        'image/gif' => 'Share Gif',
                        'application/zip' => 'Share Image Sequence',
                        amprojMime => 'Share Project Package',
                        _ => 'Share',
                      },
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: AmColors.w1,
                      ),
                    ),
                  ),
                ),
                Expanded(
                  child: ColoredBox(
                    color: AmColors.a11,
                    child: switch (widget.mime) {
                      'video/mp4' => _videoPreview(),
                      'application/zip' => _ZipFrames(widget.file),
                      amprojMime => _packagePreview(),
                      _ => _imagePreview(),
                    },
                  ),
                ),
                // AM gives this 30% of the height; its own height keeps short screens from clipping.
                Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: _Button(
                              icon: _saving
                                  ? const SizedBox.square(
                                      dimension: 20,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: AmColors.w1,
                                      ),
                                    )
                                  : const AmIcon(
                                      'ic_share_download_wh',
                                      width: 20,
                                      height: 20,
                                      color: AmColors.w1,
                                    ),
                              label: _saved ? 'Saved' : 'Save',
                              onTap: _saving || _saved ? null : _save,
                            ),
                          ),
                          const SizedBox(width: 18),
                          Expanded(
                            child: _Button(
                              icon: const AmIcon(
                                'ic_share',
                                width: 20,
                                height: 20,
                                color: AmColors.w1,
                              ),
                              label: 'Share',
                              onTap: _share,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 15),
                      TextButton(
                        onPressed: () => Navigator.of(context).pop(),
                        style: TextButton.styleFrom(
                          foregroundColor: AmColors.w1,
                          minimumSize: const Size(120, 57),
                        ),
                        child: const Text('CLOSE'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _packagePreview() => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const AmIcon(
          'ic_export_package',
          width: 72,
          height: 72,
          color: AmColors.w1,
        ),
        const SizedBox(height: 16),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Text(
            widget.file.uri.pathSegments.last,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 16, color: AmColors.w1),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          sizeLabel(widget.file.lengthSync()),
          style: const TextStyle(fontSize: 14, color: AmColors.w1),
        ),
      ],
    ),
  );

  Widget _imagePreview() => Padding(
    padding: const EdgeInsets.all(20),
    child: Center(child: Image.file(widget.file, fit: BoxFit.contain)),
  );

  Future<void> _togglePlay() async {
    final p = _player!;
    final v = p.value;
    if (v.isPlaying) return p.pause();
    // Play again from the start once it has ended.
    if (v.isCompleted || v.position >= v.duration) {
      await p.seekTo(Duration.zero);
    }
    await p.play();
  }

  Widget _videoPreview() {
    final p = _player!;
    final v = p.value;
    final ms = v.duration.inMilliseconds;
    return Column(
      children: [
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(top: 20),
            child: Center(
              child: _playError != null
                  ? Text(
                      _playError!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: AmColors.w1),
                    )
                  : v.isInitialized
                  ? Semantics(
                      button: true,
                      label: v.isPlaying ? 'Pause' : 'Play',
                      child: GestureDetector(
                        onTap: _togglePlay,
                        child: AspectRatio(
                          aspectRatio: v.aspectRatio,
                          child: p is RenderedVideoController
                              ? ValueListenableBuilder(
                                  valueListenable: p.frame,
                                  builder: (_, image, _) =>
                                      RawImage(image: image, fit: BoxFit.fill),
                                )
                              : VideoPlayer(p),
                        ),
                      ),
                    )
                  : const CircularProgressIndicator(color: AmColors.y1),
            ),
          ),
        ),
        SizedBox(
          height: 62,
          child: Row(
            children: [
              SizedBox(
                width: 62,
                // A long press switches loop play, as on the editor's Play.
                child: AmIconButton(
                  icon: switch ((v.isPlaying, v.isLooping)) {
                    (true, true) => 'ic_autoreplay_pause',
                    (true, false) => 'ic_pause_white_24dp',
                    (false, true) => 'ac_ic_play_repeat',
                    (false, false) => 'ac_ic_play',
                  },
                  tooltip: v.isPlaying ? 'Pause' : 'Play',
                  color: AmColors.w1,
                  onPressed: v.isInitialized ? _togglePlay : null,
                  onLongPress: v.isInitialized
                      ? () {
                          HapticFeedback.mediumImpact();
                          p.setLooping(!v.isLooping);
                          _message(v.isLooping ? 'Loop off' : 'Loop on');
                        }
                      : null,
                ),
              ),
              Expanded(
                child: Slider(
                  value: ms > 0
                      ? v.position.inMilliseconds.clamp(0, ms).toDouble()
                      : 0,
                  max: ms > 0 ? ms.toDouble() : 1,
                  activeColor: AmColors.y1,
                  inactiveColor: _C.s5,
                  onChanged: ms > 0
                      ? (x) => p.seekTo(Duration(milliseconds: x.round()))
                      : null,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// AM's round_rect5dp_s9 button: an icon and a 17 sp label.
class _Button extends StatelessWidget {
  const _Button({required this.icon, required this.label, required this.onTap});

  final Widget icon;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: AmColors.s9,
    borderRadius: BorderRadius.circular(5),
    child: InkWell(
      borderRadius: BorderRadius.circular(5),
      onTap: onTap,
      child: Opacity(
        opacity: onTap == null ? 0.6 : 1,
        child: SizedBox(
          height: 57,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              icon,
              const SizedBox(width: 15),
              Text(
                label,
                style: const TextStyle(fontSize: 17, color: AmColors.w1),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// AM's export progress (export_progress_dialog.xml): the frame being exported, a Y1 bar with
/// its percentage, Cancel, and a warning to keep the app open.
class AmExportProgress extends StatelessWidget {
  const AmExportProgress({
    super.key,
    required this.frame,
    required this.progress,
    required this.left,
    required this.onCancel,
    this.title = 'Exporting Video',
  });

  /// "Exporting Video", "Exporting GIF" or "Exporting Image Sequence".
  final String title;

  /// AM's time left under the bar's right end; empty until the first estimate.
  final ValueListenable<String> left;

  /// The frame the export last wrote (the playhead's before the first).
  final ValueListenable<ui.Image?> frame;

  /// Frames written and frames in all.
  final ValueListenable<(int, int)> progress;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) => Material(
    type: MaterialType.transparency,
    child: SafeArea(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 30),
        child: Column(
          children: [
            const Spacer(flex: 3),
            ValueListenableBuilder<ui.Image?>(
              valueListenable: frame,
              builder: (_, image, _) => image == null
                  ? const SizedBox.shrink()
                  : Container(
                      constraints: const BoxConstraints(
                        maxWidth: 220,
                        maxHeight: 166,
                      ),
                      decoration: BoxDecoration(
                        border: Border.all(color: AmColors.s9, width: 4),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Opacity(
                        opacity: 0.4,
                        child: RawImage(image: image, fit: BoxFit.contain),
                      ),
                    ),
            ),
            const SizedBox(height: 30),
            Text(
              title,
              style: const TextStyle(fontSize: 18, color: AmColors.w1),
            ),
            const SizedBox(height: 15),
            ValueListenableBuilder<(int, int)>(
              valueListenable: progress,
              builder: (_, p, _) {
                final f = p.$2 > 0 ? p.$1 / p.$2 : 0.0;
                return SizedBox(
                  width: 220,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                          value: f,
                          minHeight: 7,
                          color: AmColors.y1,
                          backgroundColor: AmColors.s9,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Row(
                        children: [
                          Text(
                            '${(f * 100).round()}%',
                            style: const TextStyle(
                              fontSize: 13,
                              color: AmColors.w1,
                            ),
                          ),
                          const Spacer(),
                          ValueListenableBuilder<String>(
                            valueListenable: left,
                            builder: (_, text, _) => Text(
                              text,
                              style: const TextStyle(
                                fontSize: 13,
                                color: AmColors.w1,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                );
              },
            ),
            const Spacer(flex: 4),
            TextButton(
              onPressed: onCancel,
              style: TextButton.styleFrom(
                foregroundColor: AmColors.y1,
                minimumSize: const Size(96, 48),
                textStyle: const TextStyle(fontSize: 17),
              ),
              child: const Text('Cancel'),
            ),
            const SizedBox(height: 20),
            const Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                AmIcon('ic_error'),
                SizedBox(width: 5),
                Flexible(
                  child: Text(
                    'Please do not leave CatsLoveCut or lock your screen while '
                    'export is in progress.',
                    style: TextStyle(fontSize: 12, color: AmColors.w1),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 30),
          ],
        ),
      ),
    ),
  );
}

/// AM's export time left (SkI.Db\$nfj, re/notes/export-progress-spec.md 2): measured over
/// windows of more than 5 s, and shown only when within 40 s of the window before.
class AmTimeLeft {
  AmTimeLeft(this._lastMs);

  int _lastMs, _lastDone = 0, _prev = 0;

  /// The text for [done] of [total] at [nowMs], or null to keep the shown one.
  String? update(int done, int total, int nowMs) {
    final elapsed = nowMs - _lastMs;
    if (elapsed <= 5000 || done >= total || done <= _lastDone) return null;
    final remain = (total - done) * elapsed ~/ (done - _lastDone);
    final show = (remain - _prev).abs() < 40000;
    _prev = remain;
    _lastDone = done;
    _lastMs = nowMs;
    if (!show) return null;
    final m = remain ~/ 60000;
    return m < 1
        ? '<1 minute left'
        : m == 1
        ? '1 minute left'
        : '$m minutes left';
  }
}

/// AM's image sequence preview (`xhU`): one frame of the ZIP at a time, with previous and next
/// buttons around an "n/N" count in a 62 dp bar.
class _ZipFrames extends StatefulWidget {
  const _ZipFrames(this.file);

  final File file;

  @override
  State<_ZipFrames> createState() => _ZipFramesState();
}

class _ZipFramesState extends State<_ZipFrames> {
  List<Uint8List>? _frames;
  String? _error;
  var _at = 0;

  @override
  void initState() {
    super.initState();
    widget.file.readAsBytes().then(
      (b) {
        if (mounted) setState(() => _frames = zipEntries(b));
      },
      onError: (Object e) {
        if (mounted) setState(() => _error = 'Cannot open the frames: $e');
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final frames = _frames;
    if (_error case final e?) {
      return Center(
        child: Text(e, style: const TextStyle(color: AmColors.w1)),
      );
    }
    if (frames == null) {
      return const Center(child: CircularProgressIndicator(color: AmColors.y1));
    }
    if (frames.isEmpty) {
      return const Center(
        child: Text('No frames', style: TextStyle(color: AmColors.w1)),
      );
    }
    Widget step(String icon, String tip, int to) => SizedBox(
      width: 62,
      child: IconButton(
        tooltip: tip,
        onPressed: to >= 0 && to < frames.length
            ? () => setState(() => _at = to)
            : null,
        icon: AmIcon(
          icon,
          width: 11,
          height: 19,
          color: to >= 0 && to < frames.length ? AmColors.w1 : AmColors.s1,
        ),
      ),
    );
    return Column(
      children: [
        Expanded(
          child: Image.memory(
            frames[_at],
            fit: BoxFit.contain,
            gaplessPlayback: true,
          ),
        ),
        SizedBox(
          height: 62,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              step('ic_exportpreview_prev', 'Previous frame', _at - 1),
              Text(
                '${_at + 1}/${frames.length}',
                style: const TextStyle(fontSize: 13, color: AmColors.w1),
              ),
              step('ic_exportpreview_next', 'Next frame', _at + 1),
            ],
          ),
        ),
      ],
    );
  }
}

/// The files of a ZIP as CatsLoveCut writes it (sizes in each local header, stored or deflated),
/// in order.
List<Uint8List> zipEntries(Uint8List zip) {
  final d = ByteData.sublistView(zip);
  final out = <Uint8List>[];
  var at = 0;
  while (at + 30 <= zip.length &&
      d.getUint32(at, Endian.little) == 0x04034b50) {
    final method = d.getUint16(at + 8, Endian.little);
    final size = d.getUint32(at + 18, Endian.little);
    final start =
        at +
        30 +
        d.getUint16(at + 26, Endian.little) +
        d.getUint16(at + 28, Endian.little);
    final data = Uint8List.sublistView(zip, start, start + size);
    out.add(
      method == 8
          ? Uint8List.fromList(ZLibCodec(raw: true).decode(data))
          : data,
    );
    at = start + size;
  }
  return out;
}
