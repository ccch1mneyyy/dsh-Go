// AgentChannel reading sessions as feeds, against a Host made of the same node.
// dart test test/agent_feeds_test.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_client/dsh_client.dart';
import 'package:dsh_client/src/hive/node.dart';
import 'package:test/test.dart';

const key = 'claude/s1';

class _Socket extends StreamView<dynamic> implements WebSocket {
  _Socket(_Host host) : this._(host, StreamController<dynamic>());
  _Socket._(this.host, this.incoming) : super(incoming.stream);

  final _Host host;
  final StreamController<dynamic> incoming;
  HiveLink? link;

  void send(Object? message) {
    if (incoming.isClosed) return;
    final text = jsonEncode(message);
    host.bytes += utf8.encode(text).length;
    incoming.add(text);
  }

  @override
  void add(dynamic data) {
    final message = jsonDecode(data as String);
    if (message is List<Object?>) return link!.receive(message);
    final request = message as Map<String, Object?>, op = request['op'];
    host.ops.add(op);
    void answer(Object? result) => send({'id': request['id'], 'ok': true, 'result': result});
    switch (op) {
      case 'link' when host.links:
        answer({'v': 1, 'node': host.node.id});
        link = host.node.link(request['node']! as String, send);
      case 'attach':
        expect(request['window'], 30);
        answer({
          'key': key,
          'sessionId': 's1',
          'backendId': 'claude',
          ...?host.attachFields,
          if (request['feed'] == true) 'feed': '${host.node.id}/s/$key' else 'events': host.events,
        });
      case 'agent-history':
        expect(request['epoch'], host.node.feed('s/$key').epoch);
        expect(request['before'], 371);
        answer({'events': host.events.sublist(340, 370), 'window': {'epoch': request['epoch'], 'before': 341,
          'seed': host.seed,
        }});
      case 'permission':
        answer(host.already == null ? {} : {'already': host.already});
      case 'detach':
        answer({});
      default:
        send({
          'id': request['id'],
          'ok': false,
          'error': {'code': 'unknown-op', 'message': 'unknown op $op'},
        });
    }
  }

  void drop() {
    link?.down();
    unawaited(incoming.close());
  }

  @override
  Future<void> close([int? code, String? reason]) async => drop();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Host {
  _Host({this.links = true});

  final bool links;
  final node = HiveNode('host');
  final ops = <Object?>[];
  final events = <Object?>[];
  var bytes = 0;
  String? already;
  List<Object?> seed = const [];
  Map<String, Object?>? attachFields;
  late _Socket socket;

  AgentChannel channel() {
    final channel = AgentChannel(() async => socket = _Socket(this));
    addTearDown(channel.dispose);
    return channel;
  }

  void say(Object? text, [Map<String, Object?>? notes]) {
    final event = {'type': 'notice', 'text': text};
    events.add(event);
    node.feed('s/$key').append(event, notes);
  }

  void tell(Map<String, Object?> event) => node.feed('s/$key').append(event);
}

Iterable<Object?> texts(List<Map<String, Object?>> events) => events.map((event) => event['text']);
Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  test('window subscribes at the cursor, then pages without disturbing live events', () async {
    final host = _Host();
    for (var i = 1; i <= 400; i++) { host.say('message $i ${'x' * 150}'); }
    final channel = host.channel();
    host.attachFields = {
      'window': {
        'epoch': host.node.feed('s/$key').epoch, 'before': 371,
        'seed': [{'type': 'session.title', 'title': 'saved'}],
      },
    };
    final attached = await channel.attach(key);
    final pagedSocket = host.socket;
    expect(attached.events, hasLength(31));
    expect(attached.events.first['title'], 'saved');
    expect(attached.events[1]['text'], startsWith('message 371 '));
    final bytes = host.bytes;
    host.attachFields = null;
    host.bytes = 0;
    expect((await host.channel().attach(key)).events, hasLength(400));
    print('agent feed downstream bytes: window=$bytes full=${host.bytes}');
    expect(bytes, lessThan(host.bytes ~/ 8));
    final pushed = channel.pushes.where((push) => push is AgentEventsPush).cast<AgentEventsPush>().first;
    host.say('live');
    final page = await channel.historyBefore(key, attached.window!);
    expect(page.events.last['text'], startsWith('message 370 '));
    expect(texts((await pushed).events), ['live']);
    final down = channel.pushes.firstWhere((push) => push is AgentChannelDown);
    pagedSocket.drop();
    expect(await down, isA<AgentChannelDown>());
    final again = await channel.attach(key);
    expect(again.window?.before, 341);
    expect(again.events, hasLength(61));
    expect(texts(again.events).first, startsWith('message 341 '));
    expect(texts(again.events).last, 'live');
    await channel.detach(key);
    host.node.feed('s/$key').restart('new', 0);
    host.say('replacement');
    final reset = await channel.attach(key);
    expect(reset.window, isNull);
    expect(texts(reset.events), ['replacement']);
  });

