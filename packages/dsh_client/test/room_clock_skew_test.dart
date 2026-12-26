import 'package:dsh_client/dsh_client.dart';
import 'package:test/test.dart';

RoomRecord r(int clock, String node, int time, Map<String, Object?> body) => RoomRecord.fromJson({
  'id': '$clock.$node.a',
  'at': [clock, node],
  'time': time,
  ...body,
})!;

void main() {
  test('history cuts are canonical prefixes even if another device wrote with a slow clock', () {
    final opened = r(1, 'pc', 1000, {
      'by': 'you',
      'open': {'title': 'skew'},
    });
    final ask = r(2, 'pc', 5000, {
      'by': 'you',
      'say': 'Question',
      'kind': 'ask',
      'ask': 'q',
      'to': ['phone'],
    });
    final reply = r(3, 'phone', 4000, {
      'by': 'phone',
      'say': 'Reply',
      'kind': 'answer',
      'ask': 'q',
      'to': ['you'],
    });
    final later = r(4, 'pc', 6000, {'by': 'you', 'say': 'Next'});
    final a = RoomLog()
      ..know(later)
      ..know(ask);
    final b = RoomLog()
      ..know(reply)
      ..know(opened)
      ..know(ask);
    for (final log in [
      RoomLog.merged([a, b]),
      RoomLog.merged([b, a]),
    ]) {
      expect(log.all.map((r) => r.id), [opened.id, ask.id, reply.id, later.id]);
      expect(log.view(until: 4000).records.map((r) => r.id), [opened.id]);
      expect(log.view(until: 5000).records.map((r) => r.id), [opened.id, ask.id, reply.id]);
      expect(log.view().records.last.id, later.id);
      expect(reply.time, 4000);
    }
  });
}
