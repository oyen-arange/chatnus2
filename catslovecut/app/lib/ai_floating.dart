import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'clc_ai.dart';
import 'clc_theme.dart';

class AiChatMessage {
  const AiChatMessage({required this.fromUser, required this.text});
  final bool fromUser;
  final String text;
}

const _aiGreeting =
    'Halo! Ketik perintah, mis. "buatkan transisi dari 2 foto", "buatkan jj", "tambahkan judul neon".';

/// Shows the AI start sheet. Returns true when the user pressed "Mulai".
Future<bool?> showAiStartSheet(BuildContext context) {
  return showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => Theme(
      data: clcThemeData(clcColorsFor()),
      child: const _AiStartSheet(),
    ),
  );
}

class _AiStartSheet extends StatefulWidget {
  const _AiStartSheet();

  @override
  State<_AiStartSheet> createState() => _AiStartSheetState();
}

class _AiStartSheetState extends State<_AiStartSheet> {
  final _store = const AiConfigStore();
  final _service = const AiService();
  final _key = TextEditingController();
  final _base = TextEditingController();
  final _name = TextEditingController();

  AiConfig? _saved;
  AiProviderInfo _provider = aiProviders.first;
  bool _loading = true;
  bool _editing = false;
  bool _obscure = true;
  bool _fetching = false;
  List<String> _models = const [];
  String? _model;
  String? _error;
  Timer? _debounce;
  int _serial = 0;

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _key.dispose();
    _base.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    AiConfig? cfg = aiConfigNotifier.value;
    if (cfg == null) {
      try {
        cfg = await _store.load().timeout(const Duration(seconds: 2));
      } catch (_) {
        cfg = null;
      }
    }
    if (!mounted) return;
    if (cfg != null && cfg.isComplete) {
      aiConfigNotifier.value = cfg;
      setState(() {
        _saved = cfg;
        _fillForm(cfg!);
        _editing = false;
        _loading = false;
      });
    } else {
      setState(() {
        _editing = true;
        _loading = false;
      });
    }
  }

  void _fillForm(AiConfig cfg) {
    _provider = aiProviderInfo(cfg.providerId);
    _key.text = cfg.apiKey;
    _base.text = cfg.providerId == 'custom' ? cfg.baseUrl : '';
    _name.text = cfg.customName;
    _models = [cfg.model];
    _model = cfg.model;
    _error = null;
    _fetching = false;
    _serial++;
    _debounce?.cancel();
  }

  void _pickProvider(AiProviderInfo p) {
    if (p.id == _provider.id) return;
    _debounce?.cancel();
    _serial++;
    setState(() {
      _provider = p;
      _key.clear();
      _base.clear();
      _name.clear();
      _models = const [];
      _model = null;
      _error = null;
      _fetching = false;
    });
  }

  void _scheduleFetch() {
    if (!_editing) return;
    _debounce?.cancel();
    final key = _key.text.trim();
    final p = _provider;
    final base = p.custom ? normalizeAiBase(_base.text) : p.baseUrl;
    final ready = p.custom
        ? AiConfig.validBase(base)
        : key.isNotEmpty;
    if (!ready) {
      _serial++;
      if (mounted) {
        setState(() {
          _fetching = false;
          _models = const [];
          _model = null;
          _error = null;
        });
      }
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 700), _loadModels);
  }

  Future<void> _loadModels() async {
    final p = _provider;
    final key = _key.text.trim();
    final base = p.custom ? normalizeAiBase(_base.text) : p.baseUrl;
    if (!p.custom && key.isEmpty) {
      setState(() {
        _error = 'Pasang API key dulu.';
        _models = const [];
        _model = null;
      });
      return;
    }
    if (p.custom && !AiConfig.validBase(base)) {
      setState(() {
        _error = 'Base URL belum valid (contoh: https://api.example.com/v1).';
        _models = const [];
        _model = null;
      });
      return;
    }
    final serial = ++_serial;
    setState(() {
      _fetching = true;
      _error = null;
    });
    try {
      final list = await _service.fetchModels(
        provider: p,
        baseUrl: base,
        apiKey: key,
      );
      if (!mounted || serial != _serial) return;
      setState(() {
        _fetching = false;
        _models = list;
        if (_model == null || !list.contains(_model)) {
          _model = list.contains('gpt-4o-mini')
              ? 'gpt-4o-mini'
              : (list.isNotEmpty ? list.first : null);
        }
      });
    } catch (e) {
      if (!mounted || serial != _serial) return;
      setState(() {
        _fetching = false;
        _models = const [];
        _model = null;
        _error = '$e';
      });
    }
  }

  Future<void> _start() async {
    final saved = _saved;
    if (!_editing && saved != null && saved.isComplete) {
      aiConfigNotifier.value = saved;
      Navigator.of(context).pop(true);
      return;
    }
    final provider = _provider;
    final key = _key.text.trim();
    final base = normalizeAiBase(_base.text);
    if (!provider.custom && key.isEmpty) {
      setState(() => _error = 'Pasang API key dulu, lalu tekan Mulai.');
      return;
    }
    if (provider.custom && !AiConfig.validBase(base)) {
      setState(() => _error = 'Base URL belum valid.');
      return;
    }
    final model = (_model ?? '').trim();
    if (model.isEmpty) {
      setState(() {
        _error = _models.isEmpty
            ? 'Tekan "Muat model" dulu untuk memilih model.'
            : 'Pilih model dulu.';
      });
      return;
    }
    final cfg = AiConfig(
      providerId: provider.id,
      model: model,
      customName: provider.custom
          ? (_name.text.trim().isEmpty ? 'Custom' : _name.text.trim())
          : '',
      baseUrl: provider.custom ? base : '',
      apiKey: key,
    );
    aiConfigNotifier.value = cfg;
    try {
      await _store.save(cfg);
    } catch (_) {
      // The session still works even if the support folder is read-only.
    }
    if (mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.clc;
    final size = MediaQuery.sizeOf(context);
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final maxH = math.max(280.0, size.height * 0.9 - keyboard);
    final saved = _saved;

    return Padding(
      padding: EdgeInsets.fromLTRB(10, 0, 10, 10 + keyboard),
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: 560),
          child: Material(
            color: Colors.transparent,
            child: Container(
              key: const ValueKey('ai-start-sheet'),
              constraints: BoxConstraints(maxHeight: maxH),
              decoration: BoxDecoration(
                color: c.surface,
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
              clipBehavior: Clip.antiAlias,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 8, 10),
                    child: Row(
                      children: [
                        const ClcLogo(size: 30, glow: true),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'AI CatsLoveCut',
                                style: TextStyle(
                                  fontFamily: 'SpaceGrotesk',
                                  fontSize: 17,
                                  fontWeight: FontWeight.w800,
                                  color: c.ink,
                                ),
                              ),
                              Text(
                                _editing
                                    ? 'Pasang API key untuk mulai'
                                    : 'Siap dijalankan di project',
                                style: TextStyle(fontSize: 11.5, color: c.muted),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: 'Tutup',
                          onPressed: () => Navigator.of(context).maybePop(),
                          icon: Icon(Icons.close_rounded, color: c.muted),
                        ),
                      ],
                    ),
                  ),
                  Divider(height: 1, color: c.border),
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                      child: _loading
                          ? Padding(
                              padding: const EdgeInsets.symmetric(vertical: 28),
                              child: Center(
                                child: CircularProgressIndicator(color: c.acid),
                              ),
                            )
                          : (!_editing && saved != null)
                          ? _connected(c, saved)
                          : _setup(c),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        FilledButton.icon(
                          key: const ValueKey('ai-start-go'),
                          onPressed: _loading || _fetching ? null : _start,
                          style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(52),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          icon: const Icon(Icons.play_arrow_rounded, size: 22),
                          label: const Text(
                            'Mulai',
                            style: TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        const SizedBox(height: 7),
                        Text(
                          'Jendela/ikon AI mengambang akan muncul di project. Tekan Stop di jendela AI untuk menutupnya.',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 11, color: c.muted),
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

  Widget _connected(ClcColors c, AiConfig cfg) {
    final ok = cfg.isComplete;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: c.acid.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: c.acid.withValues(alpha: 0.4)),
          ),
          child: Row(
            children: [
              Icon(
                ok ? Icons.check_circle_rounded : Icons.error_outline_rounded,
                color: ok ? c.acid : c.danger,
                size: 22,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'API key terpasang',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: c.ink,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${cfg.providerLabel} - ${cfg.model}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: c.muted),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            key: const ValueKey('ai-change-key'),
            onPressed: () => setState(() {
              _fillForm(cfg);
              _editing = true;
              _error = null;
            }),
            icon: Icon(Icons.key_rounded, size: 17, color: c.ink),
            label: Text(
              'Ganti API key',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: c.ink,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _setup(ClcColors c) {
    final p = _provider;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Pasang API key',
          style: TextStyle(
            fontFamily: 'SpaceGrotesk',
            fontSize: 22,
            fontWeight: FontWeight.w800,
            color: c.ink,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'Pilih provider, tempel API key, pilih model, lalu tekan Mulai.',
          style: TextStyle(fontSize: 12.5, height: 1.4, color: c.muted),
        ),
        const SizedBox(height: 14),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final item in aiProviders)
              InkWell(
                key: ValueKey('ai-start-provider-${item.id}'),
                borderRadius: BorderRadius.circular(10),
                onTap: _fetching ? null : () => _pickProvider(item),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: item.id == p.id
                        ? c.acid.withValues(alpha: 0.18)
                        : c.bg,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: item.id == p.id ? c.acid : c.border,
                    ),
                  ),
                  child: Text(
                    item.label,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: c.ink,
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 12),
        if (p.custom) ...[
          TextField(
            key: const ValueKey('ai-start-custom-name'),
            controller: _name,
            onChanged: (_) => setState(() {}),
            style: TextStyle(color: c.ink, fontSize: 13.5),
            decoration: InputDecoration(
              hintText: 'Nama provider (mis. My Local LLM)',
              hintStyle: TextStyle(color: c.muted, fontSize: 13),
              prefixIcon: Icon(Icons.badge_outlined, size: 19, color: c.muted),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            key: const ValueKey('ai-start-base'),
            controller: _base,
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: TextInputType.url,
            onChanged: (_) => _scheduleFetch(),
            style: TextStyle(color: c.ink, fontSize: 13.5),
            decoration: InputDecoration(
              hintText: 'Base URL (https://api.example.com/v1)',
              hintStyle: TextStyle(color: c.muted, fontSize: 13),
              prefixIcon: Icon(Icons.link_rounded, size: 19, color: c.muted),
            ),
          ),
          const SizedBox(height: 10),
        ],
        TextField(
          key: const ValueKey('ai-start-key'),
          controller: _key,
          obscureText: _obscure,
          autocorrect: false,
          enableSuggestions: false,
          keyboardType: TextInputType.visiblePassword,
          onChanged: (_) => _scheduleFetch(),
          style: TextStyle(color: c.ink, fontSize: 13.5),
          decoration: InputDecoration(
            hintText: p.custom ? 'API key (opsional)' : 'Tempel API key di sini',
            hintStyle: TextStyle(color: c.muted, fontSize: 13),
            prefixIcon: Icon(Icons.key_rounded, size: 19, color: c.muted),
            suffixIcon: IconButton(
              tooltip: _obscure ? 'Tampilkan key' : 'Sembunyikan key',
              onPressed: () => setState(() => _obscure = !_obscure),
              icon: Icon(
                _obscure
                    ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined,
                size: 18,
                color: c.muted,
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            OutlinedButton.icon(
              key: const ValueKey('ai-start-fetch'),
              onPressed: _fetching ? null : _loadModels,
              style: OutlinedButton.styleFrom(
                foregroundColor: c.ink,
                side: BorderSide(color: c.border),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
              ),
              icon: _fetching
                  ? SizedBox.square(
                      dimension: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: c.acid,
                      ),
                    )
                  : Icon(Icons.refresh_rounded, size: 17, color: c.muted),
              label: Text(
                _fetching ? 'Memuat model...' : 'Muat model',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: c.ink,
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                _models.isEmpty
                    ? 'Model muncul setelah key valid.'
                    : '${_models.length} model siap dipakai.',
                style: TextStyle(fontSize: 11.5, color: c.muted),
              ),
            ),
          ],
        ),
        if (_models.isNotEmpty) ...[
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            key: const ValueKey('ai-start-model'),
            value: _models.contains(_model) ? _model : null,
            isExpanded: true,
            dropdownColor: c.surfaceRaised,
            style: TextStyle(color: c.ink, fontSize: 13),
            decoration: InputDecoration(
              labelText: 'Model',
              labelStyle: TextStyle(color: c.muted, fontSize: 12),
              prefixIcon: Icon(Icons.memory_rounded, size: 18, color: c.muted),
            ),
            items: [
              for (final m in _models)
                DropdownMenuItem(
                  value: m,
                  child: Text(
                    m,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: c.ink, fontSize: 13),
                  ),
                ),
            ],
            onChanged: (v) => setState(() => _model = v),
          ),
        ],
        if (_error != null) ...[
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
                Icon(Icons.error_outline_rounded, size: 16, color: c.danger),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    _error!,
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
        if (_saved != null) ...[
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: () => setState(() {
                _fillForm(_saved!);
                _editing = false;
                _error = null;
              }),
              child: Text(
                'Batal',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                  color: c.muted,
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// The draggable floating AI assistant shown inside a project after the user presses
/// "Mulai". It starts as a CatsLoveCut bubble and expands into a chat panel.
class AiFloatingPanel extends StatefulWidget {
  const AiFloatingPanel({
    super.key,
    required this.onApply,
    required this.onStop,
  });

  /// Applies the prompt to the active project and returns the final reply/status.
  final Future<String> Function(
    String prompt,
    void Function(String status) onStatus,
  )
  onApply;

  /// Stops the assistant: the editor removes this floating window/icon.
  final VoidCallback onStop;

  @override
  State<AiFloatingPanel> createState() => _AiFloatingPanelState();
}

class _AiFloatingPanelState extends State<AiFloatingPanel> {
  Offset _pos = const Offset(16, 110);
  bool _minimized = true;
  bool _busy = false;
  String _status = '';
  final _ctrl = TextEditingController();
  final _focus = FocusNode(debugLabel: 'ai-floating-input');
  final _scroll = ScrollController();
  final List<AiChatMessage> _messages = const [
    AiChatMessage(fromUser: false, text: _aiGreeting),
  ].toList();

  @override
  void dispose() {
    _ctrl.dispose();
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _openPanel() {
    setState(() => _minimized = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_minimized) _focus.requestFocus();
    });
  }

  void _scrollEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      _scroll.animateTo(
        (_scroll.position.maxScrollExtent + 80).clamp(
          0.0,
          double.infinity,
        ),
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
      );
    });
  }

  Future<void> _send([String? preset]) async {
    final text = (preset ?? _ctrl.text).trim();
    if (text.isEmpty || _busy) return;
    _ctrl.clear();
    // Keep the caret in the input so the next command can be typed right away.
    if (preset == null) _focus.requestFocus();
    setState(() {
      _messages.add(AiChatMessage(fromUser: true, text: text));
      _busy = true;
      _status = 'AI membaca perintah...';
    });
    _scrollEnd();
    try {
      final result = await widget.onApply(text, (s) {
        if (mounted) setState(() => _status = s);
      });
      if (!mounted) return;
      setState(() {
        _messages.add(AiChatMessage(fromUser: false, text: result));
        _busy = false;
        _status = '';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _messages.add(AiChatMessage(fromUser: false, text: 'Gagal: $e'));
        _busy = false;
        _status = '';
      });
    }
    _scrollEnd();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final c = clcColorsFor();
    final hasAnswer = _messages.any(
      (m) => !m.fromUser && m.text != _aiGreeting,
    );
    final panelW = math.min(360.0, math.max(240.0, size.width - 24));
    final panelH = math.min(460.0, math.max(260.0, size.height - 150));
    final itemW = _minimized ? 58.0 : panelW;
    final itemH = _minimized ? 58.0 : panelH;
    final maxX = math.max(0.0, size.width - itemW - 8);
    final maxY = math.max(0.0, size.height - itemH - 8);
    final pos = Offset(_pos.dx.clamp(0.0, maxX), _pos.dy.clamp(0.0, maxY));

    void drag(Offset delta) {
      setState(() {
        _pos = Offset(
          (pos.dx + delta.dx).clamp(0.0, maxX),
          (pos.dy + delta.dy).clamp(0.0, maxY),
        );
      });
    }

    return Positioned(
      left: pos.dx,
      top: pos.dy,
      child: Material(
        color: Colors.transparent,
        child: _minimized
            ? _bubble(c, drag)
            : _panel(c, panelW, panelH, hasAnswer, drag),
      ),
    );
  }

  Widget _bubble(ClcColors c, void Function(Offset) drag) {
    return Tooltip(
      message: 'AI CatsLoveCut (geser / klik untuk buka)',
      child: GestureDetector(
        key: const ValueKey('ai-floating-bubble'),
        behavior: HitTestBehavior.opaque,
        onTap: _openPanel,
        onPanUpdate: (d) => drag(d.delta),
        child: Container(
          width: 58,
          height: 58,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: c.surfaceRaised.withValues(alpha: 0.94),
            border: Border.all(color: c.acid.withValues(alpha: 0.9), width: 1.4),
            boxShadow: [
              BoxShadow(
                color: c.halo.withValues(alpha: 0.45),
                blurRadius: 18,
                spreadRadius: 1,
              ),
              BoxShadow(
                color: c.shadow,
                blurRadius: 10,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Stack(
            alignment: Alignment.center,
            children: [
              const ClcLogo(size: 30, glow: true),
              Positioned(
                right: 10,
                top: 10,
                child: Icon(Icons.auto_awesome, size: 12, color: c.acid),
              ),
              if (_busy)
                Positioned(
                  right: 7,
                  bottom: 7,
                  child: SizedBox.square(
                    dimension: 11,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.8,
                      color: c.acid,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _panel(
    ClcColors c,
    double w,
    double h,
    bool hasAnswer,
    void Function(Offset) drag,
  ) {
    // When the AI has answered, the panel becomes glassy/transparent.
    final bg = hasAnswer
        ? c.surface.withValues(alpha: 0.14)
        : c.surface.withValues(alpha: 0.97);
    final border = c.borderStrong.withValues(alpha: hasAnswer ? 0.55 : 1);
    final bubbleUser = hasAnswer
        ? c.acid.withValues(alpha: 0.30)
        : c.acid.withValues(alpha: 0.88);
    final bubbleAi = hasAnswer
        ? c.surfaceRaised.withValues(alpha: 0.22)
        : c.surfaceRaised.withValues(alpha: 0.92);
    final fieldFill = hasAnswer
        ? c.bg.withValues(alpha: 0.14)
        : c.bg.withValues(alpha: 0.72);
    final count = _messages.length + (_busy ? 1 : 0);

    return AnimatedContainer(
      key: const ValueKey('ai-floating-panel'),
      duration: const Duration(milliseconds: 180),
      width: w,
      height: h,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: border),
        boxShadow: [
          BoxShadow(
            color: c.shadow.withValues(alpha: hasAnswer ? 0.18 : 0.5),
            blurRadius: hasAnswer ? 14 : 22,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanUpdate: (d) => drag(d.delta),
            child: MouseRegion(
              cursor: SystemMouseCursors.move,
              child: Container(
                height: 46,
                padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
                decoration: BoxDecoration(
                  color: hasAnswer
                      ? c.surface.withValues(alpha: 0.10)
                      : Colors.transparent,
                  border: Border(
                    bottom: BorderSide(
                      color: c.border.withValues(alpha: 0.7),
                    ),
                  ),
                ),
                child: Row(
                  children: [
                    const ClcLogo(size: 20, glow: true),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'AI CatsLoveCut',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: c.ink,
                          fontSize: 13,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    TextButton.icon(
                      key: const ValueKey('ai-stop'),
                      onPressed: widget.onStop,
                      style: TextButton.styleFrom(
                        foregroundColor: c.danger,
                        padding: const EdgeInsets.symmetric(horizontal: 7),
                        minimumSize: const Size(0, 32),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        visualDensity: VisualDensity.compact,
                      ),
                      icon: const Icon(Icons.stop_circle_outlined, size: 17),
                      label: const Text(
                        'Stop',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Kecilkan',
                      onPressed: () => setState(() => _minimized = true),
                      visualDensity: VisualDensity.compact,
                      icon: Icon(
                        Icons.remove_rounded,
                        color: c.muted,
                        size: 20,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 0),
            child: Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                _chip(c, 'Buat JJ', () => _send('buatkan jj jedag jedug')),
                _chip(c, 'Transisi', () => _send('buatkan transisi dari 2 foto')),
                _chip(c, 'Judul neon', () => _send('buatkan judul neon')),
              ],
            ),
          ),
          Expanded(
            child: ListView.builder(
              controller: _scroll,
              padding: const EdgeInsets.fromLTRB(10, 10, 10, 8),
              itemCount: count,
              itemBuilder: (_, i) {
                if (i >= _messages.length) {
                  return Align(
                    alignment: Alignment.centerLeft,
                    child: Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 9,
                      ),
                      constraints: BoxConstraints(maxWidth: w * 0.86),
                      decoration: BoxDecoration(
                        color: bubbleAi,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: c.border.withValues(alpha: 0.7),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox.square(
                            dimension: 13,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: c.acid,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              _status.isEmpty ? 'AI memproses...' : _status,
                              style: TextStyle(
                                color: c.ink,
                                fontSize: 12,
                                height: 1.35,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                }
                final m = _messages[i];
                final user = m.fromUser;
                return Align(
                  alignment: user
                      ? Alignment.centerRight
                      : Alignment.centerLeft,
                  child: Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 9,
                    ),
                    constraints: BoxConstraints(maxWidth: w * 0.84),
                    decoration: BoxDecoration(
                      color: user ? bubbleUser : bubbleAi,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: c.border.withValues(alpha: 0.7),
                      ),
                    ),
                    child: Text(
                      m.text,
                      style: TextStyle(
                        color: user && !hasAnswer ? c.acidInk : c.ink,
                        fontSize: 12.5,
                        height: 1.35,
                        fontWeight: user ? FontWeight.w700 : FontWeight.w500,
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
            child: Row(
              children: [
                Expanded(
                  child: Focus(
                    canRequestFocus: false,
                    skipTraversal: true,
                    onKeyEvent: (node, event) {
                      if (event is! KeyDownEvent) {
                        return KeyEventResult.ignored;
                      }
                      final key = event.logicalKey;
                      final isEnter =
                          key == LogicalKeyboardKey.enter ||
                          key == LogicalKeyboardKey.numpadEnter;
                      if (!isEnter) return KeyEventResult.ignored;
                      // Shift+Enter inserts a newline; plain Enter sends.
                      if (HardwareKeyboard.instance.isShiftPressed) {
                        return KeyEventResult.ignored;
                      }
                      _send();
                      return KeyEventResult.handled;
                    },
                    child: TextField(
                      key: const ValueKey('ai-floating-input'),
                      controller: _ctrl,
                      focusNode: _focus,
                      minLines: 1,
                      maxLines: 3,
                      textInputAction: TextInputAction.send,
                      style: TextStyle(color: c.ink, fontSize: 12.5),
                    decoration: InputDecoration(
                      hintText: 'Minta AI edit/buat JJ...',
                      hintStyle: TextStyle(color: c.muted, fontSize: 12.5),
                      isDense: true,
                      filled: true,
                      fillColor: fieldFill,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: c.border),
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: c.border),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(12),
                        borderSide: BorderSide(color: c.acid),
                      ),
                    ),
                      onSubmitted: (_) => _send(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                SizedBox(
                  width: 42,
                  height: 42,
                  child: FilledButton(
                    key: const ValueKey('ai-floating-send'),
                    onPressed: _busy ? null : _send,
                    style: FilledButton.styleFrom(padding: EdgeInsets.zero),
                    child: _busy
                        ? SizedBox.square(
                            dimension: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: c.acidInk,
                            ),
                          )
                        : Icon(
                            Icons.send_rounded,
                            size: 18,
                            color: c.acidInk,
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

  Widget _chip(ClcColors c, String label, VoidCallback onTap) {
    return InkWell(
      onTap: _busy ? null : onTap,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: c.acid.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: c.acid.withValues(alpha: 0.45)),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: c.ink,
            fontSize: 11,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }
}
