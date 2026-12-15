// The hive page and a room in a person's hands.
import 'package:dsh_app/state/agent_backend_state.dart' show agentNewChatCwdProvider;
import 'package:dsh_app/state/hive_state.dart';
import 'package:dsh_app/ui/hive/hive_map.dart';
import 'package:dsh_app/ui/hive/hive_page.dart';
import 'package:dsh_app/ui/hive/room_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../chat/support/harness.dart';
import 'hive_sample.dart';

class _More extends Notifier<int> {
  @override
  int build() => 0;

  void tell() => state++;
}

final _more = NotifierProvider<_More, int>(_More.new);

void main() {
  setUpAll(loadTestFonts);

  Future<void> open(
    WidgetTester tester,
    Widget home, {
    bool quiet = false,
    Locale locale = const Locale('zh', 'CN'),
    double scale = 1,
    bool still = false,
  }) async {
    usePhoneView(tester);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          hiveSourcesProvider.overrideWith((ref) => hiveSample(quiet: quiet, more: ref.watch(_more))),
          hiveClockProvider.overrideWithValue(() => hiveNow),
          agentNewChatCwdProvider.overrideWithValue('/work/dsh-app'),
        ],
        child: MaterialApp(
          theme: testTheme(Brightness.light),
          locale: locale,
          supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale), disableAnimations: still),
            child: child!,
          ),
          home: home,
        ),
      ),
    );
    await run(tester, 300);
  }

  testWidgets('a hive at rest draws nothing more', (tester) async {
    await open(tester, const HivePage(), quiet: true);
    await run(tester, 2000);
    expect(SchedulerBinding.instance.transientCallbackCount, 0);
    expect(find.text('书房电脑'), findsOneWidget);
    expect(find.text('还没有一起做过事'), findsOneWidget);
  });

  testWidgets('with animations off news simply is there', (tester) async {
    await open(tester, const HivePage(), still: true);
    ProviderScope.containerOf(tester.element(find.byType(HiveMap))).read(_more.notifier).tell();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('我看过了，这样改没问题。'), findsNWidgets(2), reason: 'in the list, and over the map');
    await run(tester, 4000);
    expect(find.text('我看过了，这样改没问题。'), findsOneWidget);
  });

  testWidgets('a cell opens what it is about, its room is one tap away', (tester) async {
    await open(tester, const HivePage());
    final semantics = tester.ensureSemantics();
    await tester.tap(find.bySemanticsLabel(RegExp('^Codex，书房电脑，补登录测试')));
    await run(tester, 600);
    expect(find.text('测出错重试'), findsOneWidget);
    expect(find.text('打开会话'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    await run(tester, 600);
    await tester.tap(find.text('发版检查'));
    await run(tester, 900);
    expect(find.byType(RoomPage), findsOneWidget);
    expect(find.text('正式密钥'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('a room says who waits for a permission', (tester) async {
    await open(tester, const RoomPage(room: 'r1'));
    final container = ProviderScope.containerOf(tester.element(find.byType(RoomPage)));
    expect(find.text('Claude 在等你允许一个操作'), findsNothing);
    for (var i = 0; i < 4; i++) {
      container.read(_more.notifier).tell();
    }
    await run(tester, 500);
    expect(find.text('Claude 在等你允许一个操作'), findsOneWidget);
    expect(find.text('去看看'), findsOneWidget);
  });

  testWidgets('the last hour can be looked at again, and plays on by itself', (tester) async {
    await open(tester, const HivePage());
    final bars = tester.getRect(find.text('最近 1 小时'));
    await tester.tapAt(Offset(110, bars.center.dy));
    await run(tester, 200);
    expect(find.textContaining('回到现在'), findsOneWidget);
    expect(find.text('发版检查'), findsNothing, reason: 'it was not there yet');
    await run(tester, 30000, step: 400);
    expect(find.text('最近 1 小时'), findsOneWidget);
    expect(find.text('发版检查'), findsOneWidget);
  });

  for (final (name, home) in [('hive', const HivePage() as Widget), ('room', const RoomPage(room: 'r1'))]) {
    testWidgets('$name: in English and at a large text size everything still fits', (tester) async {
      await open(tester, home, locale: const Locale('en'), scale: 1.6);
      await run(tester, 500);
      expect(tester.takeException(), isNull);
    });
  }
}

Future<void> run(WidgetTester tester, int milliseconds, {int step = 16}) async {
  for (var passed = 0; passed < milliseconds; passed += step) {
    await tester.pump(Duration(milliseconds: step));
  }
}
