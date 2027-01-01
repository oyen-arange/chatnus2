// CatsLoveCut's AI layer: provider catalogue, local configuration, automatic model discovery
// and text/vision chat through OpenAI-compatible, Anthropic and Gemini APIs.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

enum AiProtocol { openAi, anthropic, gemini }

class AiProviderInfo {
  const AiProviderInfo({
    required this.id,
    required this.label,
    required this.baseUrl,
    required this.protocol,
    this.custom = false,
    this.note = '',
  });

  final String id, label, baseUrl, note;
  final AiProtocol protocol;
  final bool custom;
}

/// Providers with a public, OpenAI-compatible (or native) model listing.
const aiProviders = <AiProviderInfo>[
  AiProviderInfo(
    id: 'openai',
    label: 'OpenAI',
    baseUrl: 'https://api.openai.com/v1',
    protocol: AiProtocol.openAi,
    note: 'GPT',
  ),
  AiProviderInfo(
    id: 'anthropic',
    label: 'Anthropic',
    baseUrl: 'https://api.anthropic.com',
    protocol: AiProtocol.anthropic,
    note: 'Claude',
  ),
  AiProviderInfo(
    id: 'google',
    label: 'Google Gemini',
    baseUrl: 'https://generativelanguage.googleapis.com/v1beta',
    protocol: AiProtocol.gemini,
    note: 'Gemini',
  ),
  AiProviderInfo(
    id: 'groq',
    label: 'Groq',
    baseUrl: 'https://api.groq.com/openai/v1',
    protocol: AiProtocol.openAi,
    note: 'Llama / GPT-OSS',
  ),
  AiProviderInfo(
    id: 'deepseek',
    label: 'DeepSeek',
    baseUrl: 'https://api.deepseek.com/v1',
    protocol: AiProtocol.openAi,
    note: 'DeepSeek',
  ),
  AiProviderInfo(
    id: 'openrouter',
    label: 'OpenRouter',
    baseUrl: 'https://openrouter.ai/api/v1',
    protocol: AiProtocol.openAi,
    note: 'Many models',
  ),
  AiProviderInfo(
    id: 'mistral',
    label: 'Mistral',
    baseUrl: 'https://api.mistral.ai/v1',
    protocol: AiProtocol.openAi,
    note: 'Mistral',
  ),
  AiProviderInfo(
    id: 'together',
    label: 'Together AI',
    baseUrl: 'https://api.together.xyz/v1',
    protocol: AiProtocol.openAi,
    note: 'Open models',
  ),
  AiProviderInfo(
    id: 'custom',
    label: 'Other / Custom',
    baseUrl: '',
    protocol: AiProtocol.openAi,
    custom: true,
    note: 'Base + API key',
  ),
];

AiProviderInfo aiProviderInfo(String id) => aiProviders.firstWhere(
  (p) => p.id == id,
  orElse: () => aiProviders.last,
);

/// Trims slashes and adds https:// when the person typed a bare host.
String normalizeAiBase(String raw) {
  var b = raw.trim();
  if (b.isEmpty) return '';
  if (!RegExp(r'^https?://', caseSensitive: false).hasMatch(b)) {
    b = 'https://$b';
  }
  return b.replaceAll(RegExp(r'/+$'), '');
}

/// The saved provider settings. Stored as JSON in the app support folder.
@immutable
class AiConfig {
  const AiConfig({
    required this.providerId,
    required this.model,
    this.customName = '',
    this.baseUrl = '',
    this.apiKey = '',
  });

  final String providerId;
  final String model;
  final String customName;
  final String baseUrl;
  final String apiKey;

  AiProviderInfo get provider => aiProviderInfo(providerId);

  String get providerLabel =>
      provider.custom && customName.trim().isNotEmpty
      ? customName.trim()
      : provider.label;

  String get effectiveBase => provider.custom
      ? normalizeAiBase(baseUrl)
      : normalizeAiBase(provider.baseUrl);

