import 'package:dsh_client/dsh_client.dart';
import 'package:test/test.dart';

import 'support/fixtures.dart';

// CREMATOR 0.2.6 dist/rebuild-events.js: copies are appended at new seqs
// and new message IDs; call IDs and original prompt sources can repeat.
void main() {
  final origin = loadJsonl('follow_tool_pruned.jsonl').first as Map;
  final records = (origin['records'] as List).cast<Map>();
  final original = [for (final record in records) Map<String, Object?>.from(record['event'] as Map)];
  // Add one synthetic text part to the captured tool-call message so all
  // three kinds of visible row have an independently observable duplicate.
  final assistantData = original.singleWhere((e) => e['type'] == 'assistant/message')['data'] as Map;
  final assistantMessage = assistantData['message'] as Map;
  assistantMessage['content'] = [
    {'type': 'text', 'text': 'I will read the file.'},
    ...assistantMessage['content'] as List,
  ];
  final last = origin['cursor'] as int;
  final copyTypes = {'user/message', 'assistant/message', 'tool/call', 'tool/result'};

  Map<String, Object?> copy(Map<String, Object?> event, int seq, {Object? marked = true}) {
    final data = Map<String, Object?>.from(event['data'] as Map);
    if (event['type'] == 'user/message') {
      data['id'] = 'copy-$seq';
      data['source'] = {...Map<String, Object?>.from(data['source'] as Map), 'crematorCopy': marked};
    } else {
      data['crematorCopy'] = marked;
      if (data['message'] is Map) {
        data['message'] = {...Map<String, Object?>.from(data['message'] as Map), 'id': 'copy-$seq'};
      }
    }
    return {
      ...event,
      'seq': seq,
      'surfaceOp': {'op': 'append'},
      'data': data,
    };
  }

  List<Map<String, Object?>> copies({Object? marked = true}) {
    var seq = last;
    return [
      for (final event in original)
        if (copyTypes.contains(event['type'])) copy(event, ++seq, marked: marked),
    ];
  }

  SessionSnapshotEvent snapshot(List<Map<String, Object?>> events, {bool resync = false}) =>
      SessionSnapshotEvent.fromJson('copy-fixture', {
        ...origin,
        'cursor': events.last['seq'],
        'records': [
          for (final event in events) {'event': event},
        ],
      }, isResync: resync);

  test('model-only history copies retain raw events but cannot add another human, assistant or tool row', () {
    final base = snapshot(original);
    final transcript = ChatTranscript()..apply(base);
    final items = transcript.items;
    final turns = transcript.turns;
    final appended = copies();
    expect(appended.map((event) => event['type']).toSet(), copyTypes);

    for (final event in appended) {
      final parsed = SessionLogEvent.fromJson(event);
      expect(parsed.type, event['type']);
      expect(parsed.data, event['data']);
      transcript.apply(parsed);
    }
    expect(transcript.items, same(items));
    expect(transcript.cursor, appended.last['seq']);
    expect(transcript.events.map((event) => event.seq), [...original, ...appended].map((event) => event['seq']));
    expect(transcript.turns.expand((turn) => turn.spans).length, turns.expand((turn) => turn.spans).length);

    for (final t in [
      ChatTranscript()..apply(snapshot([...original, ...appended])),
      transcript..apply(snapshot([...original, ...appended], resync: true)),
    ]) {
      expect(t.items.map((item) => item.key), items.map((item) => item.key));
      expect(
        t.items.whereType<ToolChatItem>().map((item) => item.resultText),
        items.whereType<ToolChatItem>().map((item) => item.resultText),
      );
    }
  });

  test('opting to see injected context does not expose rebuild copies', () {
    final transcript = ChatTranscript(showSyntheticUserMessages: true)..apply(snapshot(original));
    final items = transcript.items;
    for (final event in copies()) {
      transcript.apply(SessionLogEvent.fromJson(event));
    }
    expect(transcript.items, same(items));
  });

  test('a model-only copy cannot settle the real live attempt with the same turn and step', () {
    final transcript = ChatTranscript()..apply(snapshot(original));
    final event = original.singleWhere((event) => event['type'] == 'assistant/message');
    final data = event['data'] as Map;
    transcript.apply(
      AssistantStreamStarted('live', 1, turn: data['turn'] as int, step: data['step'] as int, startedAfterSeq: last),
    );
    transcript.apply(
      AssistantChunkEvent(
        'live',
        2,
        index: 0,
        time: DateTime(2026),
        chunk: const TextDeltaChunk(0, 'real live answer'),
      ),
    );
    expect(transcript.items.whereType<AssistantChatItem>().where((i) => i.streaming).single.text, 'real live answer');
    transcript.apply(SessionLogEvent.fromJson(copy(event, last + 1)));
    expect(transcript.items.whereType<AssistantChatItem>().where((i) => i.streaming).single.text, 'real live answer');
    transcript.apply(SessionLogEvent.fromJson({...event, 'seq': last + 2}));
    expect(transcript.items.whereType<AssistantChatItem>().where((i) => i.streaming), isEmpty);
  });

  test('ordinary repeated content and non-boolean metadata stay ordinary events', () {
    for (final marker in [false, 'true', 1]) {
      final appended = copies(marked: marker);
      expect(appended.map(SessionLogEvent.fromJson), everyElement(isNot(isA<UnknownEvent>())));
      final transcript = ChatTranscript()..apply(snapshot([...original, ...appended]));
      expect(
        transcript.items.whereType<AssistantChatItem>().length,
        greaterThan((ChatTranscript()..apply(snapshot(original))).items.whereType<AssistantChatItem>().length),
      );
    }
    // No unrelated event may be hidden just because a plugin adds similarly named metadata.
    final event = SessionLogEvent.fromJson({
      'type': 'turn/end',
      'seq': 100,
      'data': {
        'turn': 1,
        'reason': {'kind': 'completed'},
        'crematorCopy': true,
      },
    });
    expect(event, isA<TurnEndedEvent>());
  });
}
