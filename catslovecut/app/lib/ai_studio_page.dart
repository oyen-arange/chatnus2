// CatsLoveCut AI Studio: provider setup (automatic model discovery), then a command deck
// for photo/video editing prompts and shortcuts into the built-in video tools.
import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'am_ui.dart' show PhoneWidth;
import 'clc_ai.dart';
import 'clc_theme.dart';
import 'motive_settings.dart' show tr;
import 'video_tool_page.dart';

enum _CmdKind { ai, local }

class _Command {
  const _Command({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.icon,
    this.kind = _CmdKind.ai,
    this.tool,
    this.hint = '',
    this.acceptImage = false,
    this.attachLabel = '',
    this.intro = '',
    this.suggestions = const [],
  });

  final String id, title, subtitle, hint, attachLabel, intro;
  final IconData icon;
  final _CmdKind kind;
  final VideoTool? tool;
  final bool acceptImage;
  final List<String> suggestions;
}

const _commands = <_Command>[
  _Command(
    id: 'edit_photo',
    title: 'Edit Foto',
    subtitle: 'Ubah, perbaiki, atau hapus objek di gambar.',
    icon: Icons.image_outlined,
    acceptImage: true,
    hint: 'Mau diubah apa dari fotonya?',
    attachLabel: 'Lampirkan foto',
    intro:
        'Lampirkan foto lalu tulis instruksinya. AI akan membaca gambar dan membalas dengan arahan edit yang jelas.',
    suggestions: [
      'Buat lebih cerah dan bersih',
      'Hapus objek yang mengganggu',
      'Ganti latar jadi polos',
    ],
  ),
  _Command(
    id: 'edit_video',
    title: 'Edit Video',
    subtitle: 'Minta arahan edit, transisi, dan ritme.',
    icon: Icons.movie_creation_outlined,
    acceptImage: true,
    hint: 'Ceritakan video dan hasil yang kamu mau...',
    attachLabel: 'Lampirkan frame (opsional)',
    intro:
        'Jelaskan konsep video dan lampirkan satu frame bila ada. AI menyusun rencana edit: potongan, transisi, teks, dan pacing.',
    suggestions: [
      'Buat vlog 45 detik yang cepat',
      'Rapikan transisi produk',
      'Bikin opening yang menahan penonton',
    ],
  ),
  _Command(
    id: 'clip_video',
    title: 'Clip Video',
    subtitle: 'Potong bagian video yang kamu mau.',
    icon: Icons.content_cut_rounded,
    kind: _CmdKind.local,
    tool: VideoTool.trim,
  ),
  _Command(
    id: 'join_video',
    title: 'Gabung Video',
    subtitle: 'Satukan beberapa video jadi satu.',
    icon: Icons.video_library_outlined,
    kind: _CmdKind.local,
    tool: VideoTool.merge,
  ),
  _Command(
    id: 'jj_video',
    title: 'Video JJ',
    subtitle: 'Bikin gaya jedag-jedug yang nendang.',
    icon: Icons.auto_fix_high_rounded,
    hint: 'Mau JJ seperti apa? (lagu, mood, foto/video)...',
    intro:
        'Jelaskan gaya JJ yang kamu mau. AI bantu susun beat, transisi, dan urutan klip.',
    suggestions: [
      'JJ foto kece pakai beat cepat',
      'JJ video cinematic 15 detik',
      'JJ jedag-jedug transisi zoom',
    ],
  ),
  _Command(
    id: 'caption',
    title: 'Buat Caption',
    subtitle: 'Tulis caption dan hook untuk kontenmu.',
    icon: Icons.subtitles_outlined,
    hint: 'Topik, gaya, dan platform kontennya...',
    intro: 'Ceritakan isi videomu. AI menulis hook, caption, dan teks layar yang siap ditempel.',
    suggestions: [
      'Caption TikTok produk skincare',
      'Hook reels traveling 15 detik',
      'Caption jualan outfit pria',
    ],
  ),
  _Command(
    id: 'script',
    title: 'Ide Script',
    subtitle: 'Bikin ide, hook, dan alur video pendek.',
    icon: Icons.edit_note_rounded,
    hint: 'Niche, durasi, dan gaya yang diinginkan...',
    intro: 'Tulis niche dan durasi. AI menyusun ide, hook, alur adegan, sampai call to action.',
    suggestions: [
      'Ide 7 konten edukasi keuangan',
      'Script 30 detik review gadget',
      'Alur konten behind the scene kafe',
    ],
  ),
  _Command(
    id: 'ratio',
    title: 'Ubah Rasio',
    subtitle: '9:16, 1:1, 4:5, atau 16:9.',
    icon: Icons.aspect_ratio_rounded,
    kind: _CmdKind.local,
    tool: VideoTool.ratio,
  ),
  _Command(
    id: 'compress',
    title: 'Kompres Video',
    subtitle: 'Perkecil ukuran file video.',
    icon: Icons.compress_rounded,
    kind: _CmdKind.local,
    tool: VideoTool.compress,
  ),
  _Command(
    id: 'chat',
    title: 'Tanya AI',
    subtitle: 'Ngobrol bebas soal editing atau ide.',
    icon: Icons.forum_outlined,
    hint: 'Tulis pertanyaan atau ide...',
    intro: 'Tanya apa saja soal editing, konten, atau alur kerja CatsLoveCut.',
    suggestions: [
      'Beda cut dan transisi?',
      'Cara bikin warna konsisten',
      'Ide nama channel editing',
    ],
  ),
];

class AiStudioPage extends StatefulWidget {
  const AiStudioPage({
    super.key,
    this.service = const AiService(),
    this.store = const AiConfigStore(),
    this.onOpenTool,
    this.initialConfig,
    this.startOnCommands = false,
    this.forceSetup = false,
    this.onApplyProjectAction,
  });

  final AiService service;
  final AiConfigStore store;

  /// Opens one of CatsLoveCut's built-in video tools, after this page pops.
  final ValueChanged<VideoTool>? onOpenTool;

  /// Skips loading from disk, for tests and previews.
  final AiConfig? initialConfig;

  /// When true and a saved config exists, open the command deck directly.
  final bool startOnCommands;

  /// When true, open the provider setup screen first (even if a config exists).
  final bool forceSetup;

  /// When provided (editor), applies an AI edit to the active project in realtime.
  final Future<void> Function(String prompt, String commandId, void Function(String status) onStatus)?
      onApplyProjectAction;

