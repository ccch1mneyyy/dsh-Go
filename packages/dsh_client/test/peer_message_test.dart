// Words as lib/agents/peers.js delivers them. dart test test/peer_message_test.dart
import 'package:dsh_client/dsh_client.dart';
import 'package:test/test.dart';

void main() {
  List<List<Object?>> read(String text, {String id = 'peer-1-x'}) => [
    for (final m in PeerMessage.of(id, text)) [m.kind.name, m.label, m.address, m.ask, m.text],
  ];

  test('an ask, without how to answer it', () {
    expect(
      read(
        'a2 from Codex (codex/01a2), another agent working for the same person:\n\nwhich branch?\n\nthe new one?\n\n'
        'What you say last in this turn goes back as the answer. If something is unclear, ask back with send(to: "codex/01a2").',
      ),
      [
        ['ask', 'Codex', 'codex/01a2', 'a2', 'which branch?\n\nthe new one?'],
      ],
    );
  });

  test('answers, silence and notes come apart', () {
    expect(
      read(
        'A note from DSH (dsh/s1):\nthe API changed\n\nClaude Agent (claude/9) answered a3:\n\nTwo problems.\n\n'
        'Codex (codex/1) ended its turn without answering a4.\n\nCodex (codex/2) could not answer a5: out of credit\n\nStill open: a6 (Codex (codex/3)).',
      ),
      [
        ['note', 'DSH', 'dsh/s1', null, 'the API changed'],
        ['answer', 'Claude Agent', 'claude/9', 'a3', 'Two problems.'],
        ['noAnswer', 'Codex', 'codex/1', 'a4', ''],
        ['noAnswer', 'Codex', 'codex/2', 'a5', 'out of credit'],
      ],
    );
  });

  test('an answer that came cut says how long all of it is', () {
    final message = PeerMessage.parse(
      'Codex (codex/1) answered a1:\n\nTwo problems.\nFirst…\n\n… (cut; read(from: "a1") gives all 18000 characters)\n\nStill open: a6 (Codex (codex/3)).',
    ).single;
    expect((message.text, message.length), ('Two problems.\nFirst…', 18000));
  });

  test('the headline is the first line, without its marks', () {
    String headline(String text) =>
        PeerMessage(kind: PeerMessageKind.note, label: '', address: '', text: text).headline;
    expect(headline('\n## Two problems in `submit()`\n\n1. …'), 'Two problems in submit()');
    expect(headline('**锁好了**，出错也会解开。\n细节如下'), '锁好了，出错也会解开。');
    expect(headline('3 of 5 pass'), '3 of 5 pass');
  });

  ToolChatItem tool(String name, String args, [String? result]) => ToolChatItem(
    callId: args,
    name: name,
    arguments: args,
    status: result == null ? ToolStatus.running : ToolStatus.succeeded,
    resultParts: [if (result != null) TextPart(result)],
  );

  List<List<Object?>> talk(List<PeerLine> lines) => [
    for (final (:mine, :message) in lines)
      [if (mine) 'mine', message.kind.name, message.address, message.ask, message.text],
  ];

  test('a run of calls reads as one talk, and tells who has yet to answer', () {
    final tools = [
      tool(
        'peers_send',
        '{"to":"codex","message":"review it"}',
        'a1 is with Codex (codex/1). Call wait if you need it now.',
      ),
      tool('peers_send', '{"to":"dsh","message":"check the timeout"}', 'a2 is with DSH (dsh/s1).'),
      tool(
        'peers_wait',
        '{}',
        'While you wait, you are asked:\n\na3 from Codex (codex/1), another agent working for the same person:\n\n'
            'which branch?\n\nAnswer with send(reply_to: "a3") before you go on.',
      ),
      tool('peers_send', '{"reply_to":"a3","message":"main"}', 'a3 is answered, back to Codex (codex/1).'),
      tool('peers_wait', '{"a":1}', 'DSH (dsh/s1) answered a2:\n\n15 seconds.'),
      tool('peers_wait', '{"a":2}'),
    ];
    final lines = peerTalkOf(tools);
    expect(talk(lines), [
      ['mine', 'ask', 'codex/1', 'a1', 'review it'],
      ['mine', 'ask', 'dsh/s1', 'a2', 'check the timeout'],
      ['ask', 'codex/1', 'a3', 'which branch?'],
      ['mine', 'answer', 'codex/1', 'a3', 'main'],
      ['answer', 'dsh/s1', 'a2', '15 seconds.'],
    ]);
    expect(peersAwaited(lines), {'codex/1'});
  });

  test('an ask handed over again is one line; notes are each their own', () {
    const ask = 'a3 from Codex (codex/1), another agent working for the same person:\n\nwhich branch?';
    final lines = peerTalkOf([
      tool('peers_wait', '1', ask),
      tool('peers_wait', '2', '$ask\n\nA note from DSH (dsh/s1):\none'),
      tool('peers_wait', '3', 'A note from DSH (dsh/s1):\ntwo'),
    ]);
    expect([for (final line in lines) line.message.text], ['which branch?', 'one', 'two']);
  });

  test('an answer names whom it went to, also when the ask came before this turn', () {
    final line = peerTalkOf([
      tool('peers_send', '{"reply_to":"a3","message":"main"}', 'a3 is answered, back to Codex (codex/1).'),
    ]).single;
    expect((line.message.kind, line.message.address, line.message.label), (PeerMessageKind.answer, 'codex/1', 'Codex'));
  });

  test('the tools are known by their own name, also when an ACP agent only gives a title', () {
    ToolChatItem call(String name, {String? title}) {
      final transcript = AgentTranscript()
        ..apply([
          {'type': 'turn.start', 'turn': 1, 'time': 1},
          {
            'type': 'tool.call',
            'callId': 'c',
            'seq': 1,
            'turn': 1,
            'name': name,
            'argsJson': '{"to":"codex","message":"hi"}',
            'time': 2,
            if (title != null) 'presentation': {'card': 'generic', 'title': title},
          },
        ]);
      return transcript.items.whereType<ToolChatItem>().single;
    }

    expect(call('mcp__peers__send').name, 'peers_send');
    expect(call('other', title: 'mcp__peers__work').name, 'peers_work');
    expect(call('other', title: 'list_agents').name, isNot(startsWith('peers')));
  });

  test("a person's own words are left alone", () {
    expect(read('a2 from Codex (codex/1), another agent working for the same person:\n\nhi', id: '8f1'), isEmpty);
  });
}
