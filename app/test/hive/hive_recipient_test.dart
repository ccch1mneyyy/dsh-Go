// Whom the words are for, on the dial: the key, held, opens a quarter circle out of the
// corner to slide along; a plain tap on the key stays the key's own.
import 'dart:math' as math;

import 'package:dsh_app/ui/hive/hive_recipient.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

import '../chat/support/harness.dart';

const _options = <HiveRecipient>[
  (id: null, agent: '', name: '大家'),
  (id: 'claude', agent: 'claude', name: 'Claude'),
  (id: 'codex', agent: 'codex', name: 'Codex'),
  (id: 'dsh', agent: 'dsh', name: 'DSH'),
];

void main() {
  setUpAll(loadTestFonts);

  late List<String?> picked;
  late int taps;

  Future<void> pump(WidgetTester tester, {String? selected}) async {
    picked = [];
    taps = 0;
    usePhoneView(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: testTheme(Brightness.light),
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: Scaffold(
          body: SafeArea(
            child: Align(
              alignment: Alignment.topRight,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: StatefulBuilder(
                  builder: (context, setState) => HiveDial(
                    options: _options,
                    selected: selected,
                    onTap: () => taps++,
                    onChanged: (id) => setState(() {
                      picked.add(id);
                      selected = id;
                    }),
                    child: const SizedBox(width: 60, height: 44, child: ColoredBox(color: Colors.black12)),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('a plain tap is the key\'s own and opens no dial', (tester) async {
    await pump(tester);
    await tester.tap(find.byType(HiveDial));
    await tester.pumpAndSettle();
    expect(taps, 1);
    expect(find.bySemanticsLabel('Codex'), findsNothing);
  });

  testWidgets('held, the finger slides along the quarter circle and lifting it picks whoever is under it', (
    tester,
  ) async {
    await pump(tester);
    final key = tester.getCenter(find.byType(HiveDial));
    final finger = await tester.startGesture(key);
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump(const Duration(milliseconds: 500));
    expect(taps, 0);
    // Everybody lies to the left of the key, the last one under it.
    final everybody = tester.getCenter(find.bySemanticsLabel('大家')),
        last = tester.getCenter(find.bySemanticsLabel('DSH'));
    expect(everybody.dx, lessThan(key.dx - 60));
    expect((everybody.dy - key.dy).abs(), lessThan(40));
    expect(last.dy, greaterThan(key.dy + 60));
    expect((last.dx - key.dx).abs(), lessThan(40));
    // Every one is as far from the key as the others: a circle.
    final far = [for (final option in _options) (tester.getCenter(find.bySemanticsLabel(option.name)) - key).distance];
    expect(far.reduce(math.max) - far.reduce(math.min), lessThan(2));

    await finger.moveTo(tester.getCenter(find.bySemanticsLabel('Codex')));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Codex'), findsOneWidget, reason: 'named inside the curve');
    await finger.up();
    await tester.pumpAndSettle();
    expect(picked, ['codex']);
    expect(find.bySemanticsLabel('Codex'), findsNothing, reason: 'the dial is gone');
  });

  testWidgets('held and let go without sliding it stays open to be tapped; off the dial nobody is picked', (
    tester,
  ) async {
    await pump(tester, selected: 'claude');
    final key = tester.getCenter(find.byType(HiveDial));
    var finger = await tester.startGesture(key);
    await tester.pump(const Duration(milliseconds: 250));
    await finger.up();
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('DSH'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('DSH'));
    await tester.pumpAndSettle();
    expect(picked, ['dsh']);

    finger = await tester.startGesture(key);
    await tester.pump(const Duration(milliseconds: 250));
    await finger.moveTo(const Offset(40, 700));
    await tester.pump(const Duration(milliseconds: 100));
    await finger.up();
    await tester.pumpAndSettle();
    expect(picked, ['dsh'], reason: 'far off the dial');
    expect(find.bySemanticsLabel('Codex'), findsNothing);
  });
}
