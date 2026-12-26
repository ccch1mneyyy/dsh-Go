import 'package:dsh_app/state/hive_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/ui/hive/room_entries.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_test/flutter_test.dart';

RoomRecord r(String room, int clock, String node, int time, Map<String, Object?> body) => RoomRecord.fromJson({
  'id': '$clock.$node.$room',
  'at': [clock, node],
  'time': time,
  ...body,
})!;

RoomLog logOf(Iterable<RoomRecord> records) {
  final log = RoomLog();
  records.forEach(log.know);
  return log;
}

HiveSource source(String node, Map<String, RoomLog> rooms) => HiveSource(
  host: node == 'phone' ? HostRef.local : HostRef.ssh(node),
  name: node,
  phone: node == 'phone',
  view: HiveHostView(
    id: node,
    name: node,
    agents: [(id: node, label: node)],
    sessions: const [],
    talk: const [],
    rooms: rooms,
  ),
);

List<RoomRecord> opening(String room) => [
  r(room, 1, 'pc', 1000, {
    'by': 'you',
    'open': {'title': room},
  }),
  r(room, 2, 'pc', 2000, {
    'by': 'you',
    'seat': {'id': 'pc', 'agent': 'pc', 'node': 'pc', 'label': 'PC'},
  }),
  r(room, 3, 'pc', 2000, {
    'by': 'you',
    'seat': {'id': 'phone', 'agent': 'phone', 'node': 'phone', 'label': 'Phone'},
  }),
];

List<HiveSource> skewedRooms() {
  final a = [
    ...opening('a'),
    r('a', 4, 'pc', 5000, {
      'by': 'pc',
      'say': 'Question',
      'kind': 'ask',
      'ask': 'q',
      'to': ['phone'],
    }),
    r('a', 5, 'phone', 4000, {
      'by': 'phone',
      'say': 'Reply',
      'kind': 'answer',
      'ask': 'q',
      'to': ['pc'],
    }),
  ];
  final b = [
    ...opening('b'),
    r('b', 4, 'pc', 4500, {'by': 'you', 'say': 'Other room'}),
  ];
  // Each source holds only some of room a, in varying arrival orders. Their
  // equal seat records must not become extra messages.
  return [
    source('pc', {
      'a': logOf([...a.take(4).toList().reversed]),
      'b': logOf(b),
    }),
    source('phone', {
      'a': logOf([a.last, a[2]]),
    }),
  ];
}

void main() {
  test('skewed clocks cannot reorder a room or break its quote, including an independent room in between', () {
    final sources = skewedRooms();
    for (final order in [sources, sources.reversed.toList()]) {
      final model = HiveModel.of(order);
      expect(model.events.map((e) => e.text), ['Other room', 'Question', 'Reply']);
      expect(model.events.map((e) => e.time), [4500, 5000, 4000], reason: 'Raw timestamps must not be overwritten.');
      final room = model.room('a')!;
      expect(room.last, 4000, reason: 'Activity uses the raw timestamp of the canonical tail.');
      expect(room.view.lastTimelineTime, 5000, reason: 'Room ordering keeps the coherent display key.');
      expect(model.rooms.map((room) => room.id), ['a', 'b']);
      final talk = roomEntries(room, model.events).whereType<RoomSaid>().toList();
      expect(talk.map((e) => e.event.text), ['Question', 'Reply']);
      expect(talk.last.quote?.id, talk.first.event.id);
    }
  });

  test('activity follows the shown canonical tail, not arrivals or old high timestamps', () {
    final tail = r('a', 5, 'phone', 4000, {'by': 'phone', 'say': 'Reply'});
    final log = logOf([
      ...opening('a'),
      r('a', 4, 'pc', 5000, {'by': 'pc', 'say': 'Question'}),
      tail,
    ]);
    final input = [
      source('pc', {'a': log, 'empty': RoomLog()}),
    ];
    HiveRoom shown({int? until}) => HiveModel.of(input, until: until).room('a')!;

    expect(shown().last, 4000);
    expect(shown(until: 4500).last, 2000, reason: 'A history view cannot read the unshown live tail.');
    expect(HiveModel.of(input).room('empty'), isNull);
    expect(log.know(tail), isFalse);
    expect(shown().last, 4000);

    // Old records can arrive late with a high wall clock; they do not become
    // the tail. A new canonical record may also have an even lower raw time.
    expect(log.know(r('a', 4, 'late', 9000, {'by': 'pc', 'say': 'Backfill'})), isTrue);
    expect(shown().last, 4000);
    expect(shown().view.lastTimelineTime, 9000);
    log.know(r('a', 6, 'phone', 3500, {'by': 'phone', 'say': 'New tail'}));
    expect(shown().last, 3500);
    expect(shown().view.lastTimelineTime, 9000);
  });

  test('seeking history cannot expose a reply before its question', () {
    final sources = skewedRooms();
    expect(HiveModel.of(sources, until: 4500).events.map((e) => e.text), ['Other room']);
    expect(HiveModel.of(sources, until: 5000).events.map((e) => e.text), ['Other room', 'Question', 'Reply']);
  });

  test('a task decision comes after its request even if the answering device runs behind', () {
    const room = 'task';
    final add = r(room, 4, 'pc', 3000, {
      'by': 'you',
      'add': {'id': 't', 'title': 'Task', 'steps': [], 'needs': []},
    });
    final take = r(room, 5, 'pc', 4000, {
      'by': 'pc',
      'task': 't',
      'on': add.id,
      'change': {'state': 'doing', 'who': 'pc'},
    });
    final need = r(room, 6, 'pc', 8000, {
      'by': 'pc',
      'task': 't',
      'on': take.id,
      'change': {'state': 'need', 'question': 'Approve?'},
    });
    final answer = r(room, 7, 'phone', 7000, {
      'by': 'you',
      'task': 't',
      'on': need.id,
      'change': {'state': 'doing', 'answer': 'Yes'},
    });
    final model = HiveModel.of([
      source('pc', {
        room: logOf([...opening(room), add, take, need, answer]),
      }),
      source('phone', {}),
    ]);
    final shown = roomEntries(model.room(room)!, model.events);
    final decision = shown.whereType<RoomAnswered>().single;
    final request = shown.whereType<RoomAsked>().single;
    expect(shown.indexOf(decision), greaterThan(shown.indexOf(request)));
  });
}