  @override
  State<AiStudioPage> createState() => _AiStudioPageState();
}

class _AiStudioPageState extends State<AiStudioPage> {
  static const _maxImageBytes = 8 * 1024 * 1024;

  // ---- saved configuration and form
  AiConfig? _config;
  bool _loading = true;
  bool _editing = false;

  AiProviderInfo _provider = aiProviders.first;
  final _apiKey = TextEditingController();
  final _base = TextEditingController();
  final _customName = TextEditingController();
  final _model = TextEditingController();
  final _modelFilter = TextEditingController();
  bool _obscureKey = true;

  List<String> _models = [];
  bool _fetchingModels = false;
  String? _modelsError;
  String? _modelsHint;
  Timer? _fetchDebounce;
  int _fetchSerial = 0;

  // ---- command composer
  _Command? _active;
  final _messages = <AiTurn>[];
  final _chat = TextEditingController();
  final _scroll = ScrollController();
  AiAttachment? _attachment;
  bool _sending = false;
  bool _picking = false;
  String? _chatError;

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    // The top bar already loaded the active config; fall back to disk on a cold open, with a
    // short cap so a stuck support folder can never trap the page on its loader.
    AiConfig? saved = widget.initialConfig ?? aiConfigNotifier.value;
    if (saved == null) {
      try {
        saved = await widget.store.load().timeout(const Duration(seconds: 3));
      } catch (_) {
        saved = null;
      }
    }
    if (!mounted) return;
    if (saved != null && saved.model.trim().isNotEmpty) {
      _fillForm(saved);
      // Default behavior: configured -> command deck. forceSetup -> provider selection.
      // startOnCommands explicitly asks for commands.
      final openSetup = widget.forceSetup && !widget.startOnCommands;
      setState(() {
        _config = saved;
        _editing = openSetup;
        _loading = false;
      });
    } else {
      _selectProvider(aiProviders.first, clearKey: true);
      setState(() {
        _editing = true;
        _loading = false;
      });
    }
  }

  @override
  void dispose() {
    _fetchDebounce?.cancel();
    _apiKey.dispose();
    _base.dispose();
    _customName.dispose();
    _model.dispose();
    _modelFilter.dispose();
    _chat.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _fillForm(AiConfig saved) {
    final p = aiProviderInfo(saved.providerId);
    _provider = p;
    _apiKey.text = saved.apiKey;
    _base.text = saved.providerId == 'custom' ? saved.baseUrl : '';
    _customName.text = saved.customName;
    _model.text = saved.model;
    _models = [saved.model];
    _modelsError = null;
    _modelsHint = null;
    _fetchingModels = false;
  }

  void _selectProvider(AiProviderInfo p, {bool clearKey = true}) {
    _provider = p;
    _models = [];
    _model.clear();
    _modelsError = null;
    _modelsHint = null;
    _fetchingModels = false;
    _fetchSerial++;
    _fetchDebounce?.cancel();
    if (clearKey) {
      _apiKey.clear();
      _base.clear();
      _customName.clear();
    }
    _base.text = p.custom ? '' : '';
  }

  void _pickProvider(AiProviderInfo p) {
    if (p.id == _provider.id) return;
    setState(() {
      _selectProvider(p, clearKey: true);
      if (p.id != 'custom') _base.clear();
    });
    _scheduleFetch();
  }

  /// Starts loading models after a short pause, so typing an API key does not fire a request
  /// for every character.
  void _scheduleFetch({bool immediate = false}) {
    if (!_editing) return;
    _fetchDebounce?.cancel();
    final key = _apiKey.text.trim();
    final base = _provider.custom ? normalizeAiBase(_base.text) : _provider.baseUrl;
    if ((! _provider.custom && key.isEmpty) ||
        (_provider.custom && (base.isEmpty || _customName.text.trim().isEmpty))) {
      if (mounted) {
        setState(() {
          _fetchingModels = false;
          _models = [];
          _model.clear();
          _modelsError = null;
          _modelsHint = null;
        });
      }
      return;
    }
    if (immediate) {
      _loadModels();
    } else {
      _fetchDebounce = Timer(const Duration(milliseconds: 650), _loadModels);
    }
  }

  Future<void> _loadModels() async {
    if (!_editing) return;
    final serial = ++_fetchSerial;
    final key = _apiKey.text.trim();
    final p = _provider;
    final base = p.custom ? normalizeAiBase(_base.text) : p.baseUrl;
    final validCustom =
        p.custom &&
        base.isNotEmpty &&
        AiConfig.validBase(base) &&
        _customName.text.trim().isNotEmpty;
    if ((!p.custom && key.isEmpty) || (p.custom && !validCustom)) {
      if (mounted) {
        setState(() {
          _fetchingModels = false;
          _modelsError = null;
          _modelsHint = null;
        });
      }
      return;
    }
    setState(() {
      _fetchingModels = true;
      _modelsError = null;
      _modelsHint = null;
    });
    try {
      final list = await widget.service.fetchModels(
        provider: p,
        baseUrl: base,
        apiKey: key,
      );
      if (!mounted || serial != _fetchSerial) return;
      final current = _model.text;
      setState(() {
        _models = list;
        _fetchingModels = false;
        _modelsError = null;
        _modelsHint = list.length == 1
            ? tr('1 model available')
            : '${list.length} ${tr('models available')}';
        if (!list.contains(current)) {
          _model.text = list.length == 1 ? list.first : '';
        }
      });
    } catch (e) {
      if (!mounted || serial != _fetchSerial) return;
      setState(() {
        _fetchingModels = false;
        _modelsError = '$e';
        _modelsHint = null;
        _models = [];
        _model.clear();
      });
    }
  }

  bool get _canSave {
    if (_fetchingModels) return false;
    if (!_models.contains(_model.text.trim())) return false;
    if (_provider.custom) {
      final base = normalizeAiBase(_base.text);
      return _customName.text.trim().isNotEmpty &&
          base.isNotEmpty &&
          AiConfig.validBase(base);
    }
    return _apiKey.text.trim().isNotEmpty;
  }

  Future<void> _save() async {
    if (!_canSave) return;
    final cfg = AiConfig(
      providerId: _provider.id,
      model: _model.text.trim(),
      customName: _provider.custom ? _customName.text.trim() : '',
      baseUrl: _provider.custom ? normalizeAiBase(_base.text) : '',
      apiKey: _apiKey.text.trim(),
    );
    // Publish the session configuration right away; the disk write happens in the
    // background so a read-only support folder never traps the page.
    aiConfigNotifier.value = cfg;
    if (!mounted) return;
    setState(() {
      _config = cfg;
      _editing = false;
      _active = null;
      _messages.clear();
      _chatError = null;
    });
    _snack(tr('AI is ready. Pick a command below.'));
    try {
      await widget.store.save(cfg);
    } catch (_) {
      // The session can still use the configuration even if the support folder is read-only.
    }
  }

  Future<void> _editConfig() async {
    final cfg = _config;
    if (cfg == null) return;
    _fetchDebounce?.cancel();
    setState(() {
      _fillForm(cfg);
      _restoreCustomControllers(cfg);
      _editing = true;
      _active = null;
      _chatError = null;
    });
    // Refresh the model list in the background if a key/base is already there.
    _scheduleFetch(immediate: true);
  }

  void _restoreCustomControllers(AiConfig cfg) {
    _apiKey.text = cfg.apiKey;
    _base.text = cfg.providerId == 'custom' ? cfg.baseUrl : '';
    _customName.text = cfg.customName;
    _model.text = cfg.model;
    _models = [cfg.model];
    _modelsError = null;
    _modelsHint = null;
    _fetchingModels = false;
    _fetchSerial++;
  }

  void _backToCommands() {
    _fetchDebounce?.cancel();
    _fetchSerial++;
    setState(() {
      if (_config != null) {
        _fillForm(_config!);
        _editing = false;
      }
      _active = null;
      _chatError = null;
    });
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  // ---- command composer

  void _openCommand(_Command cmd) {
    if (cmd.kind == _CmdKind.local) {
      final tool = cmd.tool;
      if (tool == null) return;
      Navigator.of(context).pop();
      widget.onOpenTool?.call(tool);
      return;
    }
    _fetchDebounce?.cancel();
    _modelsError = null;
    setState(() {
      _editing = false;
      _active = cmd;
      _messages.clear();
      _chat.clear();
      _attachment = null;
      _chatError = null;
      _sending = false;
    });
  }

  Future<void> _pickAttachment() async {
    if (_picking || _sending) return;
    setState(() => _picking = true);
    try {
      final f = await FilePicker.pickFile(type: FileType.image);
      if (f == null || !mounted) return;
      final bytes = await f.readAsBytes();
      if (!mounted) return;
      if (bytes.length > _maxImageBytes) {
        _snack(tr('Image is too large (max 8 MB).'));
        return;
      }
      setState(() {
        _attachment = AiAttachment(
          name: f.name,
          mime: _imageMime(f.name),
          bytes: bytes,
        );
        _chatError = null;
      });
    } catch (e) {
      _snack('${tr('Could not pick image')}: $e');
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  String _imageMime(String name) {
    final ext = name.toLowerCase().split('.').last;
    return switch (ext) {
      'png' => 'image/png',
      'webp' => 'image/webp',
      'gif' => 'image/gif',
      'bmp' => 'image/bmp',
      _ => 'image/jpeg',
    };
  }

  void _useSuggestion(String text) {
    _chat.text = text;
    _chat.selection = TextSelection.collapsed(offset: text.length);
    setState(() {});
  }

  String _framedPrompt(_Command cmd, String text, bool hasImage) {
    final t = text.trim();
    switch (cmd.id) {
      case 'edit_photo':
        return hasImage
            ? 'Tolong analisis foto yang saya lampirkan dan bantu edit sesuai instruksi ini: $t. '
                  'Sebutkan langkah edit yang spesifik, termasuk pencahayaan, warna, dan komposisi.'
            : 'Saya ingin mengedit foto: $t. Beri langkah edit yang spesifik dan praktis.';
      case 'edit_video':
        return 'Bantu saya merencanakan edit video. Instruksi saya: $t. '
            'Buat rencana yang bisa langsung dikerjakan: struktur potongan, durasi, transisi, teks layar, musik, dan ekspor.';
      case 'caption':
        return 'Buatkan caption dan hook untuk konten dengan brief berikut: $t. '
            'Sertakan 3 pilihan hook singkat, caption utama, hashtag relevan, dan teks layar.';
      case 'script':
        return 'Buatkan ide dan script video pendek dari brief berikut: $t. '
            'Sertakan beberapa ide, hook 3 detik pertama, alur per adegan dengan perkiraan durasi, dan call to action.';
      case 'jj_video':
        return 'Bantu saya membuat konsep video JJ/jedag-jedug dari brief berikut: $t. '
            'Berikan struktur beat, urutan klip/foto, transisi (zoom/shake/flash), timing per beat, dan saran musik/tempo.';
      default:
        return t;
    }
  }

  bool _applyingJj = false;
  String _jjStatus = '';

  Future<void> _applyProjectAction(_Command cmd) async {
    final fn = widget.onApplyProjectAction;
    if (fn == null || _applyingJj) return;
    final prompt = _chat.text.trim().isEmpty ? cmd.title : _chat.text.trim();
    setState(() {
      _applyingJj = true;
      _jjStatus = 'Mulai membuat JJ...';
      _chatError = null;
    });
    try {
      await fn(prompt, cmd.id, (s) {
        if (mounted) setState(() => _jjStatus = s);
      });
      if (!mounted) return;
      setState(() {
        _applyingJj = false;
        _jjStatus = '';
      });
      _snack('Perintah AI selesai diterapkan ke project.');
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _applyingJj = false;
        _jjStatus = '';
        _chatError = '$e';
      });
    }
  }

  Future<void> _send() async {
    final cmd = _active;
    final cfg = _config;
    if (cmd == null || cfg == null || _sending) return;
    final text = _chat.text.trim();
    final img = _attachment;
    if (text.isEmpty && img == null) return;
    final display = text.isEmpty
        ? (cmd.id == 'edit_photo'
              ? tr('Edit foto ini agar lebih bersih, cerah, dan profesional.')
              : tr('Beri saran terbaik untuk ini.'))
        : text;
    final history = List<AiTurn>.from(_messages);
    final turn = AiTurn.user(display, image: img);
    setState(() {
      _sending = true;
      _chatError = null;
      _messages.add(turn);
      _chat.clear();
      _attachment = null;
    });
    _scrollToEnd();
    try {
      final reply = await widget.service.chat(
        cfg,
        history: history,
        userText: _framedPrompt(cmd, display, img != null),
        image: img,
      );
      if (!mounted) return;
      setState(() {
        _messages.add(AiTurn.assistant(reply));
        _sending = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _messages.remove(turn);
        _chatError = '$e';
        _chat.text = text;
        _attachment = img;
        _sending = false;
      });
    }
    _scrollToEnd();
  }

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      _scroll.animateTo(
        _scroll.position.maxScrollExtent + 120,
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOut,
      );
    });
  }

  Future<void> _copy(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    _snack(tr('Copied'));
  }

  Future<void> _showModelSheet() async {
    if (_models.isEmpty) return;
    _modelFilter.clear();
    final picked = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => Theme(
        data: Theme.of(context),
        child: _ModelSheet(
          models: _models,
          selected: _model.text,
          filter: _modelFilter,
        ),
      ),
    );
    if (picked != null && mounted) {
      setState(() {
        _model.text = picked;
        _modelsError = null;
      });
    }
  }

  // ---- build

  @override
  Widget build(BuildContext context) {
    final c = context.clc;
    return Theme(
      data: clcThemeData(c),
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: c.isDark
            ? SystemUiOverlayStyle.light.copyWith(
                statusBarColor: Colors.transparent,
                systemNavigationBarColor: c.bg,
              )
            : SystemUiOverlayStyle.dark.copyWith(
                statusBarColor: Colors.transparent,
                systemNavigationBarColor: c.bg,
              ),
        child: Scaffold(
          backgroundColor: c.bg,
          resizeToAvoidBottomInset: true,
          body: PhoneWidth(
            child: ClcGridBackground(
              child: SafeArea(
                child: _loading
                    ? Center(
                        child: CircularProgressIndicator(color: c.acid),
                      )
                    : AnimatedSwitcher(
                        duration: const Duration(milliseconds: 220),
                        switchInCurve: Curves.easeOut,
                        switchOutCurve: Curves.easeIn,
                        child: _editing
                            ? _setupView(c)
                            : _active != null
                            ? _composerView(c, _active!)
                            : _dashboard(c, _config!),
                      ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ---- header shared by the three states

  Widget _header(
    ClcColors c, {
    required String eyebrow,
    required String title,
    String? subtitle,
    VoidCallback? onBack,
    Widget? trailing,
  }) => Container(
    height: 64,
    padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
    decoration: BoxDecoration(
      border: Border(bottom: BorderSide(color: c.border)),
      color: c.bg.withValues(alpha: 0.92),
    ),
    child: Row(
      children: [
        _SquareIconButton(
          icon: onBack == null ? Icons.close_rounded : Icons.arrow_back_rounded,
          tooltip: onBack == null ? tr('Close') : tr('Back'),
          onTap: onBack ?? () => Navigator.of(context).maybePop(),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ClcEyebrow(eyebrow, color: c.acid),
              const SizedBox(height: 1),
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: 'SpaceGrotesk',
                  fontSize: 19,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.3,
                  height: 1.15,
                  color: c.ink,
                ),
              ),
            ],
          ),
        ),
        if (subtitle != null)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Text(
              subtitle,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                color: c.muted,
              ),
            ),
          ),
        ?trailing,
      ],
    ),
  );

  // ---- setup view

  Widget _setupView(ClcColors c) {
    final custom = _provider.custom;
    final baseValid =
        !custom ||
        AiConfig.validBase(_base.text);
    return Column(
      key: const ValueKey('setup'),
      children: [
        _header(
          c,
          eyebrow: tr('AI STUDIO'),
          title: tr('Connect provider'),
          onBack: _config != null ? _backToCommands : null,
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 18, 16, 28),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            children: [
              Text(
                tr('Pick a provider.\nModels load automatically.'),
                style: TextStyle(
                  fontFamily: 'SpaceGrotesk',
                  fontSize: 29,
                  fontWeight: FontWeight.w700,
                  height: 1.06,
                  letterSpacing: -0.9,
                  color: c.ink,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                tr(
                  'Paste your API key once. CatsLoveCut fetches the available models from the provider, then lets you pick one.',
                ),
                style: TextStyle(
                  fontSize: 13.5,
                  height: 1.45,
                  color: c.muted,
                ),
              ),
              const SizedBox(height: 22),
              _label(c, tr('Provider')),
              const SizedBox(height: 10),
              LayoutBuilder(
                builder: (context, box) {
                  const gap = 8.0;
                  final width = (box.maxWidth - gap * 2) / 3;
                  return Wrap(
                    spacing: gap,
                    runSpacing: gap,
                    children: [
                      for (final p in aiProviders)
                        _ProviderTile(
                          provider: p,
                          selected: p.id == _provider.id,
                          width: width,
                          onTap: () => _pickProvider(p),
                        ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 20),
              if (custom) ...[
                _fieldLabel(c, tr('Provider name'), required: true),
                TextField(
                  key: const ValueKey('ai-custom-name'),
                  controller: _customName,
                  textInputAction: TextInputAction.next,
                  onChanged: (_) {
                    setState(() {});
                    _scheduleFetch();
                  },
                  decoration: InputDecoration(
                    hintText: tr('e.g. My Local LLM'),
                    prefixIcon: Icon(Icons.badge_outlined, size: 20, color: c.muted),
                  ),
                  style: TextStyle(color: c.ink, fontSize: 14),
                ),
                const SizedBox(height: 14),
                _fieldLabel(c, tr('Base URL'), required: true),
                TextField(
                  key: const ValueKey('ai-base-url'),
                  controller: _base,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  enableSuggestions: false,
                  textInputAction: TextInputAction.next,
                  onChanged: (_) {
                    setState(() {});
                    _scheduleFetch();
                  },
                  decoration: InputDecoration(
                    hintText: 'https://api.example.com/v1',
                    prefixIcon: Icon(Icons.link_rounded, size: 20, color: c.muted),
                    helperText: tr('Use an OpenAI-compatible endpoint ending in /v1.'),
                    helperStyle: TextStyle(fontSize: 11.5, color: c.faint),
                  ),
                  style: TextStyle(color: c.ink, fontSize: 14),
                ),
                const SizedBox(height: 14),
              ],
              _fieldLabel(
                c,
                custom ? tr('API key (optional)') : tr('API key'),
                required: !custom,
              ),
              TextField(
                key: const ValueKey('ai-api-key'),
                controller: _apiKey,
                obscureText: _obscureKey,
                autocorrect: false,
                enableSuggestions: false,
                keyboardType: TextInputType.visiblePassword,
                textInputAction: TextInputAction.done,
                onChanged: (_) {
                  setState(() {});
                  _scheduleFetch();
                },
                decoration: InputDecoration(
                  hintText: custom ? 'sk-...' : tr('Paste your API key'),
                  prefixIcon: Icon(Icons.key_rounded, size: 20, color: c.muted),
                  suffixIcon: IconButton(
                    tooltip: _obscureKey ? tr('Show key') : tr('Hide key'),
                    onPressed: () => setState(() => _obscureKey = !_obscureKey),
                    icon: Icon(
                      _obscureKey
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                      size: 19,
                      color: c.muted,
                    ),
                  ),
                ),
                style: TextStyle(color: c.ink, fontSize: 14),
              ),
              const SizedBox(height: 14),
              _modelSection(c, baseValid: baseValid),
              const SizedBox(height: 18),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.lock_outline_rounded, size: 15, color: c.muted),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      tr(
                        'Your key is stored only on this device and is sent directly to the provider you choose.',
                      ),
                      style: TextStyle(fontSize: 11.5, height: 1.4, color: c.muted),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              FilledButton(
                key: const ValueKey('ai-save'),
                onPressed: _canSave ? _save : null,
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(54),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(tr('Save & open commands')),
                    const SizedBox(width: 8),
                    const Icon(Icons.arrow_forward_rounded, size: 19),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _label(ClcColors c, String text) => Text(
    text,
    style: TextStyle(
      fontSize: 12,
      fontWeight: FontWeight.w700,
      letterSpacing: 0.4,
      color: c.ink,
    ),
  );

  Widget _fieldLabel(ClcColors c, String text, {bool required = false}) => Padding(
    padding: const EdgeInsets.only(bottom: 7, left: 2),
    child: Row(
      children: [
        Text(
          text,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.2,
            color: c.ink,
          ),
        ),
        if (required)
          Text(
            '  *',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: c.acid,
            ),
          ),
      ],
    ),
  );

  Widget _modelSection(ClcColors c, {required bool baseValid}) {
    final key = _apiKey.text.trim();
    final needsKey = !_provider.custom && key.isEmpty;
    final needsCustom = _provider.custom &&
        (_customName.text.trim().isEmpty || !baseValid);
    final ready = !needsKey && !needsCustom;
    final selected = _models.contains(_model.text) ? _model.text : null;
    final status = _fetchingModels
        ? tr('Fetching models...')
        : _modelsHint ??
              (needsKey
                  ? tr('Enter your API key to load models.')
                  : needsCustom
                  ? tr('Enter a provider name and a valid base URL first.')
                  : '');
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: c.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              ClcEyebrow(tr('Model'), color: c.muted),
              const Spacer(),
              if (_fetchingModels)
                SizedBox.square(
                  dimension: 14,
                  child: CircularProgressIndicator(strokeWidth: 2, color: c.acid),
                )
              else if (_models.isNotEmpty)
                Row(
                  children: [
                    Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: c.acid,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 5),
                    Text(
                      '${_models.length} ${tr('ready')}',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: c.muted,
                      ),
                    ),
                  ],
                ),
            ],
          ),
          const SizedBox(height: 10),
          InkWell(
            key: const ValueKey('ai-model-picker'),
            borderRadius: BorderRadius.circular(12),
            onTap: _models.isEmpty || _fetchingModels ? null : _showModelSheet,
            child: Container(
              height: 54,
              padding: const EdgeInsets.symmetric(horizontal: 13),
              decoration: BoxDecoration(
                color: c.bg,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: selected != null ? c.acid : c.border,
                  width: selected != null ? 1.3 : 1,
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.memory_rounded,
                    size: 19,
                    color: selected != null ? c.acid : c.faint,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      selected ??
                          (_fetchingModels
                              ? tr('Loading...')
                              : _models.isNotEmpty
                              ? tr('Choose a model')
                              : tr('Models appear here automatically')),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: selected != null
                            ? FontWeight.w600
                            : FontWeight.w500,
                        color: selected != null ? c.ink : c.muted,
                      ),
                    ),
                  ),
                  Icon(
                    _models.isEmpty
                        ? Icons.lock_outline_rounded
                        : Icons.expand_more_rounded,
                    size: 20,
                    color: c.muted,
                  ),
                ],
              ),
            ),
          ),
          if (status.isNotEmpty) ...[
            const SizedBox(height: 9),
            Text(
              status,
              style: TextStyle(fontSize: 11.5, height: 1.35, color: c.muted),
            ),
          ],
          if (_modelsError != null) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: c.danger.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: c.danger.withValues(alpha: 0.35)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.error_outline_rounded, size: 17, color: c.danger),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      _modelsError!,
                      style: TextStyle(
                        fontSize: 11.5,
                        height: 1.4,
                        color: c.ink,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (ready && !_fetchingModels) ...[
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const ValueKey('ai-refresh-models'),
                onPressed: _loadModels,
                style: TextButton.styleFrom(
                  foregroundColor: c.ink,
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                  minimumSize: const Size(0, 34),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                icon: Icon(Icons.refresh_rounded, size: 16, color: c.muted),
                label: Text(
                  _modelsError != null ? tr('Try again') : tr('Refresh models'),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: c.ink,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  // ---- dashboard view

  Widget _dashboard(ClcColors c, AiConfig cfg) {
    return Column(
      key: const ValueKey('dashboard'),
      children: [
        _header(
          c,
          eyebrow: tr('AI STUDIO'),
          title: tr('What are we making?'),
          trailing: _SquareIconButton(
            icon: Icons.tune_rounded,
            tooltip: tr('AI provider settings'),
            onTap: _editConfig,
          ),
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
            children: [
              _readyCard(c, cfg),
              const SizedBox(height: 22),
              Row(
                children: [
                  ClcEyebrow(tr('Quick commands'), color: c.muted),
                  const Spacer(),
                  Text(
                    tr('${_commands.length} actions'),
                    style: TextStyle(fontSize: 11.5, color: c.faint),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              LayoutBuilder(
                builder: (context, box) {
                  const gap = 10.0;
                  final width = (box.maxWidth - gap) / 2;
                  return Wrap(
                    spacing: gap,
                    runSpacing: gap,
                    children: [
                      for (final cmd in _commands)
                        _CommandCard(
                          command: cmd,
                          width: width,
                          onTap: () => _openCommand(cmd),
                        ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 18),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.shield_outlined, size: 14, color: c.faint),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      tr('Requests go straight to your provider. Nothing passes through our server.'),
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 11.5, color: c.faint),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _readyCard(ClcColors c, AiConfig cfg) {
    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: c.border),
        boxShadow: [
          BoxShadow(
            color: c.shadow,
            blurRadius: 24,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(width: 5, color: c.acid),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 15, 14, 15),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            color: c.acid,
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(
                                color: c.halo,
                                blurRadius: 8,
                                spreadRadius: 1,
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 7),
                        ClcEyebrow(tr('Connected'), color: c.muted),
                        const Spacer(),
                        ClcLogo(size: 24, glow: false),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Text(
                      tr('Type it, attach it, let AI help.'),
                      style: TextStyle(
                        fontFamily: 'SpaceGrotesk',
                        fontSize: 21,
                        fontWeight: FontWeight.w700,
                        height: 1.15,
                        letterSpacing: -0.5,
                        color: c.ink,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      tr(
                        'Edit photos and videos, write captions, or jump into clipping and merging.',
                      ),
                      style: TextStyle(fontSize: 12.5, height: 1.4, color: c.muted),
                    ),
                    const SizedBox(height: 14),
                    InkWell(
                      onTap: _editConfig,
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          color: c.bg,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: c.border),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: c.acid,
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: Text(
                                cfg.providerLabel,
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                  color: c.acidInk,
                                ),
                              ),
                            ),
                            const SizedBox(width: 7),
                            Flexible(
                              child: Text(
                                cfg.model,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w500,
                                  color: c.muted,
                                ),
                              ),
                            ),
                            const SizedBox(width: 5),
                            Icon(Icons.expand_more_rounded, size: 15, color: c.muted),
                          ],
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
    );
  }

  // ---- composer view

  Widget _composerView(ClcColors c, _Command cmd) {
    return Column(
      key: ValueKey('composer-${cmd.id}'),
      children: [
        _header(
          c,
          eyebrow: tr('AI STUDIO'),
          title: tr(cmd.title),
          onBack: () => setState(() {
            _active = null;
            _messages.clear();
            _chat.clear();
            _attachment = null;
            _chatError = null;
            _sending = false;
          }),
          trailing: _SquareIconButton(
            icon: Icons.tune_rounded,
            tooltip: tr('AI provider settings'),
            onTap: _editConfig,
          ),
        ),
        Expanded(
          child: _messages.isEmpty
              ? _commandIntro(c, cmd)
              : ListView.builder(
                  controller: _scroll,
                  padding: const EdgeInsets.fromLTRB(16, 18, 16, 18),
                  itemCount: _messages.length + (_sending ? 1 : 0),
                  itemBuilder: (context, i) {
                    if (i >= _messages.length) return _typingBubble(c);
                    return _bubble(c, _messages[i]);
                  },
                ),
        ),
        if (_chatError != null) _errorBar(c, _chatError!),
        _composer(c, cmd),
      ],
    );
  }

  Widget _commandIntro(ClcColors c, _Command cmd) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 18),
      children: [
        Row(
          children: [
            Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                color: c.acid,
                borderRadius: BorderRadius.circular(13),
                boxShadow: [
                  BoxShadow(color: c.halo, blurRadius: 18, offset: const Offset(0, 4)),
                ],
              ),
              child: Icon(cmd.icon, size: 24, color: c.acidInk),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ClcEyebrow(
                    cmd.kind == _CmdKind.local
                        ? tr('LOCAL TOOL')
                        : tr('AI COMMAND'),
                    color: c.muted,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    tr(cmd.title),
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.4,
                      color: c.ink,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(15),
          decoration: BoxDecoration(
            color: c.surface,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: c.border),
          ),
          child: Text(
            tr(cmd.intro),
            style: TextStyle(fontSize: 13.5, height: 1.5, color: c.muted),
          ),
        ),
        if (cmd.acceptImage) ...[
          const SizedBox(height: 14),
          InkWell(
            key: const ValueKey('ai-attach'),
            borderRadius: BorderRadius.circular(16),
            onTap: _picking ? null : _pickAttachment,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 14),
              decoration: BoxDecoration(
                color: c.acid.withValues(alpha: c.isDark ? 0.07 : 0.12),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: c.acid.withValues(alpha: c.isDark ? 0.45 : 0.8),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    _picking
                        ? Icons.hourglass_top_rounded
                        : Icons.add_photo_alternate_outlined,
                    size: 22,
                    color: c.ink,
                  ),
                  const SizedBox(width: 11),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _picking ? tr('Opening picker...') : tr(cmd.attachLabel),
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: c.ink,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          tr('JPG, PNG, WebP or GIF, up to 8 MB'),
                          style: TextStyle(fontSize: 11.5, color: c.muted),
                        ),
                      ],
                    ),
                  ),
                  Icon(Icons.arrow_forward_rounded, size: 18, color: c.muted),
                ],
              ),
            ),
          ),
        ],
        if (cmd.suggestions.isNotEmpty) ...[
          const SizedBox(height: 20),
          ClcEyebrow(tr('Try one'), color: c.muted),
          const SizedBox(height: 9),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final s in cmd.suggestions)
                _SuggestionChip(
                  label: tr(s),
                  onTap: () => _useSuggestion(tr(s)),
                ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _bubble(ClcColors c, AiTurn turn) {
    if (turn.isUser) {
      return Align(
        alignment: Alignment.centerRight,
        child: Container(
          margin: const EdgeInsets.only(bottom: 12, left: 36),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: c.acid,
            borderRadius: const BorderRadius.only(
              topLeft: Radius.circular(16),
              topRight: Radius.circular(16),
              bottomLeft: Radius.circular(16),
              bottomRight: Radius.circular(4),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (turn.image != null) ...[
                ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Image.memory(
                    turn.image!.bytes,
                    height: 132,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => Container(
                      height: 48,
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      alignment: Alignment.centerLeft,
                      color: c.acidInk.withValues(alpha: 0.12),
                      child: Text(
                        turn.image!.name,
                        style: TextStyle(
                          fontSize: 12,
                          color: c.acidInk,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
              ],
              Text(
                turn.text.isEmpty ? tr('(image)') : turn.text,
                style: TextStyle(
                  fontSize: 14,
                  height: 1.4,
                  fontWeight: FontWeight.w500,
                  color: c.acidInk,
                ),
              ),
            ],
          ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 16, right: 18),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: c.surfaceRaised,
              borderRadius: BorderRadius.circular(9),
              border: Border.all(color: c.border),
            ),
            alignment: Alignment.center,
            child: ClcLogo(size: 20, glow: false),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Container(
              padding: const EdgeInsets.fromLTRB(13, 11, 8, 10),
              decoration: BoxDecoration(
                color: c.surfaceRaised,
                borderRadius: const BorderRadius.only(
                  topLeft: Radius.circular(4),
                  topRight: Radius.circular(16),
                  bottomLeft: Radius.circular(16),
                  bottomRight: Radius.circular(16),
                ),
                border: Border.all(color: c.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(right: 5),
                    child: Text(
                      turn.text,
                      style: TextStyle(fontSize: 14, height: 1.5, color: c.ink),
                    ),
                  ),
                  const SizedBox(height: 2),
                  Align(
                    alignment: Alignment.centerRight,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => _copy(turn.text),
                      child: Padding(
                        padding: const EdgeInsets.all(5),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.copy_rounded, size: 13, color: c.faint),
                            const SizedBox(width: 4),
                            Text(
                              tr('Copy'),
                              style: TextStyle(fontSize: 10.5, color: c.faint),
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
        ],
      ),
    );
  }

  Widget _typingBubble(ClcColors c) => Padding(
    padding: const EdgeInsets.only(bottom: 16, right: 18),
    child: Row(
      children: [
        Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            color: c.surfaceRaised,
            borderRadius: BorderRadius.circular(9),
            border: Border.all(color: c.border),
          ),
          alignment: Alignment.center,
          child: ClcLogo(size: 20, glow: false),
        ),
        const SizedBox(width: 9),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
          decoration: BoxDecoration(
            color: c.surfaceRaised,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: c.border),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox.square(
                dimension: 13,
                child: CircularProgressIndicator(strokeWidth: 2, color: c.acid),
              ),
              const SizedBox(width: 9),
              Text(
                tr('Thinking...'),
                style: TextStyle(fontSize: 12.5, color: c.muted),
              ),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _errorBar(ClcColors c, String message) => Container(
    margin: const EdgeInsets.fromLTRB(16, 0, 16, 8),
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
    decoration: BoxDecoration(
      color: c.danger.withValues(alpha: 0.08),
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: c.danger.withValues(alpha: 0.4)),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.error_outline_rounded, size: 17, color: c.danger),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            message,
            style: TextStyle(fontSize: 12, height: 1.4, color: c.ink),
          ),
        ),
        InkWell(
          onTap: () => setState(() => _chatError = null),
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.all(2),
            child: Icon(Icons.close_rounded, size: 16, color: c.muted),
          ),
        ),
      ],
    ),
  );

  Widget _composer(ClcColors c, _Command cmd) {
    final hasContent = _chat.text.trim().isNotEmpty || _attachment != null;
    return Container(
      decoration: BoxDecoration(
        color: c.surface,
        border: Border(top: BorderSide(color: c.border)),
      ),
      padding: EdgeInsets.fromLTRB(12, 10, 12, 10 + MediaQuery.viewInsetsOf(context).bottom * 0),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_attachment case final a?)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: c.bg,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: c.border),
                ),
                child: Row(
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.memory(
                        a.bytes,
                        width: 42,
                        height: 42,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => Container(
                          width: 42,
                          height: 42,
                          color: c.surfaceAlt,
                          child: Icon(
                            Icons.image_outlined,
                            size: 20,
                            color: c.muted,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 9),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            a.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: c.ink,
                            ),
                          ),
                          Text(
                            '${(a.bytes.length / 1024).toStringAsFixed(0)} KB',
                            style: TextStyle(fontSize: 11, color: c.muted),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: tr('Remove image'),
                      onPressed: _sending
                          ? null
                          : () => setState(() => _attachment = null),
                      icon: Icon(Icons.close_rounded, size: 18, color: c.muted),
                    ),
                  ],
                ),
              ),
            ),
          if (widget.onApplyProjectAction != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  key: const ValueKey('ai-apply-project'),
                  onPressed: _applyingJj ? null : () => _applyProjectAction(cmd),
                  icon: _applyingJj
                      ? SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2, color: c.acidInk),
                        )
                      : const Icon(Icons.auto_fix_high_rounded, size: 18),
                  label: Text(
                    _applyingJj
                        ? (_jjStatus.isEmpty ? 'AI sedang mengedit...' : _jjStatus)
                        : (cmd.id == 'jj_video'
                            ? 'Buat JJ di Project (realtime)'
                            : 'Terapkan ke Project (realtime)'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (cmd.acceptImage)
                Padding(
                  padding: const EdgeInsets.only(right: 6, bottom: 1),
                  child: _SquareIconButton(
                    icon: Icons.add_photo_alternate_outlined,
                    tooltip: tr(cmd.attachLabel),
                    onTap: _picking || _sending ? null : _pickAttachment,
                  ),
                ),
              Expanded(
                child: TextField(
                  key: const ValueKey('ai-prompt'),
                  controller: _chat,
                  enabled: !_sending,
                  minLines: 1,
                  maxLines: 4,
                  textCapitalization: TextCapitalization.sentences,
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (_) => _send(),
                  decoration: InputDecoration(
                    hintText: tr(cmd.hint),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 13,
                      vertical: 12,
                    ),
                  ),
                  style: TextStyle(fontSize: 14, height: 1.35, color: c.ink),
                ),
              ),
              const SizedBox(width: 8),
              _SendButton(
                enabled: hasContent && !_sending,
                sending: _sending,
                onTap: _send,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ---- small widgets

class _SquareIconButton extends StatelessWidget {
  const _SquareIconButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.clc;
    return Tooltip(
      message: tooltip,
      child: Material(
        color: c.surface,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(12),
          child: Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.border),
            ),
            alignment: Alignment.center,
            child: Icon(icon, size: 20, color: c.ink),
          ),
        ),
      ),
    );
  }
}

