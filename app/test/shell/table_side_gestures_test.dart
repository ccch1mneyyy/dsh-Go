// #4408: use actual HomeShell/ChatScreen/Markdown, not a stand-in for the drawer.
import 'dart:ui' show GestureSettings;

import 'package:dsh_app/desktop/platform.dart';
import 'package:dsh_app/state/android_features.dart';
import 'package:dsh_app/state/chat_state.dart';
import 'package:dsh_app/ui/chat/chat_screen.dart';
import 'package:dsh_app/ui/chat/render/code_block.dart';
import 'package:dsh_app/ui/chat/render/markdown_body.dart';
import 'package:dsh_app/ui/shell/home_shell.dart';
import 'package:dsh_app/ui/shell/quick_panel.dart';
import 'package:dsh_app/ui/shell/sessions_drawer.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../chat/support/harness.dart';
import '../chat/support/sample_chat.dart';
import 'adaptive/support.dart';

const _sample = '''| 方案 | iPhone 能否使用 | 能否自动连点 | 适合程度 |
| --- | --- | --- | --- |
| iOS 语音控制 + 快捷指令 | 能 | 不能 | 仅适合打开 App |
| DSH Go 手机操控 | 能 | 目前不适合秒杀 | 一般代办 |''';
final _code = '```text\n${'a' * 140}\n```';
final _drawer = find.byType(SessionsDrawer);
final _panel = find.byType(QuickPanel);

Future<void> _pump(
  WidgetTester tester,
  String os,
  double slop,
  String reply, {
  Size width = const Size(402, 874),
  double dpr = 3,
}) async {
  tester.view.devicePixelRatio = dpr;
  tester.view.physicalSize = width * dpr;
  tester.view.gestureSettings = GestureSettings(physicalTouchSlop: slop * dpr);
  final padding = FakeViewPadding(top: 40 * dpr, bottom: 24 * dpr);
  tester.view.padding = padding;
  tester.view.viewPadding = padding;
  addTearDown(tester.view.reset);
  debugDesktop = false;
  mockClipboard(tester);
  await tester.pumpWidget(
    testApp(
      Builder(
        builder: (context) => Theme(
          data: Theme.of(context).copyWith(platform: defaultTargetPlatform),
          child: HomeShell(chatBuilder: (openDrawer) => ChatScreen(onOpenDrawer: openDrawer, backdrop: false)),
        ),
      ),
      overrides: [
        ...homeOverrides(chat: (_) => ChatState(loading: false, items: [user(1, 'q'), assistant(2, reply)])),
        operatingSystemProvider.overrideWithValue(os),
      ],
    ),
  );
  await pumpFrames(tester, 8);
}

ScrollableState _horizontal(WidgetTester tester, Finder content, {bool inner = false}) => tester
    .stateList<ScrollableState>(
      inner
          ? find.descendant(of: content, matching: find.byType(Scrollable))
          : find.ancestor(of: content, matching: find.byType(Scrollable)),
    )
    .singleWhere((s) => s.axisDirection == AxisDirection.right);

Rect _viewport(WidgetTester tester, ScrollableState scroll) => tester.getRect(find.byWidget(scroll.widget));

Future<void> _drag(WidgetTester tester, Offset from, double dx, {int steps = 20, bool noPanels = true}) async {
  final finger = await tester.startGesture(from);
  for (var i = 0; i < steps; i++) {
    await finger.moveBy(Offset(dx, 0));
    await tester.pump(const Duration(milliseconds: 16));
    if (noPanels) {
      expect(_drawer, findsNothing, reason: 'Drawer must not take a horizontal content gesture');
      expect(_panel, findsNothing, reason: 'Quick panel must not take a horizontal content gesture');
    }
  }
  await tester.pump(const Duration(milliseconds: 400));
  await finger.up();
  await pumpFrames(tester, 10);
}

