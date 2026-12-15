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
}
