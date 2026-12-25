import 'dart:io';

import 'package:dsh_app/desktop/platform.dart';
import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/launch/custom_launch.dart';
import 'package:dsh_app/launch/launch_import.dart';
import 'package:dsh_app/plugins/native/native_file_platform.dart';
import 'package:dsh_app/plugins/native/native_effects.dart';
import 'package:dsh_app/state/android_features.dart';
import 'package:dsh_app/state/launch_screen_state.dart';
import 'package:dsh_app/state/wallpaper_state.dart';
import 'package:dsh_app/tavern/tavern_backgrounds.dart';
import 'package:dsh_app/ui/settings/appearance/appearance_page.dart';
import 'package:dsh_app/ui/settings/appearance/icon_shortcut_sheet.dart';
import 'package:dsh_app/ui/settings/appearance/launch_screen_section.dart';
import 'package:dsh_app/ui/settings/index/spots.dart';
import 'package:dsh_app/ui/settings/search/settings_search.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../shell/golden_harness.dart';

/// Stand in for the OS dialog only; the app's adapter and import pipeline stay real.
class _Picker extends FilePickerPlatform {
  PlatformFile? next;
  final requests = <FileType>[];
  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    requests.add(type);
    return next;
  }
}

final class _Selection extends PlatformFile {
  _Selection(this.file, {this.size});
  final File file;
  final int? size;
  int opens = 0;
  @override
  String get name => 'chosen.png';
  @override
  Uri get uri => file.uri;
  @override
  Never get xFile => throw UnsupportedError('No eager reads');
  @override
  String get path => file.path;
  @override
  int lengthSync() => size ?? file.lengthSync();
  @override
  Stream<Uint8List> readAsByteStream() async* {
    opens++;
    await for (final bytes in file.openRead()) {
      yield Uint8List.fromList(bytes);
    }
  }

  @override
  Future<int?> length() async => lengthSync();
  @override
  Future<Uint8List> readAsBytes() => throw UnsupportedError('No eager reads');
}

class _ShortcutSelection implements NativeFilePlatform {
  final effects = <PickFileEffect>[];
  final cancelled = <String>[];
  @override
  Future<bool> supported() async => true;
  @override
  Future<List<NativeSelectedFile>> pick(PickFileEffect effect) async {
    effects.add(effect);
    return [];
  }

