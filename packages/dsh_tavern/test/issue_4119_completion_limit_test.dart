import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dsh_tavern/dsh_tavern.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import 'spreset_engine_test.dart' show SPresetHost;

const _official = 'https://api.openai.com/v1';
const _generic = 'https://example.invalid/v1';
const _limit = 147;

TavernModelConfig _config(String url, {bool deepseek = false}) => TavernModelConfig(
  baseUrl: url,
  apiKey: () async => 'synthetic-key-never-sent-externally',
  model: 'synthetic-reasoning-model',
  deepseek: deepseek,
);

Uint8List _card() => Uint8List.fromList(
  utf8.encode(
    jsonEncode({
      'spec': 'chara_card_v3',
      'spec_version': '3.0',
      'data': {
        'name': 'Test whale',
        'description': '',
        'personality': '',
        'scenario': '',
        'first_mes': 'Welcome.',
        'alternate_greetings': [],
        'mes_example': '',
        'system_prompt': '',
        'post_history_instructions': '',
        'creator_notes': '',
        'tags': [],
        'extensions': {},
      },
    }),
  ),
);

class _LoopbackFixture {
  _LoopbackFixture._(this.server) {
    server.listen((request) async {
      final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map<String, Object?>;
      received.add(body);
      paths.add(request.uri.path);
      if (strictOfficial &&
          (body.containsKey('max_tokens') || expectLimit != null && body['max_completion_tokens'] != expectLimit)) {
        request.response.statusCode = 400;
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'error': {
              'message': 'Unsupported parameter: max_tokens. Use max_completion_tokens instead.',
              'type': 'invalid_request_error',
              'param': 'max_tokens',
              'code': 'unsupported_parameter',
            },
          }),
        );
      } else if (forceError) {
        request.response.statusCode = 400;
        request.response.write('{"error":{"code":"unsupported_parameter","param":"temperature"}}');
      } else if (body['stream'] == true) {
        request.response.headers.set(HttpHeaders.contentTypeHeader, 'text/event-stream');
        request.response.write(
          'data: ${jsonEncode({
            'choices': [
              {
                'index': 0,
                'delta': {'content': 'A fixture reply'},
              },
            ],
          })}\n\n',
        );
        request.response.write(
          'data: ${jsonEncode({
            'choices': [
              {'index': 0, 'delta': {}, 'finish_reason': 'stop'},
            ],
          })}\n\n',
        );
        request.response.write('data: [DONE]\n\n');
      } else {
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'choices': [
              {
                'index': 0,
                'message': {'content': 'A fixture reply'},
                'finish_reason': 'stop',
              },
            ],
          }),
        );
      }
      await request.response.close();
    });
  }
  final HttpServer server;
  final received = <Map<String, Object?>>[];
  final targets = <Uri>[];
  final paths = <String>[];
  bool strictOfficial = false;
  bool forceError = false;
  int? expectLimit;
  static Future<_LoopbackFixture> open() async {
    final fixture = _LoopbackFixture._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));
    addTearDown(() => fixture.server.close(force: true));
    return fixture;
  }

  TavernModelClient get model => TavernModelClient(clientFactory: () => _LocalOnlyClient(this));
}

// Forward the exact encoded request bytes to a real, isolated HTTP server.
// The configured URL (official or third party) is observed but is NEVER
// opened. This validates request-body/transport behavior, not a live model.
class _LocalOnlyClient extends http.BaseClient {
  _LocalOnlyClient(this.fixture);
  final _LoopbackFixture fixture;
  final _http = http.Client();
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    fixture.targets.add(request.url);
    final local = http.Request(
      request.method,
      Uri(scheme: 'http', host: '127.0.0.1', port: fixture.server.port, path: request.url.path),
    );
    local.headers.addAll(request.headers);
    local.bodyBytes = await request.finalize().toBytes();
    return _http.send(local);
  }

  @override
  void close() => _http.close();
}

Future<TavernMessage> _done(Stream<TavernEvent> stream) async {
  final events = await stream.toList();
  expect(events.whereType<TavernTurnFailed>().map((e) => e.detail), isEmpty);
  return events.whereType<TavernTurnDone>().single.message;
}