Future<void> _reach(WidgetTester tester, ScrollableState scroll, {required bool end, required double step}) async {
  final position = scroll.position;
  for (
    var i = 0;
    i < 12 && (end ? position.maxScrollExtent - position.pixels : position.pixels - position.minScrollExtent) > 1;
    i++
  ) {
    await _drag(tester, _viewport(tester, scroll).center, end ? -step : step);
  }
  expect(position.pixels, closeTo(end ? position.maxScrollExtent : position.minScrollExtent, 1));
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    freezeClocks();
  });
  tearDown(() {
    thawClocks();
    debugDesktop = false;
  });
  // OHOS uses the Android Flutter target in this upstream-hosted SDK test; `os`
  // and slop are independently set to model its different gesture configuration.
  for (final (label, os, target, slop, step) in [
    ('iOS default slop', 'ios', TargetPlatform.iOS, 18.0, 6.0),
    ('Android exact slop', 'android', TargetPlatform.android, 8.0, 8.0),
    ('HarmonyOS representative slop', 'ohos', TargetPlatform.android, 12.0, 6.0),
    ('Android lower slop control', 'android', TargetPlatform.android, 4.0, 4.0),
  ]) {
    testWidgets('$label: all four Markdown columns can be read in both directions without a panel', (tester) async {
      await _pump(tester, os, slop, _sample);
      final table = find.byType(Table);
      expect(table, findsOneWidget);
      final scroll = _horizontal(tester, table);
      final v = _viewport(tester, scroll);
      expect(scroll.position.maxScrollExtent, greaterThan(16));
      expect(
        tester.getRect(table).left,
        closeTo(v.left, 1),
        reason: 'First column is available when the table is at its start',
      );
      await _reach(tester, scroll, end: true, step: step);
      expect(tester.getRect(table).right, closeTo(v.right, 1), reason: 'Last column is accessible');
      await _reach(tester, scroll, end: false, step: step);
      expect(tester.getRect(table).left, closeTo(v.left, 1), reason: 'Can always return to the first column');
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant.only(target));
  }

  testWidgets('iOS: leftward table scrolling remains owned by the table (existing quick-panel control)', (
    tester,
  ) async {
    await _pump(tester, 'ios', 18, _sample);
    final scroll = _horizontal(tester, find.byType(Table));
    await _reach(tester, scroll, end: true, step: 6);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('iOS: a tap and a vertical gesture starting in the table do not open the panels', (tester) async {
    await _pump(tester, 'ios', 18, '${'Paragraph with enough content.\n\n' * 25}\n$_sample');
    final table = find.byType(Table), horizontal = _horizontal(tester, find.byType(Table));
    final vertical = tester
        .stateList<ScrollableState>(find.ancestor(of: table, matching: find.byType(Scrollable)))
        .firstWhere((s) => s.axisDirection == AxisDirection.up || s.axisDirection == AxisDirection.down);
    final area = _viewport(tester, horizontal);
    await tester.tapAt(area.center);
    await tester.pump();
    expect(_drawer, findsNothing);
    expect(_panel, findsNothing);
    final initial = vertical.position.pixels;
    final finger = await tester.startGesture(area.center);
    for (var i = 0; i < 12; i++) {
      await finger.moveBy(const Offset(0, 8));
      await tester.pump(const Duration(milliseconds: 16));
      expect(_drawer, findsNothing);
      expect(_panel, findsNothing);
    }
    await finger.up();
    await pumpFrames(tester, 8);
    expect((vertical.position.pixels - initial).abs(), greaterThan(16));
    expect(horizontal.position.pixels, closeTo(0, 1));
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('iOS: code block uses the same content-versus-panel ownership in reverse', (tester) async {
    await _pump(tester, 'ios', 18, _code);
    final scroll = _horizontal(tester, find.byType(CodeBlock), inner: true);
    final from = _viewport(tester, scroll).center;
    await _drag(tester, from, -6, steps: 20);
    final offset = scroll.position.pixels;
    expect(offset, greaterThan(60));
    await _drag(tester, from, 6, steps: 12);
    expect(scroll.position.pixels, lessThan(offset - 30));
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('iOS: non-horizontal plain chat still opens both side panels and returns to chat', (tester) async {
    await _pump(tester, 'ios', 18, 'A plain answer');
    final center = const Offset(201, 420);
    final finger = await tester.startGesture(center);
    await finger.moveBy(const Offset(6, 0));
    await tester.pump();
    expect(_drawer, findsNothing);
    for (var i = 0; i < 35; i++) {
      await finger.moveBy(const Offset(6, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(_drawer, findsOneWidget);
    await tester.pump(const Duration(milliseconds: 400));
    await finger.up();
    await pumpFrames(tester, 10);
    await tester.binding.handlePopRoute();
    await pumpFrames(tester, 10);
    expect(_drawer, findsNothing);
    await _drag(tester, center, -6, steps: 40, noPanels: false);
    expect(_panel, findsOneWidget);
    await tester.binding.handlePopRoute();
    await pumpFrames(tester, 10);
    expect(_panel, findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('desktop narrow Markdown table keeps horizontal pointer scrolling without the mobile shell', (
    tester,
  ) async {
    debugDesktop = true;
    useWindow(tester, const Size(1024, 800));
    await tester.pumpWidget(
      testApp(
        Builder(
          builder: (context) => Theme(
            data: Theme.of(context).copyWith(platform: TargetPlatform.windows),
            child: const Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(width: 402, child: MarkdownBody(text: _sample, selectable: false)),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final table = find.byType(Table);
    final scroll = _horizontal(tester, table);
    expect(scroll.position.maxScrollExtent, greaterThan(16));
    tester.binding.handlePointerEvent(
      PointerScrollEvent(
        position: _viewport(tester, scroll).center,
        scrollDelta: const Offset(100, 0),
        kind: PointerDeviceKind.mouse,
      ),
    );
    await tester.pumpAndSettle();
    expect(scroll.position.pixels, greaterThan(0));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
