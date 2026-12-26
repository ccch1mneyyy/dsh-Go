import 'package:dsh_app/ui/bots/bot_chat_kit.dart';
import 'package:dsh_app/ui/bots/bot_recorded_view_card.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../shell/golden_harness.dart' show goldenApp;

void main() {
  testWidgets('a native history table draws its data and has no answer or dismiss action', (tester) async {
    final card = DsBotItem.fromJson({
      'kind': 'view',
      'title': 'Report',
      'callId': 'c',
      'view': {
        'type': 'stack',
        'children': [
          {'type': 'text', 'text': 'Run summary'},
          {
            'type': 'table',
            'columns': [
              {'key': 'status', 'label': 'State'},
            ],
            'rows': [
              ['Passed'],
            ],
          },
        ],
      },
    });
    await tester.pumpWidget(
      goldenApp(
        brightness: Brightness.light,
        home: Scaffold(body: BotRecordedViewCard(record: card.recordedView!)),
      ),
    );
    expect(find.text('Report'), findsOneWidget);
    expect(find.text('Run summary'), findsOneWidget);
    expect(find.text('State'), findsWidgets);
    expect(find.text('Passed'), findsWidgets);
    expect(find.byType(BotViewCard), findsNothing);
    expect(find.byType(FilledButton), findsNothing);
  });
  testWidgets('a closed interactive blueprint cannot submit again; a pending stub is not drawn twice', (tester) async {
    final raw = {
      'kind': 'closed',
      'title': 'Old form',
      'callId': 'c',
      'view': {'type': 'submit', 'id': 'do-not-send', 'label': 'Send'},
    };
    final closed = DsBotItem.fromJson(raw);
    final pending = DsBotItem.fromJson({...raw, 'kind': 'view', 'pending': true});
    expect(transcriptRows([pending]), isEmpty);
    expect(transcriptRows([closed]).whereType<BotItemRow>(), hasLength(1));
    await tester.pumpWidget(
      goldenApp(
        brightness: Brightness.light,
        home: Scaffold(body: BotRecordedViewCard(record: closed.recordedView!)),
      ),
    );
    expect(find.text('Old form'), findsOneWidget);
    expect(find.text('Send'), findsNothing);
    expect(find.byType(BotViewCard), findsNothing);
    expect(find.byType(TextButton), findsOneWidget); // web link, not a tool action
  });

  Future<void> pumpTable(WidgetTester tester, Map<String, Object?> table) async {
    final item = DsBotItem.fromJson({'kind': 'closed', 'title': 'Report', 'view': table});
    await tester.pumpWidget(
      goldenApp(
        brightness: Brightness.light,
        home: Scaffold(body: BotRecordedViewCard(record: item.recordedView!)),
      ),
    );
  }

  testWidgets('numeric historical cells preserve their Dart values instead of rounding', (tester) async {
    await pumpTable(tester, {
      'type': 'table',
      'columns': ['Small', 'Large', 'Flag'],
      'rows': [
        [0.001, 9007199254740993, true],
      ],
    });
    expect(find.text('0.001'), findsWidgets);
    expect(find.text('9007199254740993'), findsWidgets);
    expect(find.text('true'), findsWidgets);
    expect(find.byType(TextButton), findsNothing);
  });

  final labelAtLimit = List.filled(40, 'L').join();
  final cellAtLimit = List.filled(80, 'C').join();
  testWidgets('exact native text boundaries still render without a web fallback', (tester) async {
    await pumpTable(tester, {
      'type': 'table',
      'columns': [labelAtLimit],
      'rows': [
        [cellAtLimit],
      ],
      'caption': '',
    });
    expect(find.text(labelAtLimit), findsWidgets);
    expect(find.text(cellAtLimit), findsWidgets);
    expect(find.byType(TextButton), findsNothing);
  });

  for (final testCase in [
    (name: 'long cell', label: 'Value', value: '${cellAtLimit}X', caption: ''),
    (name: 'long label', label: '${labelAtLimit}X', value: 'Value', caption: ''),
    (name: 'caption', label: 'Value', value: 'Data', caption: 'Important context'),
  ]) {
    testWidgets('a ${testCase.name} uses the existing web fallback rather than losing data', (tester) async {
      await pumpTable(tester, {
        'type': 'table',
        'columns': [testCase.label],
        'rows': [
          [testCase.value],
        ],
        'caption': testCase.caption,
      });
      expect(find.text('Report'), findsOneWidget);
      expect(find.byType(TextButton), findsOneWidget);
      expect(find.byType(BotViewCard), findsNothing);
      expect(find.text('$cellAtLimit…'), findsNothing);
      expect(find.text('$labelAtLimit…'), findsNothing);
    });
  }

  testWidgets('empty tables retain the current noninteractive empty state', (tester) async {
    await pumpTable(tester, {
      'type': 'table',
      'columns': ['Value'],
      'rows': [],
    });
    expect(find.text('Report'), findsOneWidget);
    expect(find.byType(TextButton), findsNothing);
    expect(find.byType(BotViewCard), findsNothing);
  });
}
