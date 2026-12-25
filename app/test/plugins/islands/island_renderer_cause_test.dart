import 'package:dsh_app/ui/plugins/islands/island_platform.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _channel = MethodChannel('dsh/test/island-renderer-cause');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    messenger.setMockMethodCallHandler(_channel, null);
  });

  test('other WebView callers keep best-effort cleanup compatibility', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final platform = MethodChannelIslandPlatform(_channel, 'android');
    for (final reply in [true, false, null]) {
      messenger.setMockMethodCallHandler(_channel, (_) async => reply);
      await expectLater(platform.destroy(1), completes);
    }
    messenger.setMockMethodCallHandler(_channel, (_) async => throw PlatformException(code: 'cleanup'));
    await expectLater(platform.destroy(1), completes);
    messenger.setMockMethodCallHandler(_channel, null);
    await expectLater(platform.destroy(1), completes);
  });

  for (final (target, os, nonCrashKnown, crashKnown) in [
    (TargetPlatform.android, 'android', true, true),
    (TargetPlatform.linux, 'ohos', false, true),
    (TargetPlatform.iOS, 'ios', false, false),
    (TargetPlatform.macOS, 'macos', false, false),
  ]) {
    test('$os channel only trusts an actual native cause', () async {
      debugDefaultTargetPlatformOverride = target;
      final platform = MethodChannelIslandPlatform(_channel, os);
      final events = <IslandPlatformEvent>[];
      final subscription = platform.events.listen(events.add);
      addTearDown(subscription.cancel);
      for (final args in [
        {'id': 1, 'crashed': false},
        {'id': 2, 'crashed': true},
        {'id': 3},
        {'id': 4, 'crashed': 'false'},
      ]) {
        await messenger.handlePlatformMessage(
          _channel.name,
          _channel.codec.encodeMethodCall(MethodCall('rendererGone', args)),
          (_) {},
        );
      }
      await pumpEventQueue();
      expect(events.cast<IslandRendererGone>().map((event) => event.cause), [
        nonCrashKnown ? IslandRendererCause.nonCrash : IslandRendererCause.unknown,
        crashKnown ? IslandRendererCause.crash : IslandRendererCause.unknown,
        IslandRendererCause.unknown,
        IslandRendererCause.unknown,
      ]);
      expect(events.cast<IslandRendererGone>().map((event) => event.webViewId), [1, 2, 3, 4]);
    });
  }
}
