import 'dart:async';

import 'package:dsh_app/companion/companion_voice_source.dart';
import 'package:dsh_app/launch/launch_state.dart';
import 'package:dsh_app/runtime/runtime_bridge.dart';
import 'package:dsh_app/runtime/runtime_state.dart';
import 'package:dsh_app/secrets/secure_storage.dart';
import 'package:dsh_app/speech/speech_settings.dart';
import 'package:dsh_app/state/onboarding_state.dart';
import 'package:dsh_app/state/settings_state.dart';
import 'package:dsh_app/ui/shell/root_gate.dart';
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../launch/support.dart';
import '../shell/golden_harness.dart';
import '../support/test_defaults.dart';
import '../support/test_fonts.dart';

const _storageChannel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

class _NativeFailureFixture {
  final encrypted = {'fixture_ciphertext': 'opaque test value'};
  final requests = <Map<String, String>>[];
  final methods = <String>[];
  final pending = <Completer<Object?>>[];
  int resetAttempts = 0;
  bool broken = true, finishing = false;
  Future<Object?> respond(MethodCall call) async {
    if (finishing) throw PlatformException(code: 'Exception encountered', message: 'synthetic release');
    final args = Map<String, Object?>.from(call.arguments as Map);
    final opts = Map<String, String>.from(args['options']! as Map);
    requests.add(opts);
    methods.add(call.method);
    if (!broken) {
      if (call.method == 'readAll') return {'deepseek_api_key': 'fixture-only'};
      if (call.method == 'read') return (args['key'] as String).endsWith('preset_keys') ? '{}' : 'fixture-only';
      throw StateError('reads only');
    }
    // The exact dependency recursion is exercised separately by the Java harness.
    // Model an init error whose callback is trapped in repeated reset/reinitialize.
    if (opts['resetOnError'] == 'true') {
      resetAttempts++;
      encrypted.clear();
      final wait = Completer<Object?>();
      pending.add(wait);
      return wait.future;
    }
    throw PlatformException(
      code: 'Exception encountered',
      message: 'Migration failed after algorithm change (Invalid key)',
    );
  }

  void release() {
    finishing = true;
    for (final wait in pending) {
      if (!wait.isCompleted) {
        wait.completeError(PlatformException(code: 'Exception encountered', message: 'synthetic release'));
      }
    }
  }
}

