// Silent transport and player doubles; the chunker, speaker, download path and
// system-voice fallback are the same ones used by read-aloud.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/companion/companion_voice.dart';
import 'package:dsh_app/companion/companion_voice_source.dart';
import 'package:dsh_app/speech/deepseek_speech.dart';
import 'package:dsh_app/speech/read_aloud.dart';
import 'package:dsh_app/speech/speech_settings.dart';
import 'package:dsh_app/speech/speech_audio.dart';
import 'package:dsh_app/speech/speech_out.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _custom = CompanionVoiceSettings(source: CompanionVoiceSource.custom, customUrl: 'https://voice.invalid/line');
const _openai = CompanionVoiceSettings(source: CompanionVoiceSource.openai, openaiBase: 'https://voice.invalid');
http.Response _clip() => http.Response.bytes([0x49, 0x44, 0x33, 0], 200); // Header marker only.
String _text(http.Request req) {
  final body = jsonDecode(utf8.decode(req.bodyBytes)) as Map;
  return (body['text'] ?? body['input']) as String;
}

Future<void> _until(bool Function() reached) async {
  final deadline = Stopwatch()..start();
  while (!reached() && deadline.elapsed < const Duration(seconds: 4)) {
    await Future<void>.delayed(const Duration(milliseconds: 3));
  }
  expect(reached(), isTrue, reason: 'expected observable event did not arrive');
}

class _RealSdkHttp extends HttpOverrides {}

class _Settings extends SpeechVoiceSettingsController {
  @override
  CompanionVoiceSettings build() => _custom;
  @override
  Future<CompanionVoiceSettings> ready() async => _custom;
}

class _Player implements CompanionVoice {
  final receipts = StreamController<CompanionVoiceEvent>.broadcast();
  final played = <String>[], spoken = <String>[];
  bool hold = false;

  @override
  Stream<CompanionVoiceEvent> get events => receipts.stream;
  @override
  Future<bool> ready({String language = 'zh-CN'}) async => true;
  @override
  Future<void> stop() async {}
  @override
  void dispose() => unawaited(receipts.close());
  void done(String id) => receipts.add(CompanionVoiceEvent(CompanionVoiceEventType.done, id));
  @override
  Future<bool> play(String id, String path) async {
    played.add(id);
    if (!hold) done(id);
    return true;
  }

  @override
  Future<bool> speak(String id, String text, {bool flush = false, bool ohosCall = false}) async {
    spoken.add(text);
    done(id);
    return true;
  }
}