  @override
  Future<void> cancel(String owner) async {
    cancelled.add(owner);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Picker picker;
  setUp(() {
    final previousPicker = FilePickerPlatform.instance;
    final previousDesktop = debugDesktop;
    addTearDown(() {
      FilePickerPlatform.instance = previousPicker;
      debugDesktop = previousDesktop;
    });
    FilePickerPlatform.instance = picker = _Picker();
    debugDesktop = true;
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('Custom on the desktop launch screen asks the real image-picker adapter; cancel keeps its state', (
    tester,
  ) async {
    // The desktop runner has no dsh/native-files handler. Model that boundary explicitly
    // so a missing mobile handler on the baseline cannot leave a fake-async test pending.
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(MethodNativeFilePlatform.channel, (call) async => null);
    addTearDown(() => messenger.setMockMethodCallHandler(MethodNativeFilePlatform.channel, null));
    await tester.pumpWidget(
      goldenApp(
        home: const Scaffold(body: ListViewForLaunch()),
        brightness: Brightness.light,
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('launch-custom')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(picker.requests, [FileType.image]);
    final scope = ProviderScope.containerOf(tester.element(find.byType(LaunchScreenSection)));
    expect(scope.read(customLaunchProvider).value, isNull);
    expect(find.text(lookupL10n(AppLocale.zhCN).launchUnavailable), findsNothing);
  }, variant: TargetPlatformVariant(const {TargetPlatform.windows, TargetPlatform.macOS, TargetPlatform.linux}));

  test('launch, wallpaper and tavern reuse the desktop picker without offering unsupported clips', () async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final launch = c.read(launchImportProvider);
    expect((await launch.pick()).$2, LaunchImportProblem.cancelled);
    expect((await c.read(wallpaperImportProvider).pick()).$2, LaunchImportProblem.cancelled);
    expect((await c.read(tavernBackgroundImportProvider).pick()).$2, LaunchImportProblem.cancelled);
    expect(picker.requests, [FileType.image, FileType.image, FileType.image]);
    expect((launch.videos, launch.maxBytes), (false, CustomLaunch.maxImageBytes));
    expect((LaunchImport().videos, LaunchImport().maxBytes), (false, CustomLaunch.maxImageBytes));
    expect(c.read(wallpaperImportProvider).videos, isFalse);
  });

  test('only the selected file is streamed: image header, size limit, readability, and empty cancellation', () async {
    final dir = Directory.systemTemp.createTempSync('appearance-picker-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final src = File('${dir.path}/chosen.bin');
    final out = Directory('${dir.path}/app')..createSync();
    final launch = LaunchImport(directory: () async => out);
    final validPng = File('android/app/src/main/res/mipmap-xxxhdpi/ic_launcher_foreground.png').readAsBytesSync();
    src.writeAsBytesSync(validPng);
    picker.next = _Selection(src);
    final (accepted, error) = await launch.pick();
    expect(error, isNull);
    expect(accepted?.kind, LaunchMediaKind.image);
    expect(File(accepted!.path).readAsBytesSync(), validPng);
    expect(src.existsSync(), true);
    final big = _Selection(src, size: CustomLaunch.maxImageBytes + 1);
    picker.next = big;
    expect((await launch.pick()).$2, LaunchImportProblem.tooLarge);
    expect(big.opens, 0);
    src.writeAsBytesSync('not a picture'.codeUnits);
    picker.next = _Selection(src);
    expect((await launch.pick()).$2, LaunchImportProblem.unsupported);
    src.writeAsBytesSync([0, 0, 0, 24, ...'ftypmp42'.codeUnits]);
    expect((await launch.pick()).$2, LaunchImportProblem.unsupported);
    src.writeAsBytesSync(validPng.sublist(0, 10));
    expect((await launch.pick()).$2, LaunchImportProblem.unreadable);
    picker.next = null;
    expect((await launch.pick()).$2, LaunchImportProblem.cancelled);
    expect(out.listSync().map((f) => f.path), [accepted.path]);
  });

  test('mobile selection keeps owned visual request and cancels its exact native handle on dismissal', () async {
    debugDesktop = false;
    final calls = <MethodCall>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(MethodNativeFilePlatform.channel, (call) async {
      calls.add(call);
      return call.method == 'capabilities' ? {'files': true} : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(MethodNativeFilePlatform.channel, null));
    expect((await LaunchImport().pick()).$2, LaunchImportProblem.cancelled);
    await Future<void>.delayed(Duration.zero);
    expect(calls.map((c) => c.method), ['capabilities', 'pick', 'cancel']);
    final request = calls[1].arguments as Map;
    expect(request, containsPair('own', true));
    expect(request, containsPair('visual', true));
    expect(request, containsPair('maxBytes', CustomLaunch.maxVideoBytes));
    expect(calls.last.arguments, containsPair('owner', request['owner']));
    expect(picker.requests, isEmpty);
  });

  test('an unavailable mobile picker is not silently replaced by an unrestricted desktop selector', () async {
    debugDesktop = false;
    final methods = <String>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(MethodNativeFilePlatform.channel, (call) async {
      methods.add(call.method);
      return call.method == 'capabilities' ? {'files': false} : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(MethodNativeFilePlatform.channel, null));
    expect((await LaunchImport().pick()).$2, LaunchImportProblem.unavailable);
    await Future<void>.delayed(Duration.zero);
    expect(methods, ['capabilities', 'cancel']);
    expect(picker.requests, isEmpty);
  });

  test('picture shortcut respects the supplied native picker and revokes only its own request', () async {
    debugDesktop = false;
    final selected = _ShortcutSelection();
    final c = ProviderContainer(overrides: [nativeFilePlatformProvider.overrideWithValue(selected)]);
    addTearDown(c.dispose);
    expect(await c.read(shortcutPicturePickerProvider)(), isNull);
    final effect = selected.effects.single;
    expect((effect.action, effect.images, effect.maxFiles, effect.maxBytes), ('shortcut', true, 1, 8 * 1024 * 1024));
    expect(selected.cancelled, [effect.request]);
    expect(picker.requests, isEmpty);
  });

  for (final os in ['windows', 'macos', 'linux', 'android', 'ios', 'ohos']) {
    testWidgets('$os: the settings row and search agree on picture shortcuts', (tester) async {
      final desktop = ['windows', 'macos', 'linux'].contains(os);
      debugDesktop = desktop;
      await tester.binding.setSurfaceSize(const Size(800, 2200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        goldenApp(
          home: const AppearancePage(showThemePacks: false),
          brightness: Brightness.light,
          overrides: [operatingSystemProvider.overrideWithValue(os)],
        ),
      );
      await tester.pumpAndSettle();
      final allowed = os == 'ohos' || os == 'android';
      final zh = lookupL10n(AppLocale.zhCN), en = lookupL10n(AppLocale.en);
      expect(find.byType(IconShortcutTile), allowed ? findsOneWidget : findsNothing);
      final hits = searchSettings(
        zh.iconShortcutRow,
        spots: SettingsIndex.spots,
        features: const [],
        zh: zh,
        en: en,
        desktop: desktop,
        ios: os == 'ios',
        androidFeatures: os == 'android',
      );
      expect(hits.any((hit) => hit.spot == Spots.iconShortcut), allowed);
    });
  }
}

class ListViewForLaunch extends StatelessWidget {
  const ListViewForLaunch();
  @override
  Widget build(BuildContext context) => ListView(children: const [LaunchScreenSection()]);
}