  /// True for an absolute http(s) URL with a host and no spaces. Shared with the setup form.
  static bool validBase(String raw) {
    final b = normalizeAiBase(raw);
    if (b.isEmpty || RegExp(r'\s').hasMatch(b)) return false;
    final u = Uri.tryParse(b);
    return u != null &&
        (u.scheme == 'http' || u.scheme == 'https') &&
        u.host.isNotEmpty;
  }

  bool get isComplete =>
      model.trim().isNotEmpty &&
      (provider.custom ? validBase(baseUrl) : apiKey.trim().isNotEmpty);

  AiConfig copyWith({
    String? providerId,
    String? model,
    String? customName,
    String? baseUrl,
    String? apiKey,
  }) => AiConfig(
    providerId: providerId ?? this.providerId,
    model: model ?? this.model,
    customName: customName ?? this.customName,
    baseUrl: baseUrl ?? this.baseUrl,
    apiKey: apiKey ?? this.apiKey,
  );

  Map<String, Object?> toJson() => {
    'provider': providerId,
    'customName': customName,
    'baseUrl': baseUrl,
    'apiKey': apiKey,
    'model': model,
  };

  static AiConfig? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final providerId = raw['provider'];
    final model = raw['model'];
    if (providerId is! String || model is! String) return null;
    return AiConfig(
      providerId: providerId,
      model: model,
      customName: raw['customName'] is String ? raw['customName'] as String : '',
      baseUrl: raw['baseUrl'] is String ? raw['baseUrl'] as String : '',
      apiKey: raw['apiKey'] is String ? raw['apiKey'] as String : '',
    );
  }
}

class AiConfigStore {
  const AiConfigStore({this.directory});

  /// Tests pass a temporary directory; the app uses its support folder.
  final Future<Directory> Function()? directory;

  Future<File> _file() async {
    final dir = await (directory?.call() ?? getApplicationSupportDirectory());
    if (!dir.existsSync()) {
      await dir.create(recursive: true);
    }
    return File('${dir.path}${Platform.pathSeparator}ai_config.json');
  }

  Future<AiConfig?> load() async {
    try {
      final f = await _file();
      if (!f.existsSync()) return null;
      return AiConfig.fromJson(jsonDecode(f.readAsStringSync()));
    } catch (_) {
      return null;
    }
  }

  Future<void> save(AiConfig config) async {
    final dir = await (directory?.call() ?? getApplicationSupportDirectory());
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    final f = File('${dir.path}${Platform.pathSeparator}ai_config.json');
    f.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(config.toJson()));
  }

  Future<void> clear() async {
    try {
      final f = await _file();
      if (f.existsSync()) await f.delete();
    } catch (_) {}
  }
}

/// The shared, currently active configuration. Listeners keep the top bar's AI badge in sync.
final aiConfigNotifier = ValueNotifier<AiConfig?>(null);
const aiConfigStore = AiConfigStore();

Future<void> loadAiConfig() async {
  aiConfigNotifier.value = await aiConfigStore.load();
}

class AiAttachment {
  const AiAttachment({
    required this.name,
    required this.mime,
    required this.bytes,
  });

  final String name, mime;
  final Uint8List bytes;

  bool get isImage => mime.startsWith('image/');
}

class AiTurn {
  const AiTurn.user(this.text, {this.image}) : role = 'user';
  const AiTurn.assistant(this.text) : role = 'assistant', image = null;

  final String role, text;
  final AiAttachment? image;

  bool get isUser => role == 'user';
}

class AiApiException implements Exception {
  const AiApiException(this.message, {this.status});

  final String message;
  final int? status;

  @override
  String toString() => message;
}

typedef _Response = ({int status, String body});

/// Talks to the configured provider. Kept as a class so pages and tests can inject a fake.
class AiService {
  const AiService();

  static const systemPrompt =
      'Kamu adalah asisten kreatif di CatsLoveCut, aplikasi edit video dan motion graphics. '
      'Jawab dalam bahasa yang dipakai pengguna, ringkas, praktis, dan langsung bisa dikerjakan. '
      'Untuk saran edit video, sebutkan langkah, durasi, rasio, dan teks layar bila relevan.';

