import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_client/src/hive/feed.dart';
import 'package:dsh_client/src/hive/node.dart';
import 'package:test/test.dart';

/// A node fed the recorded steps; what it answers is collected in [out].
class _Replayed {
  _Replayed(this.id) {
    start([]);
  }

  final String id;
  late HiveNode node;
  var out = <Object?>[];
  var _clock = 0, _minted = 0;
  num at = 0;

  void start(List<List<Map<String, Object?>>> journal) => node = HiveNode(
    id,
    journal: journal,
    now: () => at,
    clock: () => ++_clock,
    mint: () => '$id${++_minted}',
    onMessage: (from, body) {
      out.add(['message', from, body]);
      return body;
    },
  );

  void run(List<Object?> what) {
    switch (what) {
      case ['link', final String peer]:
        node.link(peer, (frame) => out.add(['frame', peer, frame]));
      case ['down', final String peer]:
        node.links[peer]?.down();
      case ['receive', final String from, final List<Object?> frame]:
        node.links[from]?.receive(frame);
      case ['put', final String feed, final body, final notes]:
        node.feed(feed, maxEntries: 6).append(body, notes as Map<String, Object?>?);
      case ['send', final String to, final body]:
        node.send(to, body);
      case ['listen', final String from]:
        node.listen(from);
      case ['read', final String feed]:
        node.subscribe(
          feed,
          (entries, change) => out.add(['entries', feed, entries, change.reset, change.head]),
          onGone: () => out.add(['gone', feed]),
        );
      case ['restart', final List<Object?> journal]:
        start(_journal(journal));
      default:
        throw StateError('unknown step $what');
    }
  }
}

List<List<Map<String, Object?>>> _journal(Object? json) => [
  for (final rows in json! as List<Object?>)
    [for (final row in rows! as List<Object?>) (row! as Map<String, Object?>).cast<String, Object?>()],
];

void main() {
  final traces = jsonDecode(File('test/fixtures/hive_conformance.json').readAsStringSync()) as List<Object?>;

  for (final (index, trace) in traces.cast<Map<String, Object?>>().indexed) {
    test('does what the Host does, recording $index', () async {
      final replayed = _Replayed(trace['node']! as String);
      for (final (n, step) in (trace['steps']! as List<Object?>).cast<Map<String, Object?>>().indexed) {
        replayed
          ..at = step['at']! as num
          ..out = []
          ..run(step['do']! as List<Object?>);
        await Future<void>.delayed(Duration.zero);
        expect(jsonDecode(jsonEncode(replayed.out)), step['out'], reason: 'step $n: ${step['do']}');
      }
      expect(jsonDecode(jsonEncode(replayed.node.journal)), trace['journal']);
    });
  }

  test('a compacted feed still leads a late reader to the current state', () {
    final feed = Feed(epoch: 'e')
      ..append('a', {'k': 'draft'})
      ..append('b', {'k': 'draft'})
      ..append('ab', {'x': 'draft'})
      ..append('next');
    expect([for (final entry in feed.after(1)) entry.body], ['ab', 'next']);
    expect([for (final entry in feed.after(0)) entry.pos], [3, 4]);
  });

  test('who may not read a feed does not get it through this node either', () async {
    final a = HiveNode('A'), c = HiveNode('C');
    final b = HiveNode('B', may: (peer, feed) => peer != 'C' || !feed.endsWith('/s'));
    a.feed('s').append('not for C');
    a.feed('hive').append('for all');
    _wire(a, b);
    _wire(b, c);
    await _settle();
    final got = <Object?>[];
    var gone = false;
    c
      ..subscribe(
        'A/s',
        (entries, _) => got.addAll([for (final entry in entries) entry.body]),
        onGone: () => gone = true,
      )
      ..subscribe('A/hive', (entries, _) => got.addAll([for (final entry in entries) entry.body]));
    await _settle();
    expect(got, ['for all']);
    expect(gone, isTrue, reason: 'to C there is no such feed');
  });
}

void _wire(HiveNode x, HiveNode y) {
  late final HiveLink toX;
  final toY = x.link(
    y.id,
    (frame) => scheduleMicrotask(() => toX.receive(jsonDecode(jsonEncode(frame)) as List<Object?>)),
  );
  toX = y.link(x.id, (frame) => scheduleMicrotask(() => toY.receive(jsonDecode(jsonEncode(frame)) as List<Object?>)));
}

Future<void> _settle() async {
  for (var i = 0; i < 12; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}
