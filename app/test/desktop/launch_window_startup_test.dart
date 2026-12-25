import 'dart:async';

import 'package:dsh_app/desktop/platform.dart';
import 'package:dsh_app/desktop/runner_channel.dart';
import 'package:dsh_app/desktop/window.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final window = DesktopWindow.instance;
  const native = MethodChannel('dsh/desktop');
  const screen = MethodChannel('dev.leanflutter.plugins/screen_retriever');
  const wm = MethodChannel('window_manager');
  const tray = MethodChannel('tray_manager');
  late bool mac, login, trayReady;
  late List<String> events;
  late Completer<void> restoreStarted, releaseRestore;
  setUp(() {
    debugDesktop = true;
    SharedPreferences.setMockInitialValues({
      'desktop.window_bounds': ['100', '100', '1024', '720'],
    });
    window.debugReset();
    mac = false;
    login = false;
    trayReady = true;
    events = [];
    restoreStarted = Completer<void>();
    releaseRestore = Completer<void>();
    const display = {
      'id': 'monitor',
      'size': {'width': 1920.0, 'height': 1080.0},
    };
    messenger.setMockMethodCallHandler(
      screen,
      (call) async => call.method == 'getAllDisplays'
          ? {
              'displays': [display],
            }
          : display,
    );
    messenger.setMockMethodCallHandler(native, (call) async {
      return switch (call.method) {
        'openedAtLogin' => login,
        'getAutoStart' => true,
        'trayInit' => trayReady,
        _ => null,
      };
    });
    messenger.setMockMethodCallHandler(tray, (call) async {
      if (!trayReady) throw PlatformException(code: 'tray-unavailable');
      return true;
    });
    messenger.setMockMethodCallHandler(wm, (call) async {
      if (call.method == 'setBounds' && (call.arguments as Map)['x'] == 100.0) {
        events.add('restore-start');
        restoreStarted.complete();
        await releaseRestore.future;
        events.add('restore-done');
      } else {
        events.add(call.method);
      }
      return call.method.startsWith('is') ? false : null;
    });
  });
  tearDown(() {
    WidgetsBinding.instance.removeObserver(window);
    windowManager.removeListener(window);
    trayManager.removeListener(window);
    removeRunnerCallHandler('onTrayAction');
    removeRunnerCallHandler('onMenu');
    window.debugReset();
    debugDesktop = false;
    for (final channel in [native, screen, wm, tray]) {
      messenger.setMockMethodCallHandler(channel, null);
    }
  });

  test('tray recovers during a minimized startup fallback that already shows the window', () async {
    window
      ..debugIsWindows = true
      ..debugIsMacOS = false
      ..debugIsLinux = false;
    messenger.setMockMethodCallHandler(native, (call) async {
      if (call.method == 'trayInit') throw PlatformException(code: 'tray-unavailable');
      return call.method == 'getAutoStart' ? true : null;
    });
    messenger.setMockMethodCallHandler(wm, (call) async {
      events.add(call.method);
      if (call.method == 'show') {
        await messenger.handlePlatformMessage(
          native.name,
          native.codec.encodeMethodCall(const MethodCall('onTrayAction', 'restored')),
          (_) {},
        );
      }
      return call.method.startsWith('is') ? false : null;
    });
    expect(await window.init(startMinimized: true), isTrue);
    expect(events, containsAllInOrder(['setBounds', 'show', 'focus']));
  });

  for (final (name, isMac, openedAtLogin, minimized, hasTray, foreground) in [
    ('regular foreground', false, false, false, true, true),
    ('explicit minimized', false, false, true, true, false),
    ('macOS login item', true, true, false, true, false),
    ('minimized but no tray', false, false, true, false, true),
  ]) {
    test('$name: startup reports its real window disposition after restoring bounds', () async {
      mac = isMac;
      login = openedAtLogin;
      trayReady = hasTray;
      window
        ..debugIsWindows = !mac
        ..debugIsMacOS = mac
        ..debugIsLinux = false;
      var returned = false;
      final init = window.init(startMinimized: minimized).then((value) {
        returned = true;
        return value;
      });
      await restoreStarted.future.timeout(const Duration(seconds: 3));
      await Future<void>.delayed(Duration.zero);
      expect(returned, isFalse, reason: 'The stored window restore must finish before launching Flutter media');
      expect(events, isNot(contains('show')));
      releaseRestore.complete();
      expect(await init, foreground);
      expect(events.where((event) => event == 'show').length, foreground ? 1 : 0);
      if (foreground) expect(events, containsAllInOrder(['restore-done', 'show', 'focus']));
    });
  }
}