Future<bool> _eventually(bool Function() predicate) async {
  final stopwatch = Stopwatch()..start();
  while (!predicate() && stopwatch.elapsed < const Duration(seconds: 2)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  return predicate();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late _NativeFailureFixture fixture;
  setUpAll(() async {
    await loadTestFonts();
    applyTestDefaults();
  });
  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    SharedPreferences.setMockInitialValues({});
    fixture = _NativeFailureFixture();
    messenger.setMockMethodCallHandler(_storageChannel, fixture.respond);
  });
  tearDown(() {
    fixture.release();
    messenger.setMockMethodCallHandler(_storageChannel, null);
    debugDefaultTargetPlatformOverride = null;
    LaunchController.active.value = null;
  });
  test(
    'Android shared storage sends the unchanged encryption and namespace options, but no destructive reset',
    () async {
      fixture.broken = false;
      const store = AppSecureStorage.forPlatform('android');
      expect(await store.read(key: 'synthetic'), 'fixture-only');
      final original = const AndroidOptions().toMap();
      expect(fixture.requests.single, {...original, 'resetOnError': 'false'});
    },
  );
  test('Android failed migration stops deterministic reset/reinitialize and releases settings startup gate without clearing ciphertext', () async {
    final c = ProviderContainer();
    c.listen(settingsProvider, (_, _) {});
    try {
      expect(
        await _eventually(() => c.read(settingsProvider).loaded),
        isTrue,
        reason: 'RootGate awaits settings.loaded; the failing native read must report an error instead of repeated destructive initialization',
      );
      expect(fixture.resetAttempts, 0);
      expect(fixture.encrypted, {'fixture_ciphertext': 'opaque test value'});
      expect(c.read(settingsProvider).apiKey, isEmpty, reason: 'startup readiness is not credential recovery');
      expect(fixture.requests, isNotEmpty);
      expect(fixture.methods.every((x) => x == 'read' || x == 'readAll'), isTrue);
      expect(fixture.requests.every((x) => x['resetOnError'] == 'false'), isTrue);
    } finally {
      fixture.release();
      await Future<void>.delayed(Duration.zero);
      c.dispose();
    }
  });
  testWidgets('Returning Android RootGate opens the controlled homepage after reporting failed secret migration', (
    tester,
  ) async {
    final channel = FakeLaunchChannel();
    LaunchController.active.value = LaunchController(snapshot: snapshotFor(sdk: 30), channel: channel);
    usePhoneSurface(tester);
    // Earlier onboarding explicitly skipped the API key. This is a fixture, not
    // an app change to onboarding, credentials, authentication or device security.
    const existingPrefs = OnboardingPrefs(
      loaded: true,
      welcomeSeen: true,
      officialChannelsSeen: true,
      keySkipped: true,
    );
    try {
      await tester.pumpWidget(
        goldenApp(
          home: const RootGate(home: Scaffold(body: Text('controlled test home'))),
          brightness: Brightness.light,
          prefs: existingPrefs,
          overrides: [
            localRuntimeProvider.overrideWith(
              () => FakeRuntime(
                const LocalRuntimeState(
                  loaded: true,
                  status: RuntimeStatus(
                    phase: RuntimePhase.installed,
                    bundledVersion: 'fixture',
                    installedVersion: 'fixture',
                  ),
                ),
              ),
            ),
          ],
        ),
      );
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.text('controlled test home'), findsOneWidget);
      expect(channel.marks, contains('ready'));
      expect(fixture.requests, isNotEmpty);
      expect(fixture.resetAttempts, 0);
      expect(fixture.methods.every((x) => x == 'read' || x == 'readAll'), isTrue);
      expect(fixture.encrypted, {'fixture_ciphertext': 'opaque test value'});
    } finally {
      await tester.pumpWidget(const SizedBox.shrink());
      fixture.release();
      await tester.pump();
      LaunchController.active.value = null;
      debugDefaultTargetPlatformOverride = null;
    }
  });
  test('direct voice storage cannot reintroduce automatic deletion on the shared Android namespace', () async {
    final c = ProviderContainer();
    c.listen(companionVoiceSettingsProvider, (_, _) {});
    c.listen(speechVoiceSettingsProvider, (_, _) {});
    try {
      expect(
        await _eventually(
          () => c.read(companionVoiceSettingsProvider) != null && c.read(speechVoiceSettingsProvider) != null,
        ),
        isTrue,
        reason: 'voice settings must settle after the same migration failure',
      );
      expect(fixture.resetAttempts, 0);
      expect(fixture.encrypted, {'fixture_ciphertext': 'opaque test value'});
      expect(c.read(companionVoiceSettingsProvider)!.openaiKey, isEmpty);
      expect(c.read(speechVoiceSettingsProvider)!.openaiKey, isEmpty);
      expect(fixture.requests, isNotEmpty);
      expect(fixture.methods.every((x) => x == 'read' || x == 'readAll'), isTrue);
      expect(fixture.requests.every((x) => x['resetOnError'] == 'false'), isTrue);
    } finally {
      fixture.release();
      await Future<void>.delayed(Duration.zero);
      c.dispose();
    }
  });
  test('iOS and macOS use the same existing options; Android-only policy is not sent', () async {
    fixture.broken = false;
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    const ios = AppSecureStorage.forPlatform('ios');
    expect(await ios.read(key: 'fixture'), 'fixture-only');
    expect(
      fixture.requests.single,
      const IOSOptions(accessibility: KeychainAccessibility.unlocked_this_device).toMap(),
    );
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    const mac = AppSecureStorage.forPlatform('macos');
    expect(await mac.read(key: 'fixture'), 'fixture-only');
    expect(fixture.requests.last, AppSecureStorage.macKeychain.toMap());
  });
  test('healthy Android reads still return old data, and explicit test injection keeps its chosen options', () async {
    fixture.broken = false;
    const store = AppSecureStorage.forPlatform('android');
    expect(await store.readAll(), {'deepseek_api_key': 'fixture-only'});
    final c = ProviderContainer();
    c.listen(settingsProvider, (_, _) {});
    try {
      expect(await _eventually(() => c.read(settingsProvider).loaded), isTrue);
      expect(c.read(settingsProvider).apiKey, 'fixture-only');
      expect(fixture.requests.every((x) => x['resetOnError'] == 'false'), isTrue);
      const injected = AppSecureStorage.forPlatform(
        'android',
        FlutterSecureStorage(aOptions: AndroidOptions(resetOnError: true)),
      );
      expect(await injected.read(key: 'test seam'), 'fixture-only');
      expect(fixture.requests.last['resetOnError'], 'true');
    } finally {
      c.dispose();
    }
  });
}
