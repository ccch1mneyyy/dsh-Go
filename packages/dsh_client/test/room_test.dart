// The App's reading of a room against the Host's (runtime/tests/room-conformance.test.mjs).
import 'dart:convert';
import 'dart:io';

import 'package:dsh_client/dsh_client.dart';
import 'package:test/test.dart';

void main() {
  final recordings = (jsonDecode(File('test/fixtures/room_conformance.json').readAsStringSync()) as List)
      .cast<Map<String, dynamic>>();

  for (final (i, recording) in recordings.indexed) {
    test('recording $i looks the same here', () {
      final log = RoomLog();
      for (final json in recording['records'] as List) {
        final record = RoomRecord.fromJson(json)!;
        expect(log.know(record), isTrue);
        expect(log.know(record), isFalse);
      }
      final view = log.view();
      expect((view.title, view.paused), (recording['title'], recording['paused']));
      expect([for (final record in view.records) record.id], recording['order']);
      expect([
        for (final seat in view.seats.values)
          {'id': seat.id, 'agent': seat.agent, 'node': seat.node, 'label': seat.label},
      ], recording['seats']);
      expect([
        for (final task in view.tasks.values)
          {
            'id': task.id,
            'title': task.title,
            'details': task.details,
            'steps': task.steps,
            'needs': task.needs,
            'by': task.by,
            'state': task.state.name,
            'who': task.who,
            'step': task.step,
            'result': task.result,
            'question': task.question,
            'options': task.options,
            'answer': task.answer,
            'why': task.why,
            'since': task.since,
            'rev': task.rev,
            'time': task.time,
            'others': [
              for (final other in task.others) {'who': other.who, 'result': other.result},
            ],
          },
      ], recording['board']);
    });
  }

  test('a room can be seen as it was', () {
    final log = RoomLog();
    for (final json in recordings.first['records'] as List) {
      log.know(RoomRecord.fromJson(json)!);
    }
    final early = log.view(until: 5000);
    expect(early.records.every((record) => record.time <= 5000), isTrue);
    expect(early.records.length, lessThan(log.view().records.length));
    expect(identical(log.view(), log.view()), isTrue);
  });

  test('seat initial mode and seatMode records follow last-writer-wins in causal order', () {
    final records = [
      {
        'id': '1.pc.a',
        'at': [1, 'pc'],
        'time': 1000,
        'by': 'you',
        'open': {'title': 'fix', 'cwd': '/w'},
      },
      {
        'id': '2.pc.a',
        'at': [2, 'pc'],
        'time': 2000,
        'by': 'you',
        'seat': {'id': 'claude', 'agent': 'claude', 'node': 'pc', 'label': 'Claude', 'mode': 'acceptEdits'},
      },
      {
        'id': '3.pc.a',
        'at': [3, 'pc'],
        'time': 3000,
        'by': 'you',
        'seat': {'id': 'codex', 'agent': 'codex', 'node': 'pc', 'label': 'Codex'},
      },
      {
        'id': '4.pc.a',
        'at': [4, 'pc'],
        'time': 4000,
        'by': 'you',
        'seatMode': {'seat': 'claude', 'mode': 'bypassPermissions'},
      },
      {
        'id': '4.pc.z',
        'at': [4, 'pc'],
        'time': 4001,
        'by': 'you',
        'seatMode': {'seat': 'claude', 'mode': 'plan'},
      },
      {
        'id': '5.pc.a',
        'at': [5, 'pc'],
        'time': 5000,
        'by': 'you',
        'seatMode': {'seat': 'codex', 'mode': 'full-access'},
      },
      {
        'id': '6.pc.a',
        'at': [6, 'pc'],
        'time': 6000,
        'by': 'you',
        'seatMode': {'seat': 'ghost', 'mode': 'bypassPermissions'},
      },
    ];

    // Feed records in reverse order to verify CRDT order-independence.
    final log = RoomLog();
    for (final raw in records.reversed) {
      log.know(RoomRecord.fromJson(raw)!);
    }

    final view = log.view();
    expect(view.seats['claude']?.mode, 'plan', reason: 'same clock tie breaks by id (4.pc.z > 4.pc.a)');
    expect(view.seats['codex']?.mode, 'full-access');
    expect(view.seats.containsKey('ghost'), isFalse);

    // Time-travel before seatMode records sees initial seat mode.
    final early = log.view(until: 3500);
    expect((early.seats['claude']?.mode, early.seats['codex']?.mode), ('acceptEdits', null));
  });
}
