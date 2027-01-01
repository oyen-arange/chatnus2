import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:catslovecut/clc_ai.dart';

void main() {
  test('base URLs normalize bare hosts and trailing slashes', () {
    expect(normalizeAiBase('  api.example.com/v1/// '), 'https://api.example.com/v1');
    expect(normalizeAiBase('http://localhost:11434/v1/'), 'http://localhost:11434/v1');
    expect(normalizeAiBase(''), '');
  });

  test('config round-trips through JSON and validates completeness', () {
    const cfg = AiConfig(
      providerId: 'custom',
      model: 'qwen2.5:7b',
      customName: 'Ollama',
      baseUrl: 'http://localhost:11434/v1',
      apiKey: '',
    );
    final back = AiConfig.fromJson(jsonDecode(jsonEncode(cfg.toJson())));
    expect(back, isNotNull);
    expect(back!.providerId, 'custom');
    expect(back.model, 'qwen2.5:7b');
    expect(back.providerLabel, 'Ollama');
    expect(back.effectiveBase, 'http://localhost:11434/v1');
    expect(back.isComplete, isTrue, reason: 'a local endpoint needs no API key');
    expect(AiConfig.fromJson({'provider': 'openai'}), isNull);
    expect(AiConfig.fromJson('nonsense'), isNull);

    const keyed = AiConfig(providerId: 'openai', model: 'gpt-4o-mini');
    expect(keyed.isComplete, isFalse, reason: 'hosted providers require a key');
    expect(keyed.copyWith(apiKey: 'sk-test').isComplete, isTrue);
    expect(
      const AiConfig(providerId: 'custom', model: 'm', customName: 'x', baseUrl: 'not a url')
          .isComplete,
      isFalse,
    );
  });

  test('model lists drop obvious non-chat endpoints and sort by name', () {
    expect(
      prepareAiModels('openai', [
        'gpt-4o-mini',
        'text-embedding-3-small',
        'gpt-4.1',
        'dall-e-3',
        'gpt-4o-mini',
        'o3-mini',
        'whisper-1',
        'gpt-image-1',
      ]),
      ['gpt-4.1', 'gpt-4o-mini', 'o3-mini'],
    );
    expect(
      prepareAiModels('groq', ['llama-3.3-70b-versatile', 'whisper-large-v3']),
      ['llama-3.3-70b-versatile'],
    );
    expect(
      prepareAiModels('custom', ['z-model', 'a-model']),
      ['a-model', 'z-model'],
    );
    // An unfamiliar future family still shows up rather than an empty picker.
    expect(prepareAiModels('openai', ['future-model']), ['future-model']);
  });

  test('config store saves, loads and clears ai_config.json', () async {
    final dir = await Directory.systemTemp.createTemp('clc-ai-test-');
    addTearDown(() async {
      if (dir.existsSync()) await dir.delete(recursive: true);
    });
    final store = AiConfigStore(directory: () async => dir);
    expect(await store.load(), isNull);
    const cfg = AiConfig(
      providerId: 'anthropic',
      model: 'claude-sonnet-4-5',
      apiKey: 'sk-ant-test',
    );
    await store.save(cfg);
    expect(File('${dir.path}${Platform.pathSeparator}ai_config.json').existsSync(), isTrue);
    final loaded = await store.load();
    expect(loaded?.providerId, 'anthropic');
    expect(loaded?.model, 'claude-sonnet-4-5');
    expect(loaded?.apiKey, 'sk-ant-test');
    await store.clear();
    expect(await store.load(), isNull);
  });

  test('fetchModels and chat talk to an OpenAI-compatible endpoint', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final seen = <String>[];
    final bodies = <Map<String, dynamic>>[];
    server.listen((req) async {
      seen.add('${req.method} ${req.uri.path}');
      final res = req.response;
      if (req.uri.path == '/v1/models') {
        res.headers.contentType = ContentType.json;
        res.write(
          jsonEncode({
            'data': [
              {'id': 'text-embedding-3-small'},
              {'id': 'gpt-4o-mini'},
              {'id': 'gpt-4.1'},
            ],
          }),
        );
      } else if (req.uri.path == '/v1/chat/completions') {
        final raw = await utf8.decoder.bind(req).join();
        bodies.add(jsonDecode(raw) as Map<String, dynamic>);
        res.headers.contentType = ContentType.json;
        if (req.headers.value('authorization') != 'Bearer sk-local') {
          res.statusCode = 401;
          res.write(jsonEncode({'error': {'message': 'bad key'}}));
        } else {
          res.write(
            jsonEncode({
              'choices': [
                {
                  'message': {'content': 'Halo dari server lokal'},
                },
              ],
            }),
          );
        }
      } else {
        res.statusCode = 404;
        res.write('{}');
      }
      await res.close();
    });

    final base = 'http://127.0.0.1:${server.port}/v1';
    final service = const AiService();
    final models = await service.fetchModels(
      provider: aiProviderInfo('openai'),
      baseUrl: base,
      apiKey: 'sk-local',
    );
    expect(models, ['gpt-4.1', 'gpt-4o-mini']);

    final cfg = AiConfig(
      providerId: 'custom',
      model: 'gpt-4o-mini',
      customName: 'Local',
      baseUrl: base,
      apiKey: 'sk-local',
    );
    final reply = await service.chat(
      cfg,
      history: const [AiTurn.assistant('Halo')],
      userText: 'Buat caption singkat',
    );
    expect(reply, 'Halo dari server lokal');
    expect(seen, ['GET /v1/models', 'POST /v1/chat/completions']);
    expect(bodies.single['model'], 'gpt-4o-mini');
    final messages = bodies.single['messages'] as List;
    expect(messages.first['role'], 'system');
    expect(messages[1], {'role': 'assistant', 'content': 'Halo'});
    expect(messages.last, {'role': 'user', 'content': 'Buat caption singkat'});

    final bad = AiConfig(
      providerId: 'custom',
      model: 'gpt-4o-mini',
      customName: 'Local',
      baseUrl: base,
      apiKey: 'wrong',
    );
    await expectLater(
      service.chat(bad, history: const [], userText: 'Halo'),
      throwsA(
        isA<AiApiException>().having(
          (e) => e.message,
          'message',
          contains('Akses ditolak (401)'),
        ),
      ),
    );
  });
}