Future<(CompanionSpeaker, _Player)> _rig(
  Future<http.Response> Function(http.Request) respond, {
  CompanionVoiceSettings settings = _custom,
  bool ohos = false,
}) async {
  final folder = await Directory.systemTemp.createTemp('queue-test');
  final player = _Player();
  final speaker = CompanionSpeaker(player, () => MockClient(respond), () async => folder, null, null, null, ohos);
  addTearDown(() async {
    speaker.dispose();
    player.dispose();
    await folder.delete(recursive: true);
  });
  await speaker.ready(settings);
  return (speaker, player);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('long read-aloud on a one-request service stays in the selected voice', () async {
    final asked = <String>[];
    final first = Completer<void>();
    var busy = false, refused = 0;
    final (speaker, player) = await _rig((request) async {
      asked.add(_text(request));
      if (busy) {
        refused++;
        return http.Response('concurrency limit', 429);
      }
      busy = true;
      await first.future;
      busy = false;
      return _clip();
    });
    final parts = [
      for (final ch in ['甲', '乙', '丙', '丁']) '${ch * 60}。',
    ];
    final scope = ProviderContainer(
      overrides: [
        speechSpeakerProvider.overrideWithValue(speaker),
        speechVoiceSettingsProvider.overrideWith(_Settings.new),
        deepSeekSpeechProvider.overrideWithValue(() async => throw StateError('unexpected provider')),
      ],
    );
    addTearDown(scope.dispose);
    final errors = <Object>[];
    await scope.read(readAloudProvider.notifier).toggle('message', parts.join(), onError: errors.add);
    await _until(() => asked.isNotEmpty);
    first.complete();
    await _until(() => scope.read(readAloudProvider).id == null);
    expect(errors, isEmpty);
    expect(asked, parts);
    expect(
      refused,
      0,
      reason:
          'overlapping requests triggered a concurrency 429; requests=${asked.length}, external=${player.played.length}, fallback=${player.spoken.length}',
    );
    expect(player.spoken, isEmpty);
    expect(player.played, hasLength(parts.length));
  });

  test('following request and playback may overlap; playback order never changes', () async {
    final gates = [Completer<void>(), Completer<void>()];
    final asked = <String>[];
    final (speaker, player) = await _rig((r) async {
      final i = asked.length;
      asked.add(_text(r));
      await gates[i].future;
      return _clip();
    });
    player.hold = true;
    speaker
      ..speak('a', 'first')
      ..speak('b', 'second');
    await _until(() => asked.isNotEmpty);
    expect(asked, ['first']);
    gates.first.complete();
    await _until(() => asked.length == 2 && player.played.isNotEmpty);
    gates.last.complete();
    expect(player.played, ['a']);
    player.done('a');
    await _until(() => player.played.length == 2);
    expect(player.played, ['a', 'b']);
    player.done('b');
  });

  test('a linked transport ArgumentError is a safe preview result rather than an escaping exception', () async {
    final (speaker, player) = await _rig((r) async {
      if (r.method == 'GET') throw ArgumentError('synthetic private link detail');
      return http.Response(jsonEncode({'link': 'https://clip.invalid/fixture'}), 200);
    }, settings: _custom.copyWith(customField: 'link'));
    expect(await speaker.preview(_custom.copyWith(customField: 'link'), 'preview'), 'invalid custom voice response');
    expect(player.played, isEmpty);
  });

  test('an empty-host audio link cannot strand subsequent queued lines', () async {
    Object? sdkFailure;
    final asked = <String>[];
    final (speaker, player) = await _rig((r) async {
      if (r.method == 'GET' && r.url.host.isEmpty) {
        // The SDK itself rejects this malformed URI before doing any network I/O.
        final sdk = _RealSdkHttp().createHttpClient(null);
        try {
          await sdk.getUrl(r.url);
        } catch (error) {
          sdkFailure = error;
          rethrow;
        } finally {
          sdk.close(force: true);
        }
      }
      final text = _text(r);
      asked.add(text);
      return http.Response(jsonEncode({'link': text == 'bad' ? 'https:///fixture' : 'SUQzAA=='}), 200);
    }, settings: _custom.copyWith(customField: 'link'));
    speaker
      ..speak('bad', 'bad')
      ..speak('next', 'good');
    await _until(() => player.played.contains('next'));
    expect(player.spoken, ['bad']);
    expect(player.played, ['next']);
    expect(sdkFailure, isA<ArgumentError>());
    expect(asked, ['bad', 'good']);
  });

  test('unexpected linked response failure remains local to one line', () async {
    final (speaker, player) = await _rig((r) async {
      if (r.method == 'GET') throw StateError('synthetic private link detail');
      return http.Response(jsonEncode({'link': _text(r) == 'bad' ? 'https://clip.invalid/fixture' : 'SUQzAA=='}), 200);
    }, settings: _custom.copyWith(customField: 'link'));
    speaker
      ..speak('bad', 'bad')
      ..speak('next', 'good');
    await _until(() => player.played.contains('next'));
    expect(player.spoken, ['bad']);
    expect(player.played, ['next']);
  });

  test('ownership includes the linked GET, not just the first response', () async {
    final requests = <String>[];
    final linked = Completer<void>();
    final (speaker, player) = await _rig((r) async {
      if (r.method == 'GET') {
        requests.add(r.url.path);
        await linked.future;
        return _clip();
      }
      final text = _text(r);
      requests.add(text);
      return http.Response(jsonEncode({'link': 'https://clip.invalid/$text'}), 200);
    }, settings: _custom.copyWith(customField: 'link'));
    speaker
      ..speak('a', 'a')
      ..speak('b', 'b');
    await _until(() => requests.contains('/a'));
    expect(requests, ['a', '/a']);
    linked.complete();
    await _until(() => player.played.length == 2);
    expect(requests, ['a', '/a', 'b', '/b']);
  });

  test('flush retires pending lines; an old late reply cannot start a new GET', () async {
    final old = Completer<void>();
    final requests = <String>[];
    final (speaker, player) = await _rig((r) async {
      if (r.method == 'GET') {
        requests.add(r.url.path);
        return _clip();
      }
      final text = _text(r);
      requests.add(text);
      if (text == 'old') await old.future;
      return http.Response(jsonEncode({'link': 'https://clip.invalid/$text'}), 200);
    }, settings: _custom.copyWith(customField: 'link'));
    speaker
      ..speak('old', 'old')
      ..speak('stale', 'stale');
    await _until(() => requests.contains('old'));
    speaker.speak('fresh', 'fresh', flush: true);
    await _until(() => player.played.contains('fresh'));
    old.complete();
    await Future<void>.delayed(Duration.zero);
    expect(requests, ['old', 'fresh', '/fresh']);
    expect(player.played, ['fresh']);
    expect(player.spoken, isEmpty);
  });

  test('preview and a subsequently queued line share the custom request slot', () async {
    final first = Completer<void>();
    final requests = <String>[];
    final (speaker, player) = await _rig((r) async {
      final text = _text(r);
      requests.add(text);
      if (text == 'preview') await first.future;
      return _clip();
    });
    final preview = speaker.preview(_custom, 'preview');
    speaker.speak('after', 'after');
    await _until(() => requests.isNotEmpty);
    expect(requests, ['preview']);
    first.complete();
    expect(await preview, isNull);
    await _until(() => player.played.contains('after'));
    expect(requests, ['preview', 'after']);
  });

  test('a genuine 429 is not retried, and does not poison the next turn', () async {
    final asked = <String>[];
    final (speaker, player) = await _rig((r) async {
      final text = _text(r);
      asked.add(text);
      return text == 'denied' ? http.Response('hard quota', 429) : _clip();
    });
    speaker
      ..speak('a', 'denied')
      ..speak('b', 'ok');
    await _until(() => player.played.contains('b'));
    expect(asked, ['denied', 'ok']);
    expect(player.spoken, ['denied']);
    expect(player.played, ['b']);
  });

  for (final badLink in [true, false]) {
    test('external failure in a linked response falls back and later lines play (malformed: $badLink)', () async {
      final posted = <String>[];
      final (speaker, player) = await _rig((r) async {
        if (r.method == 'GET') throw const SocketException('connection closed');
        final text = _text(r);
        posted.add(text);
        return http.Response(
          jsonEncode({'link': text == 'bad' ? (badLink ? 'https://[bad' : 'https://clip.invalid/gone') : 'SUQzAA=='}),
          200,
        );
      }, settings: _custom.copyWith(customField: 'link'));
      speaker
        ..speak('first', 'bad')
        ..speak('second', 'good');
      await _until(() => player.played.contains('second'));
      expect(posted, ['bad', 'good']);
      expect(player.spoken, ['bad']);
      expect(player.played, ['second']);
    });
  }

  test('independent speakers are not paused by a blocked custom request', () async {
    final gate = Completer<void>(), entered = Completer<void>();
    final (one, _) = await _rig((_) async {
      entered.complete();
      await gate.future;
      return _clip();
    });
    final (two, player) = await _rig((_) async => _clip());
    one.speak('one', 'one');
    await entered.future;
    two.speak('two', 'two');
    await _until(() => player.played.contains('two'));
    one.stop();
    gate.complete();
  });

  test('HarmonyOS read-aloud and preview reject custom audio before opening a client', () async {
    final player = _Player();
    var clients = 0;
    final phone = CompanionSpeaker(player, () {
      clients++;
      return MockClient((_) async => _clip());
    }, () async => throw StateError('unexpected file write'));
    final audio = SpeechAudio.ohos();
    final out = OhosSpeechSpeaker(() async => throw StateError('unexpected provider'), audio, phone);
    addTearDown(() {
      out.dispose();
      audio.dispose();
      player.dispose();
    });
    expect(await out.ready(_custom), isFalse);
    expect(await out.preview(_custom, 'preview'), 'unsupported voice format');
    final event = out.events.first;
    out.speak('unsupported', 'line');
    expect((await event).type, CompanionVoiceEventType.error);
    expect(clients, 0);
    expect(player.played, isEmpty);
    expect(player.spoken, isEmpty);
  });

  test("OpenAI-compatible prefetch and OH companion's no-HTTP fallback are unchanged", () async {
    final gate = Completer<void>();
    final asked = <String>[];
    final (speaker, player) = await _rig((r) async {
      asked.add(_text(r));
      await gate.future;
      return _clip();
    }, settings: _openai);
    speaker
      ..speak('a', 'one')
      ..speak('b', 'two');
    await _until(() => asked.length == 2);
    gate.complete();
    await _until(() => player.played.length == 2);
    var traffic = 0;
    final (ohos, ohPlayer) = await _rig((_) async {
      traffic++;
      return _clip();
    }, ohos: true);
    expect(await ohos.preview(_custom, 'preview'), 'unsupported voice format');
    ohos.speak('fallback', 'native-only');
    await _until(() => ohPlayer.spoken.isNotEmpty);
    expect(traffic, 0);
  });
}
