// Multi-select from the desktop conversation list must always expose the
// same exit and bulk actions as the drawer on mobile.
import 'package:dsh_app/desktop/ui/desktop_layout_state.dart';
import 'package:dsh_app/desktop/ui/desktop_sidebar.dart';
import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/state/agent_backend_state.dart' show agentBackendChoiceProvider;
import 'package:dsh_app/state/drawer_view_state.dart';
import 'package:dsh_app/state/sessions_state.dart';
import 'package:dsh_app/ui/shell/drawer/selection_bars.dart';
import 'package:dsh_app/ui/shell/drawer/session_tile.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../chat/support/harness.dart';
import '../shell/adaptive/support.dart';
import 'support.dart';

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 40; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

Future<ProviderContainer> _pump(
  WidgetTester tester, {
  Locale locale = AppLocale.zhCN,
  double width = DesktopLayout.defaultWidth,
  List<Override> extra = const [],
}) async {
  useDesktop(tester, const Size(1280, 800));
  mockClipboard(tester);
  await tester.pumpWidget(
    desktopApp(
      locale: locale,
      overrides: [
        ...desktopOverrides(layout: DesktopLayout(loaded: true, sidebarWidth: width)),
        ...extra,
      ],
    ),
  );
  await _settle(tester);
  return ProviderScope.containerOf(tester.element(find.byType(DesktopSidebar)));
}

Finder _row(String title) => find.widgetWithText(SessionTile, title);

Future<void> _startFromRow(WidgetTester tester) async {
  await tester.tap(_row('给设置页加深色模式'), buttons: kSecondaryMouseButton, kind: PointerDeviceKind.mouse);
  await _settle(tester);
  await tester.tap(find.text(appL10n.shellMultiSelect));
  await _settle(tester);
}

Future<void> _startFromMenu(WidgetTester tester) async {
  await tester.tap(find.byTooltip(appL10n.shellChatList));
  await _settle(tester);
  await tester.tap(find.text(appL10n.shellMultiSelect));
  await _settle(tester);
}

class _ReadOnly extends Notifier<bool> {
  @override
  bool build() => false;
  void enable() => state = true;
}

final _readOnlyProvider = NotifierProvider<_ReadOnly, bool>(_ReadOnly.new);

