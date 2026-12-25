// ignore_for_file: depend_on_referenced_packages
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/launch/custom_launch.dart';
import 'package:dsh_app/launch/launch_import.dart' show LaunchImport;
import 'package:dsh_app/state/launch_screen_state.dart';
import 'package:dsh_app/tavern/tavern_backgrounds.dart';
import 'package:dsh_app/wallpaper/custom_wallpaper.dart';
import 'package:dsh_app/wallpaper/wallpaper_import.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

class _Store extends InMemorySharedPreferencesStore {
  _Store(super.data) : super.withData();
  bool refuse = true;
  bool throws = false;
  int writes = 0;
  @override
  Future<bool> remove(String key) async {
    if (refuse) {
      if (throws) throw StateError('controlled removal refusal');
      return false;
    }
    return super.remove(key);
  }

  @override
  Future<bool> setValue(String type, String key, Object value) async {
    if (key == 'flutter.${CustomLaunch.prefsKey}' || key == 'flutter.tavern.background.synthetic') {
      writes++;
      if (refuse) {
        if (throws) throw StateError('controlled preference refusal');
        return false;
      }
    }
    return super.setValue(type, key, value);
  }
}

class _PendingLaunch extends LaunchImport {
  final result = Completer<(CustomLaunch?, LaunchImportProblem?)>();
  @override
  Future<(CustomLaunch?, LaunchImportProblem?)> pick({CustomLaunch? previous}) => result.future;
}

class _Import extends WallpaperImport {
  _Import(this.picture) : super(directory: () async => Directory.systemTemp);
  final CustomWallpaper picture;
  @override
  Future<(CustomWallpaper?, LaunchImportProblem?)> pick({CustomWallpaper? previous}) async => (picture, null);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late SharedPreferencesStorePlatform before;
  setUp(() {
    before = SharedPreferencesStorePlatform.instance;
    dir = Directory.systemTemp.createTempSync('launch-persistence');
    SharedPreferences.resetStatic();
  });
  tearDown(() {
    SharedPreferences.resetStatic();
    SharedPreferencesStorePlatform.instance = before;
    dir.deleteSync(recursive: true);
  });
  for (final thrown in [false, true]) {
    test(
      'startup preference refuses disable (${thrown ? 'exception' : 'false'}), keeps confirmed choice and permits retry',
      () async {
        final file = File('${dir.path}/launch.png')..writeAsBytesSync([1]);
        final launch = CustomLaunch(kind: LaunchMediaKind.image, path: file.path, width: 1, height: 1);
        final store = _Store({'flutter.${CustomLaunch.prefsKey}': jsonEncode(launch.toJson())})..throws = thrown;
        SharedPreferencesStorePlatform.instance = store;
        final c = ProviderContainer();
        addTearDown(c.dispose);
        expect((await c.read(customLaunchProvider.future))!.on, isTrue);
        final ctrl = c.read(customLaunchProvider.notifier);
        expect(await ctrl.use(false), isFalse);
        expect(c.read(customLaunchProvider).value!.on, isTrue);
        expect((await CustomLaunch.load())!.on, isTrue);
        store.refuse = false;
        expect(await ctrl.use(false), isTrue);
        expect(store.writes, 2);
        expect(c.read(customLaunchProvider).value!.on, isFalse);
        expect((await CustomLaunch.load())!.on, isFalse);
        expect(file.existsSync(), isTrue);
      },
    );

    test('failed toggle does not change the later result of a pending picker ($thrown)', () async {
      final a = File('${dir.path}/a.png')..writeAsBytesSync([1]);
      final b = File('${dir.path}/b.png')..writeAsBytesSync([2]);
      CustomLaunch launch(File f) => CustomLaunch(kind: LaunchMediaKind.image, path: f.path, width: 1, height: 1);
      final store = _Store({'flutter.${CustomLaunch.prefsKey}': jsonEncode(launch(a).toJson())})..throws = thrown;
      SharedPreferencesStorePlatform.instance = store;
      final picker = _PendingLaunch();
      final c = ProviderContainer(overrides: [launchImportProvider.overrideWithValue(picker)]);
      addTearDown(c.dispose);
      await c.read(customLaunchProvider.future);
      final ctrl = c.read(customLaunchProvider.notifier);
      final choosing = ctrl.choose();
      expect(await ctrl.use(false), isFalse);
      expect(c.read(customLaunchProvider).value!.on, isTrue);
      store.refuse = false;
      picker.result.complete((launch(b), null));
      expect(await choosing, isNull);
      expect(c.read(customLaunchProvider).value!.path, b.path);
      expect((await CustomLaunch.load())!.on, isTrue);
    });
    test(
      'tavern background refuses save (${thrown ? 'exception' : 'false'}), keeps prior and reports failure',
      () async {
        final oldFile = File('${dir.path}/old.jpg')..writeAsBytesSync([1]);
        final newFile = File('${dir.path}/new.jpg')..writeAsBytesSync([2]);
        final old = CustomWallpaper(path: oldFile.path, width: 1, height: 1);
        final picked = CustomWallpaper(path: newFile.path, width: 1, height: 1);
        final store = _Store({'flutter.tavern.background.synthetic': jsonEncode(old.toJson())})..throws = thrown;
        SharedPreferencesStorePlatform.instance = store;
        final c = ProviderContainer(overrides: [tavernBackgroundImportProvider.overrideWithValue(_Import(picked))]);
        addTearDown(c.dispose);
        final provider = tavernChatBackgroundProvider('synthetic');
        final sub = c.listen(provider, (_, _) {});
        addTearDown(sub.close);
        await pumpEventQueue();
        expect(c.read(provider)?.path, oldFile.path);
        final result = await c.read(provider.notifier).choose();
        expect(result, LaunchImportProblem.unreadable);
        expect(c.read(provider)?.path, oldFile.path);
        expect(oldFile.existsSync(), isTrue);
        expect(
          newFile.existsSync(),
          isFalse,
          reason: 'unreferenced new import has been safely reclaimed after verified preference reload',
        );
        await c.read(provider.notifier).remove();
        expect(c.read(provider)?.path, oldFile.path);
        expect(oldFile.existsSync(), isTrue);
        await (await SharedPreferences.getInstance()).reload();
        expect(
          jsonDecode(
            (await SharedPreferences.getInstance()).getString(TavernChatBackground.keyFor('synthetic'))!,
          )['path'],
          oldFile.path,
        );
      },
    );
  }
}