  Future<_Response> _send(
    String method,
    Uri uri, {
    Map<String, String> headers = const {},
    Object? body,
    Duration timeout = const Duration(seconds: 90),
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    try {
      final req = await client
          .openUrl(method, uri)
          .timeout(const Duration(seconds: 25));
      headers.forEach(req.headers.set);
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (body != null) {
        req.headers.contentType = ContentType.json;
        req.add(utf8.encode(jsonEncode(body)));
      }
      final res = await req.close().timeout(timeout);
      final text = await utf8.decoder.bind(res).join().timeout(timeout);
      return (status: res.statusCode, body: text);
    } on TimeoutException {
      throw const AiApiException(
        'Server tidak menjawab (timeout). Periksa koneksi lalu coba lagi.',
      );
    } on SocketException catch (e) {
      throw AiApiException(
        'Tidak bisa terhubung ke server: ${e.message}. Periksa base URL dan internet.',
      );
    } on HandshakeException {
      throw const AiApiException(
        'Koneksi HTTPS gagal. Periksa base URL atau sertifikat server.',
      );
    } on HttpException catch (e) {
      throw AiApiException('Permintaan HTTP gagal: ${e.message}');
    } on FormatException catch (e) {
      throw AiApiException('Alamat server tidak valid: ${e.message}');
    } finally {
      client.close(force: true);
    }
  }

  String _errorFrom(_Response r) {
    String? detail;
    try {
      final j = jsonDecode(r.body);
      if (j is Map) {
        final e = j['error'];
        if (e is Map && e['message'] is String) {
          detail = e['message'] as String;
        } else if (e is String) {
          detail = e;
        } else if (j['message'] is String) {
          detail = j['message'] as String;
        } else if (j['detail'] is String) {
          detail = j['detail'] as String;
        }
      }
    } catch (_) {}
    final msg = detail?.trim();
    if (r.status == 401 || r.status == 403) {
      return msg == null || msg.isEmpty
          ? 'Akses ditolak (${r.status}). Periksa API key.'
          : 'Akses ditolak (${r.status}): $msg';
    }
    if (r.status == 404) {
      return msg == null || msg.isEmpty
          ? 'Endpoint tidak ditemukan (404). Periksa base URL.'
          : 'Tidak ditemukan (404): $msg';
    }
    if (r.status == 429) {
      return msg == null || msg.isEmpty
          ? 'Kuota atau rate limit tercapai (429). Coba lagi nanti.'
          : 'Rate limit (429): $msg';
    }
    return msg == null || msg.isEmpty
        ? 'Permintaan gagal (HTTP ${r.status}).'
        : msg;
  }

  /// Lists model ids from the provider. Needs only provider kind, base and key, so it also
  /// works while the person is still filling in the form.
  Future<List<String>> fetchModels({
    required AiProviderInfo provider,
    required String baseUrl,
    required String apiKey,
    AiAttachment? probe,
  }) async {
    final base = normalizeAiBase(baseUrl);
    if (base.isEmpty) {
      throw const AiApiException('Isi base URL terlebih dahulu.');
    }
    final key = apiKey.trim();
    if (!provider.custom && key.isEmpty) {
      throw const AiApiException('Isi API key terlebih dahulu.');
    }
    final Uri uri;
    final headers = <String, String>{};
    switch (provider.protocol) {
      case AiProtocol.openAi:
        uri = Uri.parse('$base/models');
        if (key.isNotEmpty) headers['Authorization'] = 'Bearer $key';
        if (provider.id == 'openrouter') {
          headers['HTTP-Referer'] = 'https://catslovecut.app';
          headers['X-Title'] = 'CatsLoveCut';
        }
      case AiProtocol.anthropic:
        uri = Uri.parse('$base/v1/models');
        if (key.isNotEmpty) {
          headers['x-api-key'] = key;
          headers['anthropic-version'] = '2023-06-01';
        }
      case AiProtocol.gemini:
        uri = Uri.parse('$base/models').replace(
          queryParameters: {if (key.isNotEmpty) 'key': key},
        );
        if (key.isNotEmpty) headers['x-goog-api-key'] = key;
    }
    final r = await _send('GET', uri, headers: headers);
    if (r.status < 200 || r.status >= 300) throw AiApiException(_errorFrom(r));
    final decoded = jsonDecode(r.body);
    final raw = <String>[];
    if (decoded is Map) {
      final list = decoded['data'] ?? decoded['models'];
      if (list is List) {
        for (final item in list) {
          if (item is String) {
            raw.add(item);
          } else if (item is Map) {
            final id = item['id'] ?? item['name'] ?? item['model'];
            if (id is! String) continue;
            if (provider.protocol == AiProtocol.gemini) {
              final methods = item['supportedGenerationMethods'];
              if (methods is List &&
                  !methods.contains('generateContent')) {
                continue;
              }
              raw.add(id.replaceFirst(RegExp(r'^models/'), ''));
            } else {
              raw.add(id);
            }
          }
        }
      }
    }
    final models = prepareAiModels(provider.id, raw);
    if (models.isEmpty) {
      throw const AiApiException(
        'Provider tidak mengembalikan model yang bisa dipakai. Periksa API key atau base URL.',
      );
    }
    return models;
  }

  /// Sends the whole conversation plus the new user turn and returns the assistant's text.
  Future<String> chat(
    AiConfig config, {
    required List<AiTurn> history,
    required String userText,
    AiAttachment? image,
  }) async {
    if (!config.isComplete) {
      throw const AiApiException('Konfigurasi AI belum lengkap.');
    }
    final base = config.effectiveBase;
    final key = config.apiKey.trim();
    final turns = [
      ...history,
      AiTurn.user(userText, image: image),
    ];
    switch (config.provider.protocol) {
      case AiProtocol.openAi:
        final uri = Uri.parse('$base/chat/completions');
        final headers = <String, String>{
          if (key.isNotEmpty) 'Authorization': 'Bearer $key',
          if (config.providerId == 'openrouter') ...{
            'HTTP-Referer': 'https://catslovecut.app',
            'X-Title': 'CatsLoveCut',
          },
        };
        final r = await _send(
          'POST',
          uri,
          headers: headers,
          body: {
            'model': config.model,
            'messages': [
              {'role': 'system', 'content': systemPrompt},
              for (final t in turns)
                {
                  'role': t.role,
                  'content': t.image == null && t.role == 'assistant'
                      ? t.text
                      : t.image == null
                      ? t.text
                      : [
                          {'type': 'text', 'text': t.text},
                          {
                            'type': 'image_url',
                            'image_url': {
                              'url':
                                  'data:${t.image!.mime};base64,${base64Encode(t.image!.bytes)}',
                            },
                          },
                        ],
                },
            ],
          },
          timeout: const Duration(seconds: 120),
        );
        if (r.status < 200 || r.status >= 300) {
          throw AiApiException(_errorFrom(r));
        }
        final j = jsonDecode(r.body);
        final choices = j is Map ? j['choices'] : null;
        if (choices is List && choices.isNotEmpty) {
          final message = choices.first is Map
              ? (choices.first as Map)['message']
              : null;
          final content = message is Map ? message['content'] : null;
          if (content is String) return content.trim();
          if (content is List) {
            final out = content
                .whereType<Map>()
                .map((p) => p['text'])
                .whereType<String>()
                .join();
            if (out.trim().isNotEmpty) return out.trim();
          }
        }
        throw const AiApiException('Jawaban AI kosong atau formatnya tidak dikenal.');

      case AiProtocol.anthropic:
        final uri = Uri.parse('$base/v1/messages');
        final r = await _send(
          'POST',
          uri,
          headers: {
            if (key.isNotEmpty) 'x-api-key': key,
            'anthropic-version': '2023-06-01',
          },
          body: {
            'model': config.model,
            'max_tokens': 2048,
            'system': systemPrompt,
            'messages': [
              for (final t in turns)
                {
                  'role': t.role,
                  'content': t.image == null
                      ? t.text
                      : [
                          {
                            'type': 'image',
                            'source': {
                              'type': 'base64',
                              'media_type': t.image!.mime,
                              'data': base64Encode(t.image!.bytes),
                            },
                          },
                          {'type': 'text', 'text': t.text},
                        ],
                },
            ],
          },
          timeout: const Duration(seconds: 120),
        );
        if (r.status < 200 || r.status >= 300) {
          throw AiApiException(_errorFrom(r));
        }
        final j = jsonDecode(r.body);
        final content = j is Map ? j['content'] : null;
        if (content is List) {
          final out = content
              .whereType<Map>()
              .where((p) => p['type'] == 'text')
              .map((p) => p['text'])
              .whereType<String>()
              .join();
          if (out.trim().isNotEmpty) return out.trim();
        }
        throw const AiApiException('Jawaban AI kosong atau formatnya tidak dikenal.');

      case AiProtocol.gemini:
        final model = config.model.replaceFirst(RegExp(r'^models/'), '');
        final uri = Uri.parse('$base/models/$model:generateContent').replace(
          queryParameters: {if (key.isNotEmpty) 'key': key},
        );
        final r = await _send(
          'POST',
          uri,
          headers: {if (key.isNotEmpty) 'x-goog-api-key': key},
          body: {
            'system_instruction': {
              'parts': [
                {'text': systemPrompt},
              ],
            },
            'contents': [
              for (final t in turns)
                {
                  'role': t.role == 'assistant' ? 'model' : 'user',
                  'parts': [
                    if (t.image != null)
                      {
                        'inline_data': {
                          'mime_type': t.image!.mime,
                          'data': base64Encode(t.image!.bytes),
                        },
                      },
                    {'text': t.text},
                  ],
                },
            ],
          },
          timeout: const Duration(seconds: 120),
        );
        if (r.status < 200 || r.status >= 300) {
          throw AiApiException(_errorFrom(r));
        }
        final j = jsonDecode(r.body);
        if (j is Map) {
          final feedback = j['promptFeedback'];
          if (feedback is Map && feedback['blockReason'] is String) {
            throw AiApiException(
              'Permintaan diblokir oleh filter keamanan: ${feedback['blockReason']}.',
            );
          }
          final candidates = j['candidates'];
          if (candidates is List && candidates.isNotEmpty) {
            final first = candidates.first;
            final content = first is Map ? first['content'] : null;
            final parts = content is Map ? content['parts'] : null;
            if (parts is List) {
              final out = parts
                  .whereType<Map>()
                  .map((p) => p['text'])
                  .whereType<String>()
                  .join();
              if (out.trim().isNotEmpty) return out.trim();
            }
          }
        }
        throw const AiApiException('Jawaban AI kosong atau formatnya tidak dikenal.');
    }
  }
}

/// Sorts model ids and hides obvious non-chat endpoints for the best-known providers.
List<String> prepareAiModels(String providerId, Iterable<String> raw) {
  final ids = raw.map((e) => e.trim()).where((e) => e.isNotEmpty).toSet();
  Iterable<String> out = ids;
  if (providerId == 'openai') {
    final chat = RegExp(
      r'^(gpt-|chatgpt-|o\d)',
      caseSensitive: false,
    );
    final notChat = RegExp(
      r'(realtime|audio|tts|transcribe|image|embedding|moderation|dall|search|sora|whisper|diarization|codex-mini)',
      caseSensitive: false,
    );
    out = ids.where((m) => chat.hasMatch(m) && !notChat.hasMatch(m));
  } else if (providerId == 'groq') {
    out = ids.where(
      (m) => !RegExp(
        r'(whisper|tts|embed|guard|playai)',
        caseSensitive: false,
      ).hasMatch(m),
    );
  } else if (providerId == 'mistral') {
    out = ids.where(
      (m) => !RegExp(
        r'(embed|moderation|ocr|audio|voxtral)',
        caseSensitive: false,
      ).hasMatch(m),
    );
  } else if (providerId == 'together') {
    out = ids.where(
      (m) => !RegExp(
        r'(embed|rerank|image|video|audio|whisper|moderation)',
        caseSensitive: false,
      ).hasMatch(m),
    );
  }
  final list = out.toList()..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  // Keep the original set if the filter was too strict for a future naming scheme.
  if (list.isEmpty && ids.isNotEmpty) {
    return ids.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  }
  return list;
}
