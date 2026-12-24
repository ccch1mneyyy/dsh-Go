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
}
