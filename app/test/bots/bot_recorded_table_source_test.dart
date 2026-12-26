import 'dart:convert';

import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/ui/bots/bot_recorded_view_card.dart';
import 'package:dsh_app/ui/bots/install_card.dart' show dsBotWebOpenerProvider;
import 'package:dsh_app/ui/chat/output_page.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../shell/golden_harness.dart' show goldenApp;

void main() {
  Future<void> pump(WidgetTester tester, Map<String, Object?> view) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);
    final item = DsBotItem.fromJson({'kind': 'closed', 'title': 'History', 'view': view});
    await tester.pumpWidget(
      goldenApp(
        brightness: Brightness.light,
        overrides: [dsBotWebOpenerProvider.overrideWithValue((_, _) => fail('Local reading must not open Web'))],
        home: Scaffold(body: BotRecordedViewCard(record: item.recordedView!)),
      ),
    );
  }

  Future<OutputPage> open(WidgetTester tester) async {
    final card = tester.element(find.byType(BotRecordedViewCard));
    expect(find.byType(OutputPage), findsNothing);
    await tester.tap(find.widgetWithText(OutlinedButton, card.l10n.botsFullText));
    await tester.pumpAndSettle();
    final page = tester.widget<OutputPage>(find.byType(OutputPage));
    expect(page.ansi, isFalse);
    return page;
  }

  testWidgets('offline details keep the full static value and scalar types', (tester) async {
    final long = List.filled(81, '界').join();
    final header = List.filled(41, 'L').join();
    final rows = [
      [long, 0.001],
      [9007199254740993, true],
      [null, ''],
    ];
    await pump(tester, {
      'type': 'table',
      'columns': [
        {'key': 'x', 'label': header},
        {'key': 'y', 'label': 'Value'},
      ],
      'rows': rows,
    });
    final page = await open(tester);
    expect(jsonDecode(page.text), {
      'columns': [header, 'Value'],
      'rows': rows,
    });
    expect(find.textContaining(long, findRichText: true), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('legacy plain caption and empty-table headers can be read locally', (tester) async {
    const label = 'A historical header even with no rows';
    const caption = 'Saved caption';
    await pump(tester, {
      'type': 'table',
      'columns': [
        {'key': 'x', 'label': label},
      ],
      'rows': [],
      'caption': caption,
    });
    final page = await open(tester);
    expect(jsonDecode(page.text), {
      'columns': [label],
      'rows': [],
      'caption': caption,
    });
    expect(find.textContaining(caption, findRichText: true), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a structured caption still uses the unsupported-card fallback', (tester) async {
    await pump(tester, {
      'type': 'table',
      'columns': [
        {'key': 'x', 'label': 'X'},
      ],
      'rows': [
        ['Value'],
      ],
      'caption': {'type': 'submit', 'label': 'Never execute'},
    });
    expect(find.byType(OutlinedButton), findsNothing);
    expect(find.byType(TextButton), findsOneWidget);
    expect(find.text('Never execute'), findsNothing);
  });
}
