// SPDX-License-Identifier: MIT
// Synthetic, user-visible decision explanations only; no Host or tool is invoked.
import 'package:dsh_app/companion/companion_agent.dart';
import 'package:dsh_app/state/chat_state.dart';
import 'package:dsh_app/ui/bots/room_chat_page.dart';
import 'package:dsh_app/ui/chat/chat_screen.dart';
import 'package:dsh_app/ui/chat/widgets/approval_card.dart';
import 'package:dsh_app/ui/companion/companion_hive_approval_card.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/harness.dart';

const tail = '最后一行：这是合成的说明。';
final reason = [...List.generate(22, (i) => '范围 $i：示例设置，不会执行任何操作。'), tail].join('\n');

Future<void> readTail(WidgetTester t, String full) async {
  final text = find.text(full);
  expect(text, findsOneWidget);
  final p = t.renderObject<RenderParagraph>(text);
  // Looking for the string or semantics label alone would pass with the old ellipsis.
  final boxes = p.getBoxesForSelection(TextSelection(baseOffset: full.indexOf(tail), extentOffset: full.length));
  expect(boxes, isNotEmpty, reason: 'the final clause must have actual painted glyphs, not just a string');
  final scrollable = Scrollable.of(t.element(text));
  final inner = scrollable.position;
  final viewport = t.getRect(find.byWidget(scrollable.widget));
  expect(inner.maxScrollExtent, greaterThan(0));
  final last = boxes.last.toRect().center;
  final touch = viewport.center;
  for (var n = 0; n < 28 && inner.extentAfter > 0.1; n++) {
    await t.dragFrom(touch, Offset(0, -viewport.height * .75));
    await t.pump(const Duration(milliseconds: 120));
  }
  await t.pump(const Duration(milliseconds: 300));
  expect(inner.extentAfter, lessThan(1));
  expect(viewport.contains(p.localToGlobal(last)), isTrue, reason: 'dragging must bring the final clause into view');
}

void main() {
  setUpAll(loadTestFonts);

  testWidgets('a real ChatScreen can read the localized final clause before making one decision', (t) async {
    usePhoneView(t);
    const id = 'review-demo';
    final request = ApprovalRequest(
      eventId: id,
      sessionId: 's1',
      toolName: 'sample',
      reason: 'fallback not selected',
      displayReason: {'zh-CN': reason},
    );
    final h = ChatHarness(
      session: 's1',
      states: {
        's1': ChatState(loading: false, approvals: [request]),
      },
    );
    await t.pumpWidget(testApp(const ChatScreen(), overrides: h.overrides));
    await pumpFrames(t, 7);
    expect(find.byType(ApprovalCard), findsOneWidget);
    expect(find.text('fallback not selected'), findsNothing);
    await readTail(t, reason);
    expect(h.controllers['s1']!.responses, isEmpty);
    final reject = find.descendant(of: find.byType(ApprovalCard), matching: find.text('拒绝'));
    await t.ensureVisible(reject);
    await t.tap(reject);
    await pumpFrames(t, 3);
    expect(h.controllers['s1']!.responses.map((e) => (e.$1.eventId, e.$2)), [(id, ApprovalDecision.reject)]);
    expect(t.takeException(), isNull);
  });

  testWidgets('assistive scrolling exposes the last clause; a new request starts at its own first line', (t) async {
    // testWidgets owns the semantics handle for the duration of this test.
    final answers = <ApprovalDecision>[];
    Future<void> show(String current, String id) async {
      await t.pumpWidget(
        testApp(
          Scaffold(
            body: ApprovalCard(
              request: ApprovalRequest(eventId: id, sessionId: 's', toolName: 'sample', reason: current),
              onRespond: (_, decision) async => answers.add(decision),
            ),
          ),
        ),
      );
      await pumpFrames(t, 4);
    }

    await show(reason, 'A');
    final accessibilityScroll = find.semantics.scrollable(axis: Axis.vertical);
    expect(accessibilityScroll, findsOne);
    final position = Scrollable.of(t.element(find.text(reason))).position;
    // Flutter names the action after the content movement: up reveals later lines.
    t.semantics.scrollUp(scrollable: accessibilityScroll);
    await pumpFrames(t, 5);
    expect(position.pixels, greaterThan(0));
    await show(reason, 'B');
    expect(
      Scrollable.of(t.element(find.text(reason))).position.pixels,
      0,
      reason: 'separate requests can have identical display text',
    );
    t.semantics.scrollUp(scrollable: accessibilityScroll);
    await pumpFrames(t, 5);
    final replacement = '新请求的第一行。\n$reason';
    await show(replacement, 'B');
    expect(find.text(reason), findsNothing);
    expect(Scrollable.of(t.element(find.text(replacement))).position.pixels, 0);
    expect(answers, isEmpty);
  });

  testWidgets('a short reason fits without consuming a gesture or altering existing buttons', (t) async {
    const short = '简短的示例说明。';
    final answers = <ApprovalDecision>[];
    await t.pumpWidget(
      testApp(
        Scaffold(
          body: ApprovalCard(
            request: const ApprovalRequest(eventId: 'A', sessionId: 's', toolName: 'sample', reason: short),
            onRespond: (_, decision) async => answers.add(decision),
          ),
        ),
      ),
    );
    final p = t.renderObject<RenderParagraph>(find.text(short));
    expect(p.getBoxesForSelection(const TextSelection(baseOffset: 0, extentOffset: 4)), isNotEmpty);
    await t.tap(find.text(short));
    await t.pump();
    expect(answers, isEmpty);
    expect(find.text('允许本次'), findsOneWidget);
    expect(find.text('拒绝'), findsOneWidget);
  });

  for (final kind in ['group', 'companion']) {
    testWidgets('$kind: read long public summary on a narrow large-type phone without a decision', (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(360, 780);
      addTearDown(t.view.reset);
      final answers = <Object>[];
      final card = kind == 'group'
          ? GroupApprovalCard(
              approval: DsBotApproval(id: 'G', sessionId: 's', botId: 'sample', reason: reason),
              bot: null,
              onAnswer: (allow) async => answers.add(allow),
            )
          : CompanionHiveApprovalCard(
              request: CompanionHiveApprovalRequest(
                id: 'C',
                toolName: 'sample',
                reason: CompanionHiveApprovalReason.unsolicitedTurn,
                summary: reason,
                args: const {},
                createdAt: DateTime(2026),
              ),
              onDecide: (_, decision) => answers.add(decision),
            );
      await t.pumpWidget(
        testApp(
          Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(1.7)),
              child: Scaffold(body: card),
            ),
          ),
        ),
      );
      await pumpFrames(t, 4);
      await readTail(t, reason);
      expect(answers, isEmpty);
      expect(t.takeException(), isNull);
    }, variant: TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));
  }
}
