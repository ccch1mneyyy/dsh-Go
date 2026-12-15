// Following a Host's agents and rooms, against a Host made of the same node.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_client/dsh_client.dart';
import 'package:dsh_client/src/hive/node.dart';
import 'package:test/test.dart';

class _Socket extends StreamView<dynamic> implements WebSocket {
  _Socket(_Host host) : this._(host, StreamController<dynamic>());
  _Socket._(this.host, this.incoming) : super(incoming.stream);

  final _Host host;
  final StreamController<dynamic> incoming;
  HiveLink? link;

  void send(Object? message) {
    if (!incoming.isClosed) incoming.add(jsonEncode(message));
  }

  @override
  void add(dynamic data) {
    final message = jsonDecode(data as String);
    if (message is List<Object?>) return link!.receive(message);
    final request = message as Map<String, Object?>;
    void answer(Object? result) => send({'id': request['id'], 'ok': true, 'result': result});
    if (request['op'] == 'link') {
      answer({'v': 1, 'node': host.node.id});
      link = host.node.link(request['node']! as String, send);
    } else {
      host.asked.add(request);
      answer({'room': 'r2'});
    }
  }

  @override
  Future<void> close([int? code, String? reason]) async {
    link?.down();
    unawaited(incoming.close());
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Host {
  var node = HiveNode('host-1');
  final asked = <Map<String, Object?>>[];
  _Socket? socket;

  void here(bool busy) => node.append(
    'hive',
    {
      'here': {
        'id': 'pc',
        'name': 'study',
        'agents': [
          {'id': 'codex', 'label': 'Codex'},
        ],
        'sessions': [
          {
            'key': 'codex/1',
            'agent': 'codex',
            'label': 'Codex',
            'cwd': '/w',
            'busy': busy,
            'room': 'r1',
            'seat': 'codex',
          },
        ],
      },
    },
    {'k': 'here', 'x': 'here'},
  );

  void room(String id) {
    node.append('hive', {'room': id, 'title': 'fix it'}, {'k': 'r/$id', 'x': 'r/$id'});
    record(id, 1, {
      'by': 'you',
      'open': {'title': 'fix it', 'cwd': '/w'},
    });
  }

  void record(String room, int n, Map<String, Object?> body) => node.append('t/$room', {
    'id': '$n.pc.$n',
    'at': [n, 'pc'],
    'time': n,
    ...body,
  });
}

void main() {
  late _Host host;
  late HiveWatch watch;
  setUp(() {
    host = _Host();
    watch = HiveWatch(AgentChannel(() async => host.socket = _Socket(host)));
  });
  tearDown(() => watch.dispose());

  Future<HiveHostView> until(bool Function(HiveHostView) test) async =>
      test(watch.view) ? watch.view : await watch.changes.firstWhere(test).timeout(const Duration(seconds: 5));

  test('who is here, what they say and their rooms, as it happens and after a restart', () async {
    host
      ..here(false)
      ..room('r1');
    host.node.append('talk', {'time': 5, 'from': 'dsh/1', 'to': 'codex/1', 'kind': 'ask', 'ask': 'a1', 'text': 'hi'});
    expect(await watch.start(), isTrue);
    var view = await until((view) => view.rooms['r1']?.all.length == 1 && view.talk.length == 1);
    expect((view.id, view.name, view.agents.single.label), ('pc', 'study', 'Codex'));
    expect((view.sessions.single.busy, view.sessions.single.seat), (false, 'codex'));
    expect((view.talk.single.kind, view.talk.single.text), (PeerMessageKind.ask, 'hi'));

    host
      ..here(true)
      ..record('r1', 2, {'by': 'codex', 'say': 'on it', 'to': <String>[]});
    view = await until((view) => view.sessions.single.busy && view.rooms['r1']!.all.length == 2);
    expect(view.rooms['r1']!.view().title, 'fix it');

    // The Host starts again: another node, with what it kept.
    final old = host.socket!;
    host.node = HiveNode('host-2');
    host
      ..here(false)
      ..room('r1')
      ..record('r1', 2, {'by': 'codex', 'say': 'on it', 'to': <String>[]})
      ..record('r1', 3, {'by': 'you', 'say': 'thanks', 'to': <String>[]});
    await old.close();
    view = await until((view) => view.rooms['r1']!.all.length == 3);
    expect([for (final record in view.rooms['r1']!.all) ?record.say], ['on it', 'thanks']);
    expect(view.talk, isEmpty);
  });

  test('speaks in rooms', () async {
    host.here(false);
    await watch.start();
    expect(await watch.openRoom(text: 'go', agents: ['codex'], cwd: '/w'), 'r2');
    await watch.say('r2', 'more', to: 'codex');
    expect(
      [for (final each in host.asked) (each['op'], each['to'] ?? each['cwd'])],
      [('room-open', '/w'), ('room-say', 'codex')],
    );
  });

  test('a Host without rooms is told apart', () async {
    expect(await watch.start(), isFalse);
  });
}
