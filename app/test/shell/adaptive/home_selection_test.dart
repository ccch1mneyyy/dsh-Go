// A hidden overlay and a visible sidebar share the same selection. Only the
// shell that actually hides the list should be allowed to retire it.
import 'package:dsh_app/state/adaptive_layout_state.dart';
import 'package:dsh_app/state/android_features.dart' show operatingSystemProvider;
import 'package:dsh_app/ui/chat/chat_screen.dart';
import 'package:dsh_app/state/drawer_view_state.dart';
import 'package:dsh_app/ui/shell/drawer/selection_bars.dart';
import 'package:dsh_app/ui/shell/drawer/drawer_filter_bar.dart';
import 'package:dsh_app/ui/shell/drawer/session_tile.dart';
import 'package:dsh_app/ui/shell/home_shell.dart';
import 'package:dsh_app/ui/shell/sessions_drawer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../chat/support/harness.dart';
import 'support.dart';

ProviderContainer _container(WidgetTester tester) => ProviderScope.containerOf(tester.element(find.byType(HomeShell)));

Future<void> _startFromRow(WidgetTester tester) async {
  await tester.longPress(find.widgetWithText(SessionTile, '给设置页加深色模式'));
  await pumpFrames(tester, 20);
  await tester.tap(find.text('多选'));
  await pumpFrames(tester, 20);
}

void main() {
  setUpAll(loadTestFonts);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    freezeClocks();
  });
  tearDown(thawClocks);

  testWidgets('tablet sidebar keeps selection while its overlay drawer is hidden', (tester) async {
    useWindow(tester, const Size(1280, 800));
    mockClipboard(tester);
    await tester.pumpWidget(homeApp(prefs: const LayoutPrefs(loaded: true, panelOpen: false)));
    await pumpFrames(tester, 20);
    expect(find.byType(SessionsDrawer), findsOneWidget);
    await _startFromRow(tester);
    expect(_container(tester).read(drawerSelectionProvider), {'s2'});
    expect(find.byType(DoneButton).hitTestable(), findsOneWidget);
    await tester.tap(find.widgetWithText(SessionTile, '解释 proot 的 link2symlink'));
    await pumpFrames(tester, 20);
    expect(_container(tester).read(drawerSelectionProvider), {'s2', 's3'});

    await tester.tap(find.byType(DoneButton));
    await pumpFrames(tester, 20);
    expect(_container(tester).read(drawerSelectionProvider), isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('collapsing the tablet sidebar retires the selection', (tester) async {
    useWindow(tester, const Size(1280, 800));
    mockClipboard(tester);
    await tester.pumpWidget(homeApp(prefs: const LayoutPrefs(loaded: true, panelOpen: false)));
    await pumpFrames(tester, 20);
    await _startFromRow(tester);
    final container = _container(tester);
    expect(container.read(drawerSelectionProvider), {'s2'});
    await container.read(layoutPrefsProvider.notifier).setSidebarOpen(false);
    await pumpFrames(tester, 20);
    expect(container.read(drawerSelectionProvider), isNull);
    expect(find.byType(DoneButton), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a selection replaced before the last visible list closes is retired as well', (tester) async {
    useWindow(tester, const Size(1280, 800));
    mockClipboard(tester);
    await tester.pumpWidget(homeApp(prefs: const LayoutPrefs(loaded: true, panelOpen: false)));
    await pumpFrames(tester, 20);
    await _startFromRow(tester);
    final container = _container(tester);
    expect(container.read(drawerSelectionProvider), {'s2'});
    final selection = container.read(drawerSelectionProvider.notifier);
    // A late bulk-action result can replace the selected IDs while the
    // shell is retiring the hidden list, without changing active=true.
    WidgetsBinding.instance.addPostFrameCallback((_) => selection.setAll(['s3']));
    await container.read(layoutPrefsProvider.notifier).setSidebarOpen(false);
    await pumpFrames(tester, 20);
    expect(container.read(drawerSelectionProvider), isNull);
    expect(find.byType(DoneButton), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tablet options menu starts and maintains an empty selection before choosing rows', (tester) async {
    useWindow(tester, const Size(1280, 854));
    mockClipboard(tester);
    await tester.pumpWidget(homeApp(prefs: const LayoutPrefs(loaded: true, panelOpen: false)));
    await pumpFrames(tester, 20);
    await tester.tap(find.byType(DrawerViewButton).hitTestable());
    await pumpFrames(tester, 20);
    await tester.tap(find.text('多选'));
    await pumpFrames(tester, 20);
    final container = _container(tester);
    expect(container.read(drawerSelectionProvider), isEmpty);
    await tester.tap(find.widgetWithText(SessionTile, '给设置页加深色模式'));
    await pumpFrames(tester, 20);
    expect(container.read(drawerSelectionProvider), {'s2'});
    await tester.tap(find.byType(DoneButton).hitTestable());
    await pumpFrames(tester, 20);
    expect(container.read(drawerSelectionProvider), isNull);
  });

  testWidgets('a hidden sidebar retires a pending selection update in the closing frame', (tester) async {
    useWindow(tester, const Size(1280, 800));
    mockClipboard(tester);
    await tester.pumpWidget(homeApp(prefs: const LayoutPrefs(loaded: true, panelOpen: false)));
    await pumpFrames(tester, 20);
    await _startFromRow(tester);
    final container = _container(tester);
    expect(container.read(drawerSelectionProvider), {'s2'});
    // A failed bulk deletion may replace the selection with its failed rows
    // around the time the list becomes hidden. Queue that completion first.
    await container.read(layoutPrefsProvider.notifier).setSidebarOpen(false);
    var completionRan = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      completionRan = true;
      container.read(drawerSelectionProvider.notifier).setAll({'s3'});
    });
    await pumpFrames(tester, 20);
    expect(completionRan, isTrue);
    expect(container.read(drawerSelectionProvider), isNull);
    expect(find.byType(DoneButton), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final os in ['android', 'ios', 'ohos']) {
    testWidgets('$os phone overlay closing retires selection without tapping Done', (tester) async {
      useWindow(tester, const Size(390, 844));
      mockClipboard(tester);
      await tester.pumpWidget(
        testApp(
          HomeShell(chatBuilder: (openDrawer) => ChatScreen(onOpenDrawer: openDrawer, backdrop: false)),
          overrides: [...homeOverrides(), operatingSystemProvider.overrideWithValue(os)],
        ),
      );
      await pumpFrames(tester, 20);
      await tester.tap(find.byKey(const ValueKey('chat-menu')));
      await pumpFrames(tester, 20);
      await _startFromRow(tester);
      expect(_container(tester).read(drawerSelectionProvider), {'s2'});
      await tester.tapAt(const Offset(380, 400));
      await pumpFrames(tester, 20);
      expect(_container(tester).read(drawerSelectionProvider), isNull);
      expect(find.byType(SessionsDrawer), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