void main() {
  for (final stream in [true, false]) {
    test('#4119 real Tavern regeneration uses the official completion limit (stream=$stream)', () async {
      final fixture = await _LoopbackFixture.open();
      final directory = await Directory.systemTemp.createTemp('tavern-4119-');
      addTearDown(() => directory.delete(recursive: true));
      final engine = await TavernEngine.open(directory, config: _config(_generic), modelClient: fixture.model);
      addTearDown(engine.close);
      final card = await engine.importCard(_card());
      final chatId = await engine.createChat(card.id);
      await engine.setPreset(
        ChatPreset({
          ...ChatPreset.stDefault().raw,
          'openai_max_context': 10000,
          'openai_max_tokens': _limit,
          'stream_openai': stream,
        }),
        chatId: chatId,
      );
      final first = await _done(engine.send(chatId, 'A question'));
      expect(fixture.received.single['max_tokens'], _limit);
      expect(fixture.received.single.containsKey('max_completion_tokens'), isFalse);
      // A historical message exists. Real regenerate after switching to the
      // official connection enters the same persisted Tavern turn engine.
      engine.configure(_config(_official));
      fixture.strictOfficial = true;
      fixture.expectLimit = _limit;
      final regenerated = await _done(engine.regenerate(chatId, first.nodeId));
      expect(regenerated.text, 'A fixture reply');
      expect(fixture.received, hasLength(2), reason: 'never retry a model validation error');
      expect(fixture.received.last['stream'], stream);
      expect(fixture.received.last['max_completion_tokens'], _limit);
      expect(fixture.received.last.containsKey('max_tokens'), isFalse);
      expect(fixture.targets.last, Uri.parse('https://api.openai.com/v1/chat/completions'));
      expect(fixture.paths.last, '/v1/chat/completions');
    });
  }

  test('SPreset final hook can change the legacy setting; observer sees exact official body', () async {
    final fixture = await _LoopbackFixture.open();
    fixture.strictOfficial = true;
    fixture.expectLimit = 64;
    final directory = await Directory.systemTemp.createTemp('tavern-4119-hook-');
    addTearDown(() => directory.delete(recursive: true));
    final engine = await TavernEngine.open(directory, config: _config(_official), modelClient: fixture.model);
    addTearDown(engine.close);
    final card = await engine.importCard(_card());
    final chatId = await engine.createChat(card.id);
    final host = SPresetHost();
    var calls = 0;
    host.handler = (request) async {
      if (request.stage != 'FinalRequestProcessing') return host.defaultEvaluate(request);
      calls++;
      final args = request.arguments;
      final body = (args.single! as Map<String, Object?>)['request']! as Map<String, Object?>;
      expect(body['max_tokens'], _limit, reason: 'preset/hook retains its legacy setting contract');
      body['max_tokens'] = 64;
      return TavernSPresetEvaluationResult(requestId: request.requestId, isUndefined: true, arguments: args);
    };
    engine.scripts.attachHost(host);
    await engine.setPreset(
      ChatPreset({
        ...ChatPreset.stDefault().raw,
        'openai_max_context': 10000,
        'openai_max_tokens': _limit,
        'stream_openai': false,
        'extensions': {
          'SPreset': {
            'FinalRequestProcessing': {'enabled': true, 'script': 'synthetic-final-limit'},
          },
        },
      }),
      chatId: chatId,
    );
    await _done(engine.send(chatId, 'A question'));
    expect(calls, 1);
    expect(fixture.received.single['max_completion_tokens'], 64);
    expect(fixture.received.single.containsKey('max_tokens'), isFalse);
    // SPresetHost changes only its detached observer's model after storing
    // the observation, so compare the actual token-cap projection.
    expect(host.requests.single['max_completion_tokens'], 64);
    expect(host.requests.single.containsKey('max_tokens'), isFalse);
    expect(host.requests.single, fixture.received.single);
  });

  test('prepared helper uses actual endpoint override and preserves explicit token limit', () async {
    final fixture = await _LoopbackFixture.open();
    fixture.strictOfficial = true;
    fixture.expectLimit = 71;
    const body = <String, Object?>{'stream': false, 'max_tokens': 71};
    final request = ModelRequestContext(
      cancellation: ModelCancellation(),
      onUsageReport: (_) {},
      preparedBody: true,
      endpointOverride: Uri.parse('https://api.openai.com/v1/chat/completions'),
    );
    final deltas = await fixture.model.generate(config: _config(_generic), body: body, cancellation: request).toList();
    expect(deltas.whereType<ModelText>().single.text, 'A fixture reply');
    expect(fixture.received.single['max_completion_tokens'], 71);
    expect(fixture.received.single.containsKey('max_tokens'), isFalse);
    expect(body['max_tokens'], 71);
    expect(body.containsKey('max_completion_tokens'), isFalse);
  });

  test('an explicit canonical value wins; missing limit stays missing', () async {
    final fixture = await _LoopbackFixture.open();
    fixture.strictOfficial = true;
    fixture.expectLimit = 88;
    final body = <String, Object?>{'stream': false, 'max_tokens': 11, 'max_completion_tokens': 88};
    await fixture.model
        .generate(config: _config(_official), body: body, cancellation: ModelCancellation())
        .drain<void>();
    expect(fixture.received.last['max_completion_tokens'], 88);
    expect(fixture.received.last.containsKey('max_tokens'), isFalse);
    expect(body['max_tokens'], 11);
    fixture.expectLimit = null;
    await fixture.model
        .generate(config: _config(_official), body: {'stream': false}, cancellation: ModelCancellation())
        .drain<void>();
    expect(fixture.received.last.containsKey('max_tokens'), isFalse);
    expect(fixture.received.last.containsKey('max_completion_tokens'), isFalse);
  });

  test('compatible providers including same model names and endpoint overrides retain max_tokens', () async {
    final fixture = await _LoopbackFixture.open();
    for (final config in [
      _config(_generic),
      _config('https://openrouter.ai/api/v1'),
      _config('https://tenant.openai.azure.com/v1'),
      _config('https://api.openai.com.example.invalid/v1'),
      _config('https://api.openai.com:444/v1'),
      _config('https://api.openai.com/proxy/v1'),
      _config('http://api.openai.com/v1'),
      _config('https://api.deepseek.com', deepseek: true),
    ]) {
      await fixture.model
          .generate(config: config, body: {'stream': false, 'max_tokens': _limit}, cancellation: ModelCancellation())
          .drain<void>();
      expect(fixture.received.last['max_tokens'], _limit);
      expect(fixture.received.last.containsKey('max_completion_tokens'), isFalse);
    }
    final request = ModelRequestContext(
      cancellation: ModelCancellation(),
      onUsageReport: (_) {},
      preparedBody: true,
      endpointOverride: Uri.parse('https://example.invalid/v1/chat/completions'),
    );
    await fixture.model
        .generate(config: _config(_official), body: {'stream': false, 'max_tokens': 9}, cancellation: request)
        .drain<void>();
    expect(fixture.received.last['max_tokens'], 9);
    expect(fixture.received.last.containsKey('max_completion_tokens'), isFalse);
  });

  for (final url in ['ftp://example.invalid/v1', 'not-an-absolute-url']) {
    test('invalid endpoint still reaches the observer and transport-owned rejection: $url', () async {
      final fixture = await _LoopbackFixture.open();
      final directory = await Directory.systemTemp.createTemp('tavern-4119-invalid-url-');
      addTearDown(() => directory.delete(recursive: true));
      var keyReads = 0;
      final engine = await TavernEngine.open(
        directory,
        config: TavernModelConfig(
          baseUrl: url,
          apiKey: () async {
            keyReads++;
            return 'synthetic-key-never-sent-externally';
          },
          model: 'synthetic-model',
        ),
        modelClient: fixture.model,
      );
      addTearDown(engine.close);
      final card = await engine.importCard(_card());
      final chatId = await engine.createChat(card.id);
      final host = SPresetHost();
      engine.scripts.attachHost(host);
      final result = await engine.send(chatId, 'A question').toList();
      expect(result.whereType<TavernTurnDone>(), isEmpty);
      expect(result.whereType<TavernTurnFailed>().single.detail, contains('invalid_base_url'));
      expect(fixture.targets, isEmpty);
      expect(host.requests, hasLength(1), reason: 'The observer runs before transport-owned endpoint validation.');
      expect(host.requests.single.containsKey('max_tokens'), isTrue);
      expect(keyReads, greaterThanOrEqualTo(1), reason: 'Preserve the existing transport-owned key and error path.');
    });
  }

  test('an unrelated official HTTP 400 still does not retry', () async {
    final fixture = await _LoopbackFixture.open()
      ..forceError = true;
    final failure = fixture.model
        .generate(config: _config(_official), body: {'stream': false}, cancellation: ModelCancellation())
        .toList();
    await expectLater(
      failure,
      throwsA(isA<TavernModelException>().having((e) => e.kind, 'kind', TavernFailure.invalidParameters)),
    );
    expect(fixture.received, hasLength(1));
  });
}
