// Whom the words are for: one key; tapped it opens to be tapped, held it is slid along.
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

  Future<void> pump(WidgetTester tester, {String? selected}) async {
    picked = [];
    usePhoneView(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: testTheme(Brightness.light),
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomLeft,
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: StatefulBuilder(
                builder: (context, setState) => HiveRecipientKey(
                  options: _options,
                  selected: selected,
                  onChanged: (id) => setState(() {
                    picked.add(id);
                    selected = id;
                  }),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('tapped, it opens and stays; a tap on one picks it and puts the strip away', (tester) async {
    await pump(tester);
    expect(find.bySemanticsLabel('Codex'), findsNothing);
    await tester.tap(find.byType(HiveRecipientKey));
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Codex'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('Codex'));
    await tester.pumpAndSettle();
    expect(picked, ['codex']);
    expect(find.bySemanticsLabel('Codex'), findsNothing, reason: 'the strip is gone');
  });

  testWidgets('held, the finger slides along and lifting it picks whoever is under it', (tester) async {
    await pump(tester);
    final key = tester.getCenter(find.byType(HiveRecipientKey));
    final finger = await tester.startGesture(key);
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump(const Duration(milliseconds: 400));
    final dsh = tester.getCenter(find.bySemanticsLabel('DSH'));
    await finger.moveTo(Offset(dsh.dx, key.dy - 40));
    await tester.pump(const Duration(milliseconds: 200));
    await finger.up();
    await tester.pumpAndSettle();
    expect(picked, ['dsh']);
    expect(find.bySemanticsLabel('DSH'), findsNothing);
  });

  testWidgets('a finger that wanders far off picks nobody; a tap beside the strip puts it away', (tester) async {
    await pump(tester, selected: 'claude');
    final key = tester.getCenter(find.byType(HiveRecipientKey));
    final finger = await tester.startGesture(key);
    await tester.pump(const Duration(milliseconds: 250));
    await finger.moveTo(Offset(key.dx + 60, key.dy - 400));
    await tester.pump(const Duration(milliseconds: 100));
    await finger.up();
    await tester.pumpAndSettle();
    expect(picked, isEmpty);

    await tester.tap(find.byType(HiveRecipientKey));
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(300, 200));
    await tester.pumpAndSettle();
    expect(picked, isEmpty);
    expect(find.bySemanticsLabel('Codex'), findsNothing);
  });
}
