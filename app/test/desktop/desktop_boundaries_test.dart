import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/desktop/native/files_channel.dart';
import 'package:dsh_app/desktop/window.dart';
import 'package:dsh_app/remote/secret_store.dart';
import 'package:dsh_app/runtime/runtime_state.dart';
import 'package:dsh_app/state/computers_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/device_hub_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/ui/remote/remote_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import '../remote/support/fake_relay.dart';
import '../shell/golden_harness.dart';

class _Refused extends InMemorySharedPreferencesStore {
  _Refused(super.data) : super.withData();
  bool fail = false;

  @override
  Future<bool> setValue(String type, String key, Object value) async {
    if (fail) throw const FileSystemException('full');
    return false;
  }
}

void main() {
  test('a saved title bar must stay usable on the remaining display', () {
    const screen = Rect.fromLTWH(0, 0, 1920, 1080);
    bool reachable(double x, double y) => DesktopWindow.reachable(Rect.fromLTWH(x, y, 960, 720), screen);
    expect(reachable(0, -100), isFalse);
    expect(reachable(-840, -16), isTrue);
    expect(reachable(-841, 0), isFalse);
    expect(reachable(0, -17), isFalse);
    expect(reachable(0, 1040), isFalse);
  });

  test('concurrent downloads keep the original, extension and actual numbered paths', () async {
    final folder = await Directory.systemTemp.createTemp('desktop-download-');
    addTearDown(() => folder.delete(recursive: true));
    final source = await File('${folder.path}/source').writeAsString('new');
    for (final name in ['report.v1.PDF', 'README', '.config']) {
      final original = await File('${folder.path}/$name').writeAsString('old');
      final paths = await Future.wait([saveDownload(source, folder, name), saveDownload(source, folder, name)]);
      final stem = name == 'report.v1.PDF' ? 'report.v1' : name;
      final ext = name.substring(stem.length);
      expect(
        paths.map((path) => File(path).uri.pathSegments.last),
        unorderedEquals(['$stem (1)$ext', '$stem (2)$ext']),
      );
      expect(await original.readAsString(), 'old');
      for (final path in paths) {
        expect(await File(path).readAsString(), 'new');
      }
    }
  });

  test('refused and throwing writes do not publish a rename or removal', () async {
    SharedPreferences.setMockInitialValues({});
    final previous = SharedPreferencesStorePlatform.instance;
    final store = _Refused({
      'flutter.${ComputersController.prefsKey}': jsonEncode([
        {'name': 'desk', 'key': base64Url.encode(List.filled(32, 0))},
      ]),
    });
    SharedPreferencesStorePlatform.instance = store;
    addTearDown(() {
      SharedPreferences.resetStatic();
      SharedPreferencesStorePlatform.instance = previous;
    });
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final controller = container.read(computersProvider.notifier);
    await controller.ready;
    final desk = container.read(computersProvider).computers.single;
    await expectLater(controller.rename(desk.id, 'other'), throwsStateError);
    store.fail = true;
    await expectLater(controller.remove(desk.id), throwsA(isA<FileSystemException>()));
    expect(container.read(computersProvider).computers.single, same(desk));
  });

  testWidgets('RemoteScreen surfaces persistence failures when renaming or removing a paired computer', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final previous = SharedPreferencesStorePlatform.instance;
    final store = _Refused({
      'flutter.${ComputersController.prefsKey}': jsonEncode([
        {'name': 'desk', 'key': base64Url.encode(List.filled(32, 0))},
      ]),
    });
    SharedPreferencesStorePlatform.instance = store;
    addTearDown(() {
      SharedPreferences.resetStatic();
      SharedPreferencesStorePlatform.instance = previous;
    });

    usePhoneSurface(tester);
    await tester.pumpWidget(
      goldenApp(
        home: const RemoteScreen(),
        brightness: Brightness.light,
        overrides: [
          secretStoreProvider.overrideWithValue(MemorySecretStore()),
          networkKicksProvider.overrideWithValue(const Stream.empty()),
          relayBackendProvider.overrideWithValue(FakeRelayBackend()),
          hostLinkStatusProvider.overrideWith((ref, host) => Stream.value(HostLinkStatus.idle)),
          localRuntimeProvider.overrideWith(
            () => FakeRuntime(const LocalRuntimeState(loaded: true, status: runningStatus)),
          ),
          deviceHubProvider.overrideWith((ref) async => null),
        ],
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final container = ProviderScope.containerOf(tester.element(find.byType(RemoteScreen)));
    final desk = container.read(computersProvider).computers.single;
    final row = find.byKey(ValueKey('computer-${desk.id}'));
    expect(row, findsOneWidget);

    // Rename fails when SharedPreferences refuses the write -> shows SnackBar and keeps original name.
    await tester.tap(find.descendant(of: row, matching: find.byTooltip('编辑')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'renamed');
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('没能保存，请重试'), findsOneWidget);
    expect(container.read(computersProvider).computers.single.name, 'desk');

    // Remove fails when SharedPreferences throws -> shows SnackBar and keeps the computer.
    store.fail = true;
    await tester.tap(find.descendant(of: row, matching: find.byTooltip('编辑')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('移除'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('移除').last);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('没能完成，再试一次'), findsOneWidget);
    expect(container.read(computersProvider).computers.single.id, desk.id);
  });
}