class _SendButton extends StatelessWidget {
  const _SendButton({
    required this.enabled,
    required this.sending,
    required this.onTap,
  });

  final bool enabled, sending;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.clc;
    return Semantics(
      button: true,
      label: tr('Send'),
      enabled: enabled,
      child: Tooltip(
        message: tr('Send'),
        child: GestureDetector(
          onTap: enabled ? onTap : null,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            width: 46,
            height: 46,
            decoration: BoxDecoration(
              color: enabled ? c.acid : c.surfaceAlt,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: enabled ? c.acid : c.border,
              ),
              boxShadow: enabled
                  ? [
                      BoxShadow(
                        color: c.halo,
                        blurRadius: 16,
                        offset: const Offset(0, 4),
                      ),
                    ]
                  : null,
            ),
            alignment: Alignment.center,
            child: sending
                ? SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: c.acidInk,
                    ),
                  )
                : Icon(
                    Icons.arrow_upward_rounded,
                    size: 22,
                    color: enabled ? c.acidInk : c.faint,
                  ),
          ),
        ),
      ),
    );
  }
}

class _ProviderTile extends StatelessWidget {
  const _ProviderTile({
    required this.provider,
    required this.selected,
    required this.width,
    required this.onTap,
  });

  final AiProviderInfo provider;
  final bool selected;
  final double width;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.clc;
    return Semantics(
      button: true,
      selected: selected,
      label: '${tr('Provider')} ${tr(provider.label)}',
      child: Material(
        color: selected ? c.acid : c.surface,
        borderRadius: BorderRadius.circular(13),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(13),
          child: Container(
            width: width,
            height: 60,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(13),
              border: Border.all(
                color: selected ? c.acid : c.border,
              ),
              boxShadow: selected
                  ? [
                      BoxShadow(
                        color: c.halo,
                        blurRadius: 16,
                        offset: const Offset(0, 3),
                      ),
                    ]
                  : null,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  tr(provider.label),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    height: 1.15,
                    color: selected ? c.acidInk : c.ink,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  provider.custom ? tr('Base + key') : tr(provider.note),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w500,
                    color: selected
                        ? c.acidInk.withValues(alpha: 0.7)
                        : c.muted,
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

class _CommandCard extends StatelessWidget {
  const _CommandCard({
    required this.command,
    required this.width,
    required this.onTap,
  });

  final _Command command;
  final double width;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.clc;
    final local = command.kind == _CmdKind.local;
    return Material(
      color: c.surface,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        key: ValueKey('ai-cmd-${command.id}'),
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          width: width,
          height: 126,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: c.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: local ? c.surfaceAlt : c.acid,
                      borderRadius: BorderRadius.circular(10),
                      border: local ? Border.all(color: c.borderStrong) : null,
                    ),
                    alignment: Alignment.center,
                    child: Icon(
                      command.icon,
                      size: 19,
                      color: local ? c.ink : c.acidInk,
                    ),
                  ),
                  const Spacer(),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                    decoration: BoxDecoration(
                      color: c.bg,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: c.border),
                    ),
                    child: Text(
                      local ? tr('TOOL') : 'AI',
                      style: TextStyle(
                        fontSize: 9,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.7,
                        color: local ? c.muted : c.ink,
                      ),
                    ),
                  ),
                ],
              ),
              const Spacer(),
              Text(
                tr(command.title),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.2,
                  color: c.ink,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                tr(command.subtitle),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11, height: 1.3, color: c.muted),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SuggestionChip extends StatelessWidget {
  const _SuggestionChip({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.clc;
    return Material(
      color: c.surface,
      borderRadius: BorderRadius.circular(11),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(11),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(11),
            border: Border.all(color: c.border),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
              color: c.ink,
            ),
          ),
        ),
      ),
    );
  }
}

