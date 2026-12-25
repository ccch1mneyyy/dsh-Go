import 'dart:io';

import 'package:dsh_app/app.dart';
import 'package:dsh_app/desktop/platform.dart';
import 'package:dsh_app/launch/custom_launch.dart';
import 'package:dsh_app/launch/launch_import.dart';
import 'package:dsh_app/launch/launch_state.dart';
import 'package:dsh_app/runtime/runtime_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/onboarding_state.dart';
import 'package:dsh_app/state/settings_state.dart';
import 'package:dsh_app/ui/launch/launch_overlay.dart';
import 'package:dsh_app/ui/shell/root_gate.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../safe_mode/support.dart';
import '../shell/golden_harness.dart';
import 'support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late FakeLaunchChannel channel;
  setUp(() {
    debugDesktop = true;
    SharedPreferences.setMockInitialValues({});
    LaunchController.resetGaveUp();
    channel = FakeLaunchChannel(); // the desktop runner has no dsh/launch
    dir = Directory.systemTemp.createTempSync('desktop-custom-launch-');
  });
  tearDown(() {
    LaunchController.active.value = null;
    debugDesktop = false;
    dir.deleteSync(recursive: true);
    LaunchController.resetGaveUp();
  });

  Future<CustomLaunch> storePicture() async {
    final source = File('android/app/src/main/res/mipmap-xxxhdpi/ic_launcher_foreground.png');
    final (picture, problem) = await LaunchImport(directory: () async => dir).keep(source.openRead());
    expect(problem, isNull);
    expect(await CustomLaunch.save(picture!), isTrue);
    // A new process has no previous controller or preferences cache; retain only stored data.
    SharedPreferences.resetStatic();
    return picture;
  }

  testWidgets('stored launch image survives a fresh desktop startup, renders, then lets RootGate show home', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final original = await tester.runAsync(storePicture);
    final c = await tester.runAsync(() => LaunchController.begin(channel: channel, screen: const Size(0, 0)));
    expect(
      c,
      isNotNull,
      reason: 'A desktop has no native dsh/launch snapshot, but must still show its saved custom picture',
    );
    expect(c!.custom?.path, original!.path);
    expect(c.native, isFalse);
    expect(LaunchController.active.value, same(c));
    expect(channel.calls, isEmpty);
    // Open the real file in the real-I/O zone before the frame starts the playback timer;
    // playback itself is driven by WidgetTester's simulated clock.
    await tester.runAsync(() async {
      for (var i = 0; i < 30 && c.media == null && !c.mediaFailed; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
    });
    expect(c.media, isNotNull);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          localConnectionProvider.overrideWith(FakeConnection.new),
          localRuntimeProvider.overrideWith(() => RecordingRuntime(const LocalRuntimeState(loaded: true))),
          onboardingPrefsProvider.overrideWith(FakeOnboardingPrefs.new),
          settingsProvider.overrideWith(() => FakeSettings(const AppSettings(loaded: true, apiKey: 'key'))),
        ],
        child: const DshApp(
          home: RootGate(home: Scaffold(body: Text('desktop home'))),
        ),
      ),
    );
    await tester.pump();
    expect(c.media, isNotNull);
    expect(c.media!.size.width, greaterThan(1));
    expect(c.media!.size.height, greaterThan(1));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(CustomLaunchView), findsOneWidget);
    expect(c.phase, LaunchPhase.playing);
    expect(find.text('desktop home'), findsNothing);
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(c.phase, LaunchPhase.gone);
    expect(LaunchController.active.value, isNull);
    expect(find.text('desktop home'), findsOneWidget);
    expect(channel.calls, isEmpty);
    expect(channel.marks, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant(const {TargetPlatform.windows, TargetPlatform.macOS, TargetPlatform.linux}));

  test('no saved picture, disabled picture or removed picture keeps the old normal desktop startup', () async {
    expect(await LaunchController.begin(channel: channel), isNull);
    final picture = await storePicture();
    expect(await CustomLaunch.save(picture.copyWith(on: false)), isTrue);
    expect(await LaunchController.begin(channel: channel), isNull);
    expect(await CustomLaunch.save(picture), isTrue);
    File(picture.path).deleteSync();
    expect(await LaunchController.begin(channel: channel), isNull);
    expect(LaunchController.active.value, isNull);
  });

  test('a saved mobile video cannot invoke an unsupported desktop video player', () async {
    final f = File('${dir.path}/clip.mp4')..writeAsBytesSync([0, 0, 0, 20, ...'ftyp'.codeUnits]);
    expect(
      await CustomLaunch.save(CustomLaunch(kind: LaunchMediaKind.video, path: f.path, width: 16, height: 16)),
      isTrue,
    );
    expect(await LaunchController.begin(channel: channel), isNull);
    expect(LaunchController.active.value, isNull);
  });

  test(
    'a hidden desktop startup with an enabled picture neither reads a native splash nor activates a layer',
    () async {
      await storePicture();
      expect(await LaunchController.begin(channel: channel, desktopForeground: false), isNull);
      expect(LaunchController.active.value, isNull);
      expect(channel.calls, isEmpty);
    },
  );

  testWidgets('an unreadable saved desktop image never falls into the default whale or leaves an active layer', (
    tester,
  ) async {
    final c = await tester.runAsync(() async {
      final picture = await storePicture();
      File(picture.path).writeAsBytesSync([1, 2, 3]);
      final c = await LaunchController.begin(channel: channel);
      for (var i = 0; i < 30 && c != null && !c.mediaFailed; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      return c;
    });
    expect(c, isNotNull);
    expect(c!.mediaFailed, isTrue);
    await tester.pumpWidget(launchApp(c));
    c.ready();
    await tester.pump();
    expect(find.byKey(LaunchOverlay.whaleKey), findsNothing);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(c.phase, LaunchPhase.gone);
    expect(LaunchController.active.value, isNull);
    expect(channel.calls, isEmpty);
  });

  test('mobile still follows the native cold versus warm decision', () async {
    debugDesktop = false;
    await storePicture();
    expect(await LaunchController.begin(channel: channel), isNull);
    expect(channel.calls, ['begin']);
    final native = FakeLaunchChannel(
      answer: {'active': true, 'sdk': 35, 'systemSplash': true, 'iconPx': 160, 'background': 0xFFEBF1FE},
    );
    final c = await LaunchController.begin(channel: native);
    expect(c?.native, isTrue);
    expect(c?.snapshot.systemSplash, isTrue);
    expect(c?.custom, isNotNull);
    expect(native.onSystemSplash, isNotNull);
    // Let the async decode finish, then release its media during teardown.
    for (var i = 0; i < 20 && c?.media == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    c?.media?.dispose();
    native.stopListening();
  });
}