void main() {
  setUpAll(loadDesktopFonts);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    freezeClocks();
  });
  tearDown(thawClocks);

  testWidgets('desktop row menu enters multi-select and Done restores open-on-click', (tester) async {
    final container = await _pump(tester);
    await _startFromRow(tester);
    expect(container.read(drawerSelectionProvider), {'s2'});
    expect(find.byType(DrawerSelectionHeader), findsOneWidget);
    expect(find.byType(SelectionActionBar), findsOneWidget);
    expect(find.byType(DoneButton).hitTestable(), findsOneWidget);
    await tester.tap(_row('解释 proot 的 link2symlink'));
    await _settle(tester);
    expect(container.read(drawerSelectionProvider), {'s2', 's3'});
    expect(container.read(currentSessionProvider), 's1');
    await tester.tap(find.text(appL10n.shellSelectAll));
    await _settle(tester);
    expect(container.read(drawerSelectionProvider), sampleSessions().map((s) => s.sessionId).toSet());
    await tester.tap(find.text(appL10n.shellDeselectAll));
    await _settle(tester);
    expect(container.read(drawerSelectionProvider), isEmpty);

    await tester.tap(find.byType(DoneButton));
    await _settle(tester);
    expect(container.read(drawerSelectionProvider), isNull);
    expect(find.byType(SelectionActionBar), findsNothing);
    await tester.tap(_row('给设置页加深色模式'));
    await _settle(tester);
    expect(container.read(currentSessionProvider), 's2');
    expect(tester.takeException(), isNull);
  });

  testWidgets('desktop list menu Esc exits an empty selection, leaving the list open', (tester) async {
    final container = await _pump(tester);
    await _startFromMenu(tester);
    expect(container.read(drawerSelectionProvider), isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
    expect(container.read(drawerSelectionProvider), isNull);
    expect(_row('给设置页加深色模式').hitTestable(), findsOneWidget);
    expect(find.byType(DesktopSidebar), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('folding the desktop list retires its active selection', (tester) async {
    final container = await _pump(tester);
    await _startFromRow(tester);
    expect(container.read(drawerSelectionProvider), {'s2'});
    await container.read(desktopLayoutProvider.notifier).setFolded(true);
    await _settle(tester);
    expect(container.read(drawerSelectionProvider), isNull);
    await container.read(desktopLayoutProvider.notifier).setFolded(false);
    await _settle(tester);
    expect(_row('给设置页加深色模式').hitTestable(), findsOneWidget);
    expect(find.byType(DoneButton), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a temporary read-only list still offers Done but disables bulk operations', (tester) async {
    final container = await _pump(
      tester,
      extra: [
        drawerScopeProvider.overrideWith(
          (ref) => DrawerScope(
            sessions: sampleSessions(),
            bots: const [],
            scoped: false,
            readOnly: ref.watch(_readOnlyProvider),
          ),
        ),
      ],
    );
    await _startFromRow(tester);
    expect(container.read(drawerSelectionProvider), {'s2'});
    container.read(_readOnlyProvider.notifier).enable();
    await _settle(tester);
    expect(find.byType(DoneButton).hitTestable(), findsOneWidget);
    final semantics = tester.widgetList<Semantics>(
      find.descendant(of: find.byType(SelectionActionBar), matching: find.byType(Semantics)),
    );
    for (final label in [appL10n.shellMoveToFolder, appL10n.commonPin, appL10n.shellArchive, appL10n.commonDelete]) {
      final key = semantics.singleWhere((s) => s.properties.label == label);
      expect(key.properties.enabled, isFalse);
      expect(key.properties.onTap, isNull);
    }
    await tester.tap(find.byType(DoneButton));
    await _settle(tester);
    expect(container.read(drawerSelectionProvider), isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('switching from DSH to an external engine retires the DSH selection', (tester) async {
    final container = await _pump(tester);
    await _startFromRow(tester);
    expect(container.read(drawerSelectionProvider), {'s2'});
    await tester.tap(find.byKey(const ValueKey('desktop-agent-pill-claude')));
    await _settle(tester);
    expect(container.read(agentBackendChoiceProvider), 'claude');
    expect(container.read(drawerSelectionProvider), isNull);
    expect(find.byType(DoneButton), findsNothing);
    await tester.tap(find.descendant(of: find.byType(DesktopAgentSwitcher), matching: find.text('DSH')));
    await _settle(tester);
    expect(container.read(agentBackendChoiceProvider), isNull);
    expect(container.read(drawerSelectionProvider), isNull);
    expect(_row('给设置页加深色模式').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('bulk actions grow naturally for a narrow desktop list with 2x text', (tester) async {
    useDesktop(tester, const Size(1280, 800));
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      testApp(
        Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: DesktopLayout.minWidth,
              child: Consumer(
                builder: (context, ref, _) => Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [SelectionActionBar(ownerContext: context, ownerRef: ref)],
                ),
              ),
            ),
          ),
        ),
        overrides: homeOverrides(),
      ),
    );
    await _settle(tester);
    final bar = find.byType(SelectionActionBar);
    expect(tester.getSize(bar).height, greaterThan(SelectionActionBar.keyHeight + 16));
    expect(tester.takeException(), isNull);
  });

  testWidgets('narrow desktop bulk action label bounds and semantics survive 2x active selection', (tester) async {
    useDesktop(tester, const Size(1280, 800));
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpWidget(
      testApp(
        Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: DesktopLayout.minWidth,
              child: Consumer(
                builder: (context, ref, _) => Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [SelectionActionBar(ownerContext: context, ownerRef: ref)],
                ),
              ),
            ),
          ),
        ),
        overrides: homeOverrides(),
      ),
    );
    await _settle(tester);
    final bar = find.byType(SelectionActionBar);
    final container = ProviderScope.containerOf(tester.element(bar));
    container.read(drawerSelectionProvider.notifier).start('s2');
    await _settle(tester);
    expect(container.read(drawerSelectionProvider), {'s2'});
    expect(tester.getSize(bar).height, greaterThan(SelectionActionBar.keyHeight + 16));
    final bounds = tester.getRect(bar);
    for (final label in [appL10n.shellMoveToFolder, appL10n.commonPin, appL10n.shellArchive, appL10n.commonDelete]) {
      final text = find.descendant(of: bar, matching: find.text(label));
      expect(text.hitTestable(), findsOneWidget);
      final rect = tester.getRect(text);
      expect(rect.top, greaterThanOrEqualTo(bounds.top));
      expect(rect.bottom, lessThanOrEqualTo(bounds.bottom));
      expect(
        tester
            .widgetList<Semantics>(find.descendant(of: bar, matching: find.byType(Semantics)))
            .where((s) => s.properties.label == label),
        hasLength(1),
      );
    }
    expect(tester.takeException(), isNull);
  });

  for (final locale in AppLocale.all) {
    testWidgets('selection exit stays clickable at minimum sidebar width (${locale.languageCode})', (tester) async {
      final container = await _pump(tester, locale: locale, width: DesktopLayout.minWidth);
      await _startFromMenu(tester);
      expect(container.read(drawerSelectionProvider), isEmpty);
      final done = find.byType(DoneButton);
      expect(done.hitTestable(), findsOneWidget);
      final header = tester.getRect(find.byType(DrawerSelectionHeader));
      final rect = tester.getRect(done);
      expect(rect.left, greaterThanOrEqualTo(header.left));
      expect(rect.right, lessThanOrEqualTo(header.right));
      await tester.tap(done);
      await _settle(tester);
      expect(container.read(drawerSelectionProvider), isNull);
      expect(tester.takeException(), isNull);
    });
  }
}