class _ModelSheet extends StatefulWidget {
  const _ModelSheet({
    required this.models,
    required this.selected,
    required this.filter,
  });

  final List<String> models;
  final String? selected;
  final TextEditingController filter;

  @override
  State<_ModelSheet> createState() => _ModelSheetState();
}

class _ModelSheetState extends State<_ModelSheet> {
  @override
  void initState() {
    super.initState();
    widget.filter.addListener(_changed);
  }

  @override
  void dispose() {
    widget.filter.removeListener(_changed);
    super.dispose();
  }

  void _changed() => setState(() {});

  @override
  Widget build(BuildContext context) {
    final c = context.clc;
    final q = widget.filter.text.trim().toLowerCase();
    final shown = q.isEmpty
        ? widget.models
        : widget.models.where((m) => m.toLowerCase().contains(q)).toList();
    final media = MediaQuery.of(context);
    return Container(
      height: media.size.height * 0.72,
      decoration: BoxDecoration(
        color: c.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(top: BorderSide(color: c.borderStrong)),
      ),
      padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
      child: Column(
        children: [
          const SizedBox(height: 10),
          Container(
            width: 38,
            height: 4,
            decoration: BoxDecoration(
              color: c.borderStrong,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 12, 8),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ClcEyebrow(tr('Available models'), color: c.muted),
                      const SizedBox(height: 3),
                      Text(
                        '${widget.models.length} ${tr('models')}',
                        style: TextStyle(
                          fontSize: 21,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.4,
                          color: c.ink,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: tr('Close'),
                  onPressed: () => Navigator.of(context).pop(),
                  icon: Icon(Icons.close_rounded, color: c.muted),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
            child: TextField(
              controller: widget.filter,
              autofocus: true,
              decoration: InputDecoration(
                hintText: tr('Search models...'),
                prefixIcon: Icon(Icons.search_rounded, size: 20, color: c.muted),
                isDense: true,
              ),
              style: TextStyle(fontSize: 14, color: c.ink),
            ),
          ),
          Divider(color: c.border, height: 1),
          Expanded(
            child: shown.isEmpty
                ? Center(
                    child: Text(
                      tr('No models match that search.'),
                      style: TextStyle(fontSize: 13, color: c.muted),
                    ),
                  )
                : ListView.separated(
                    padding: const EdgeInsets.fromLTRB(10, 8, 10, 16),
                    itemCount: shown.length,
                    separatorBuilder: (_, _) => Divider(
                      color: c.border.withValues(alpha: 0.6),
                      height: 1,
                      indent: 12,
                      endIndent: 12,
                    ),
                    itemBuilder: (context, i) {
                      final m = shown[i];
                      final on = m == widget.selected;
                      return InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () => Navigator.of(context).pop(m),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 13,
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  m,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: on
                                        ? FontWeight.w700
                                        : FontWeight.w500,
                                    color: c.ink,
                                  ),
                                ),
                              ),
                              if (on)
                                Container(
                                  width: 24,
                                  height: 24,
                                  decoration: BoxDecoration(
                                    color: c.acid,
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Icon(
                                    Icons.check_rounded,
                                    size: 16,
                                    color: c.acidInk,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
