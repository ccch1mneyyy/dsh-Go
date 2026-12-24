// A detail page must discover late registrations even when there is not
// yet a single known surface to subscribe to.
import 'package:dsh_app/plugins/native/native_model.dart';
import 'package:dsh_app/plugins/native/native_state.dart';
import 'package:dsh_app/ui/plugins/native/native_panel.dart';
import 'package:dsh_app/ui/plugins/native/native_plugin_section.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dsh_app/ui/theme/theme.dart';

import 'support.dart';

void main() {
  Future<void> pumpFrames(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('empty plugin detail catches live registration, removal and closes its shared socket', (tester) async {
    final bridge = FakeBridge(contributions([]));
    final visible = ValueNotifier(true);
    addTearDown(visible.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: nativeOverrides(bridge),
        child: MaterialApp(
          theme: buildLightTheme(),
          home: Scaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: visible,
              builder: (_, open, _) => open ? const NativePluginPanels(package: 'example') : const SizedBox(),
            ),
          ),
        ),
      ),
    );
    await pumpFrames(tester);
    expect(find.byType(NativePanelView), findsNothing);
    expect(bridge.sockets, hasLength(1), reason: 'catalog observation must not depend on already knowing a surface');
    final socket = bridge.socket;
    expect(socket.sent.map((m) => m['t']), ['hello']);
    bridge.views['example/panel'] = const DshGoView(
      pkg: 'example',
      id: 'panel',
      view: {'type': 'text', 'text': 'ready'},
    );
    bridge.raw = contributions([
      plugin(
        'example',
        panels: [
          {
            'id': 'panel',
            'title': 'Panel',
            'placement': ['plugin'],
          },
        ],
      ),
    ], rev: 'new');
    socket.push({'t': 'changed'});
    await pumpFrames(tester);
    expect(find.byType(NativePanelView), findsOneWidget);
    expect(find.text('ready'), findsOneWidget);

    // A reload can replace a failed handler without altering declarations.
    final declared = bridge.raw!;
    bridge.views.clear();
    bridge.raw = contributions([], rev: 'unloading');
    socket.push({'t': 'changed'});
    await pumpFrames(tester);
    bridge.raw = declared;
    socket.push({'t': 'changed'});
    await pumpFrames(tester);
    expect(find.text('ready'), findsNothing);
    expect(find.byType(NativePanelView), findsOneWidget);
    bridge.views['example/panel'] = const DshGoView(
      pkg: 'example',
      id: 'panel',
      view: {'type': 'text', 'text': 'recovered'},
    );
    final container = ProviderScope.containerOf(tester.element(find.byType(NativePluginPanels)));
    final diagnostics = container.read(nativeDiagnosticsProvider.notifier);
    expect(diagnostics.of('example').issues.map((i) => i.pointer), contains('/runtime/panel'));
    diagnostics.report('example', '/runtime/another', [const NativeIssue('', 'other failed', code: 'not-found')]);
    // The same object is what readDshGoContributions returns on HTTP 304.
    socket.push({'t': 'changed'});
    await pumpFrames(tester);
    expect(find.text('recovered'), findsOneWidget, reason: 'a newly registered handler may look identical');

    expect(diagnostics.of('example').issues.map((i) => i.pointer), ['/runtime/another']);

    bridge.raw = contributions([], rev: 'removed');
    socket.push({'t': 'changed'});
    await pumpFrames(tester);
    expect(find.byType(NativePanelView), findsNothing, reason: 'really unloaded plugins still disappear');
    expect(bridge.sockets, hasLength(1));
    expect(socket.closedWith, isNull);
    visible.value = false;
    await pumpFrames(tester);
    expect(socket.closedWith, isNotNull, reason: 'a hidden detail page does not keep the host connected');
  });
}