  test('local trimming drops the disconnected history prefix and cursor', () async {
    final host = _Host()..seed = [
      {'type': 'subagent.start', 'agentId': 'live'},
      {'type': 'subagent.start', 'agentId': 'done'},
      {'type': 'subagent.end', 'agentId': 'done'},
      for (final name in ['ok', 'bad']) ...[
        {'type': 'subagent.start', 'agentId': name, 'parentCallId': 'call-$name'},
        {'type': 'tool.result', 'callId': 'call-$name', 'isError': name == 'bad'},
      ],
    ];
    for (var i = 1; i <= 400; i++) {
      host.say(i);
    }
    host.attachFields = {
      'window': {'epoch': host.node.feed('s/$key').epoch, 'before': 371},
    };
    final channel = host.channel();
    final attached = await channel.attach(key);
    await channel.historyBefore(key, attached.window!);
    expect((await channel.attach(key)).window?.before, 341);

    const last = 371 + 20001;
    final caughtUp = channel.pushes.firstWhere(
      (push) => push is AgentEventsPush && texts(push.events).contains(last),
    );
    for (var i = 401; i <= last; i++) {
      host.say(i);
    }
    await caughtUp;
    final again = await channel.attach(key);
    expect(again.window, isNull);
    expect(again.events.first['agentId'], 'live');
    expect(again.events, hasLength(20006));
    expect(again.events[2], {'type': 'subagent.end', 'agentId': 'ok', 'status': 'completed'});
    expect(again.events[4], {'type': 'subagent.end', 'agentId': 'bad', 'status': 'failed'});
    expect(again.events.skip(5).map((e) => e['text']), List.generate(20001, (i) => 372 + i));
  });

  test('attaching brings the log, then what follows, each once', () async {
    final host = _Host()
          ..say('one')
          ..say('two'),
        channel = host.channel(),
        pushed = <Object?>[];
    channel.pushes.listen((push) => pushed.addAll(texts((push as AgentEventsPush).events)));
    final attachment = await channel.attach(key);
    host.say('three'); // before anybody could have taken the attachment in
    expect(texts(attachment.events), ['one', 'two']);
    await settle();
    host.say('four');
    await settle();
    expect(pushed, ['three', 'four']);
  });

  test('after a dropped socket only what was missed is sent', () async {
    final host = _Host();
    for (var i = 0; i < 400; i++) {
      host.say('event $i, long enough to be worth not sending twice');
    }
    final channel = host.channel(), downs = <AgentChannelPush>[];
    channel.pushes.listen((push) => push is AgentChannelDown ? downs.add(push) : null);
    await channel.attach(key);
    await settle();
    final whole = host.bytes;
    host.socket.drop();
    await settle();
    expect(downs, hasLength(1));
    host.say('missed');
    host.bytes = 0;
    final again = await channel.attach(key);
    expect(texts(again.events).last, 'missed');
    expect(again.events, hasLength(401));
    expect(host.bytes, lessThan(whole ~/ 50));
  });

  test('the running turn and the end of the session come along the feed', () async {
    final host = _Host()..say('one');
    host.tell({
      'type': 'host.state',
      'instanceId': 'i1',
      'activeTurn': {'turn': 1, 'turnToken': 4},
    });
    final channel = host.channel(), pushed = <AgentChannelPush>[];
    channel.pushes.listen(pushed.add);
    final attachment = await channel.attach(key);
    expect(attachment.session.turn, (instanceId: 'i1', turnToken: 4));
    expect(attachment.events, hasLength(1));
    await settle();
    host.tell({'type': 'host.state', 'instanceId': 'i1', 'activeTurn': null});
    host.tell({'type': 'host.closed', 'reason': 'ended'});
    await settle();
    expect((pushed.whereType<AgentEventsPush>().last).turn, isNull);
    expect((pushed.last as AgentClosedPush).reason, 'ended');
  });

  test('a session that is gone when it is read says so', () async {
    final channel = _Host().channel();
    await expectLater(
      channel.attach(key),
      throwsA(isA<DshRemoteException>().having((e) => e.code, 'code', 'agent-backends/not-live')),
    );
  });

  test('an older Host is read as before, and asked about links once', () async {
    final host = _Host(links: false)..say('one'), channel = host.channel();
    expect(texts((await channel.attach(key)).events), ['one']);
    await channel.attach(key);
    expect(host.ops, ['link', 'attach', 'attach']);
  });

  test('an approval another client answered first says how', () async {
    final host = _Host(), channel = host.channel();
    expect(await channel.respondPermission(key, 'r1', 'allow-once'), isNull);
    host.already = 'rejected';
    expect(await channel.respondPermission(key, 'r1', 'allow-once'), 'rejected');
  });

  test('attaching to a feed without host.state preserves attach turn target across subsequent pushes', () async {
    final host = _Host()
      ..attachFields = {
        'instanceId': 'i-trimmed',
        'activeTurn': {'turn': 2, 'turnToken': 9},
      }
      ..say('mid-turn');
    final channel = host.channel(), pushed = <AgentEventsPush>[];
    channel.pushes.listen((push) {
      if (push is AgentEventsPush) pushed.add(push);
    });
    final attachment = await channel.attach(key);
    expect(attachment.session.turn, (instanceId: 'i-trimmed', turnToken: 9));
    await settle();
    host.say('next delta');
    await settle();
    expect(pushed, hasLength(1));
    expect(pushed.single.turn, (instanceId: 'i-trimmed', turnToken: 9));
  });
}
