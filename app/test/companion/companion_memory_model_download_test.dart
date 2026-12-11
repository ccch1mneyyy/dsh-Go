// The real installer and file transaction run with cached sparse weight files.
// Native validation is an explicit MethodChannel double: these tests exercise
// metadata HTTP, checksum, cancellation and promotion, not ONNX or weight hashing.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/companion/companion_memory_model_download.dart';
import 'package:dsh_app/voice/voice_model_download.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _revision = '18e2da99700c49ed48c0a0e3683da39348fbbb36';
const _tokenizerPath = '/onnx-community/bge-small-zh-v1.5-ONNX/resolve/$_revision/tokenizer.json';
const _tokenizerSha = '3d09c84ebd10306706a79a8276b3ab736a40d8ec03251c7639f4e52c3a1a4f8e';

class _MetadataHttp extends HttpOverrides {
  _MetadataHttp(this.port, this.requests);
  final int port;
  final List<Uri> requests;

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _MetadataClient(super.createHttpClient(context), port, requests);
}

class _MetadataClient implements HttpClient {
  _MetadataClient(this.client, this.port, this.requests);
  final HttpClient client;
  final int port;
  final List<Uri> requests;

  @override
  set connectionTimeout(Duration? value) => client.connectionTimeout = value;

  @override
  Future<HttpClientRequest> getUrl(Uri url) {
    requests.add(url);
    if (url.scheme != 'https' ||
        !const ['huggingface.co', 'hf-mirror.com'].contains(url.host) ||
        url.path != _tokenizerPath) {
      throw StateError('Unexpected metadata request: $url');
    }
    return client.getUrl(
      Uri(
        scheme: 'http',
        host: InternetAddress.loopbackIPv4.address,
        port: port,
        path: url.path,
        queryParameters: {'source': url.host},
      ),
    );
  }

  @override
  void close({bool force = false}) => client.close(force: force);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/companion_memory_model_download');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory root;
  late Directory directory;
  late Directory staging;
  late HttpServer server;
  late List<Uri> requests;
  late List<String> native;
  late Future<void> Function(HttpRequest) respond;
  late List<int> tokenizer;

  setUp(() async {
    tokenizer = await File('test/companion/fixtures/bge-small-zh-v1.5/tokenizer.json').readAsBytes();
    root = await Directory.systemTemp.createTemp('memory-model-mirror-');
    directory = await Directory('${root.path}/model').create();
    await File('${directory.path}/old-model').writeAsString('keep until promotion');
    staging = await Directory('${directory.path}.download').create();
    // Exact-size cache entries avoid any weight network call in the background
    // isolate. They are synthetic zero-filled sparse files, not verified weights.
    for (final asset in [
      (name: 'model_quantized.onnx', bytes: 168002),
      (name: 'model_quantized.onnx_data', bytes: 23774208),
    ]) {
      final file = await File('${staging.path}/${asset.name}').open(mode: FileMode.write);
      try {
        await file.setPosition(asset.bytes - 1);
        await file.writeByte(0);
        expect(await file.length(), asset.bytes);
      } finally {
        await file.close();
      }
    }
    requests = [];
    native = [];
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async => respond(request));
    messenger.setMockMethodCallHandler(channel, (call) async {
      native.add(call.method);
      if (call.method == 'validate') {
        expect((call.arguments! as Map)['directory'], staging.path);
        expect(await File('${directory.path}/old-model').readAsString(), 'keep until promotion');
        return null;
      }
      if (call.method == 'unload') return null;
      throw StateError('Unexpected native method: ${call.method}');
    });
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    await server.close(force: true);
    await root.delete(recursive: true);
  });

  Future<void> run(CompanionMemoryModelDownload installer) =>
      HttpOverrides.runWithHttpOverrides(installer.run, _MetadataHttp(server.port, requests));

  CompanionMemoryModelDownload installer() =>
      CompanionMemoryModelDownload(directory: directory, channel: channel, onProgress: (_) {});

  for (final fallback in [false, true]) {
    test(
      fallback
          ? 'memory metadata uses the fixed mirror when the primary source refuses'
          : 'memory metadata uses the primary source without contacting the mirror',
      () async {
        respond = (request) async {
          if (fallback && request.uri.queryParameters['source'] == 'huggingface.co') {
            request.response.statusCode = HttpStatus.serviceUnavailable;
          } else {
            request.response.headers.contentType = ContentType.json;
            request.response.add(tokenizer);
          }
          await request.response.close();
        };

        await run(installer());

        expect(requests.map((url) => url.host), ['huggingface.co', if (fallback) 'hf-mirror.com']);
        expect(native, ['validate', 'unload']);
        expect(await File('${directory.path}/tokenizer.json').readAsBytes(), tokenizer);
        final source = jsonDecode(await File('${directory.path}/SOURCE.json').readAsString()) as Map;
        final host = fallback ? 'hf-mirror.com' : 'huggingface.co';
        expect(source['revision'], _revision);
        expect(source['tokenizer_url'], 'https://$host$_tokenizerPath');
        expect(source['tokenizer_sha256'], _tokenizerSha);
        expect(await File('${directory.path}/old-model').exists(), isFalse);
        expect(await staging.exists(), isFalse);
        expect(await Directory('${directory.path}.previous').exists(), isFalse);
      },
    );
  }

  test('changed same-size tokenizer JSON cannot replace an installed memory model', () async {
    final changed = utf8.encode(utf8.decode(tokenizer).replaceFirst('"version": "1.0"', '"version": "1.1"'));
    expect(changed, hasLength(tokenizer.length));
    expect(changed, isNot(equals(tokenizer)));
    expect(jsonDecode(utf8.decode(changed)), isA<Map>());
    respond = (request) async {
      request.response.headers.contentType = ContentType.json;
      request.response.add(changed);
      await request.response.close();
    };

    await expectLater(run(installer()), throwsA(isA<FormatException>()));

    expect(requests.map((url) => url.host), ['huggingface.co', 'hf-mirror.com']);
    expect(native, isEmpty);
    expect(await File('${directory.path}/old-model').readAsString(), 'keep until promotion');
    expect(await File('${staging.path}/tokenizer.json').exists(), isFalse);
    expect(await Directory('${directory.path}.previous').exists(), isFalse);
  });

  test('cancelling metadata stops before the mirror or directory promotion', () async {
    final entered = Completer<void>();
    final release = Completer<void>();
    respond = (request) async {
      entered.complete();
      await release.future;
      try {
        await request.response.close();
      } on HttpException {
        // The test intentionally closes the client's waiting request.
      } on SocketException {
        // The test intentionally closes the client's waiting socket.
      }
    };
    final download = installer();
    final result = expectLater(
      run(download),
      throwsA(
        anyOf(
          isA<VoiceDownloadException>().having((error) => error.kind, 'kind', VoiceDownloadError.cancelled),
          isA<HttpException>(),
          isA<SocketException>(),
        ),
      ),
    );
    try {
      await entered.future.timeout(const Duration(seconds: 5));
      expect(download.cancel(), isTrue);
      await result.timeout(const Duration(seconds: 5));
      expect(requests.map((url) => url.host), ['huggingface.co']);
      expect(native, isEmpty);
      expect(await File('${directory.path}/old-model').readAsString(), 'keep until promotion');
      expect(await Directory('${directory.path}.previous').exists(), isFalse);
    } finally {
      release.complete();
    }
  });
}
