import 'dart:async';

import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/ui/chat/widgets/question_card.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/harness.dart';

class _Client extends DshClient {
  _Client() : super(DshConnection(Uri.parse('http://127.0.0.1:9')));

  final deadline = StreamController<Duration?>();
  int holds = 0;
  bool allow = true;

  @override
  Stream<Duration?> watchQuestionTimeout(String sessionId, String id) {
    expect((sessionId, id), ('s', 'deadline'));
    return deadline.stream;
  }

  @override
  Future<bool> holdQuestionTimeout(String sessionId, String id) async {
    expect((sessionId, id), ('s', 'deadline'));
    holds++;
    if (!allow) throw const DshRemoteException('denied', 'refused');
    return true;
  }
}

void main() {
  setUpAll(loadTestFonts);

  Future<_Client> show(WidgetTester tester) async {
    final client = _Client();
    addTearDown(client.close);
    addTearDown(() async {
      if (!client.deadline.isClosed) await client.deadline.close();
    });
    await tester.pumpWidget(
      testApp(
        Scaffold(
          body: QuestionCard(
            request: const UserQuestionRequest(
              eventId: 'e',
              sessionId: 's',
              timeoutId: 'deadline',
              questions: [UserQuestion(id: 'q', question: 'Proceed?')],
            ),
            onAnswer: (_, _) async => fail('only the Host may settle a deadline'),
            onReject: (_) async => fail('the Client does not reject locally'),
          ),
        ),
        overrides: [
          activeConnectionProvider.overrideWithValue(AsyncData(HostConnection(client: client, isLocal: true))),
        ],
      ),
    );
    client.deadline.add(const Duration(milliseconds: 2300));
    await tester.pump();
    expect(find.textContaining('3 秒后自动拒绝'), findsOneWidget);
    expect(client.holds, 0);
    return client;
  }

  testWidgets('a gesture holds the Host timer and keeps the answer open', (tester) async {
    final client = await show(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('2 秒后自动拒绝'), findsOneWidget);
    await tester.tap(find.textContaining('暂停倒计时'));
    await tester.pump();
    expect(client.holds, 1);
    expect(find.textContaining('自动拒绝'), findsNothing);
    expect(find.byType(QuestionCard), findsOneWidget);
  });

  testWidgets('a refused hold leaves the observed timer running until a peer holds it', (tester) async {
    final client = await show(tester);
    client.allow = false;
    await tester.tap(find.text('Proceed?'));
    await tester.pump();
    expect(client.holds, 1);
    expect(find.textContaining('自动拒绝'), findsOneWidget);
    client.deadline.add(null);
    await tester.pumpAndSettle();
    expect(find.textContaining('自动拒绝'), findsNothing);
  });

  testWidgets('normal stream completion retires an inactive deadline', (tester) async {
    final client = await show(tester);
    unawaited(client.deadline.close());
    await tester.pumpAndSettle();
    expect(find.textContaining('自动拒绝'), findsNothing);
    expect(client.holds, 0);
  });

  testWidgets('a lost stream preserves the observed deadline and a gesture can still hold it', (tester) async {
    final client = await show(tester);
    client.deadline.addError(const DshTransportException('lost'));
    unawaited(client.deadline.close());
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('2 秒后自动拒绝'), findsOneWidget);
    await tester.tap(find.text('Proceed?'));
    await tester.pumpAndSettle();
    expect(client.holds, 1);
    expect(find.textContaining('自动拒绝'), findsNothing);
  });

  testWidgets('zero remaining seconds never rejects locally and disposal releases the stream', (tester) async {
    final client = await show(tester);
    await tester.pump(const Duration(seconds: 4));
    expect(find.textContaining('0 秒后自动拒绝'), findsOneWidget);
    expect(client.holds, 0);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(client.deadline.hasListener, isFalse);
  });
}
