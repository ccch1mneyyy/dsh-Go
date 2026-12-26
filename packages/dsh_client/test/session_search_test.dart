import 'package:dsh_client/dsh_client.dart';
import 'package:test/test.dart';

import 'support/fake_dsh.dart';

void main() {
  late FakeDsh host;

  setUp(() async => host = await FakeDsh.start());
  tearDown(() async => host.close());

  Future<DshClient> connect() async {
    final client = await DshClient.connect(baseUri: host.baseUri, token: FakeDsh.token, startMux: false);
    addTearDown(client.close);
    return client;
  }

  test('session/search: request shape, hits in Host order, hasMore', () async {
    host.handlers['session/search'] = (args) {
      expect(args, {
        'request': {'query': '登录 bug'},
      });
      return {
        'ok': true,
        'value': {
          'items': [
            {'sessionId': 's2', 'snippet': '…跳回「登录」页'},
            {'sessionId': 's1', 'snippet': '用户双击「登录」'},
          ],
          'hasMore': true,
        },
      };
    };
    final client = await connect();
    final page = await client.searchSessionsPage('登录 bug');
    expect(page.items.map((i) => i.sessionId), ['s2', 's1']);
    expect(page.items.first.snippet, '…跳回「登录」页');
    expect(page.hasMore, isTrue);
    expect((await client.searchSessions('登录 bug')).length, 2);
    expect((await client.searchSessionsWindow('登录 bug')).canLoadMore, isFalse);
  });

  test('session/search with the index off is a gateway/internal error', () async {
    host.handlers['session/search'] = (_) => {
      'ok': false,
      'error': {
        'code': 'gateway/internal',
        'message':
            'session search failed: SessionQueryError: session search is disabled: '
            'this deployment configures the session-query index with openAt "never"',
        'details': <String, Object?>{},
      },
    };
    final client = await connect();
    await expectLater(
      client.searchSessionsPage('x'),
      throwsA(
        isA<DshRemoteException>()
            .having((e) => e.code, 'code', 'gateway/internal')
            .having((e) => e.message, 'message', contains('search is disabled')),
      ),
    );
  });

  test('a page without hasMore reads as complete', () async {
    host.handlers['session/search'] = (_) => {
      'ok': true,
      'value': {'items': <Object?>[]},
    };
    final client = await connect();
    final page = await client.searchSessionsPage('nothing');
    expect(page.items, isEmpty);
    expect(page.hasMore, isFalse);
  });

  test('session/searchStream collects ranked batches including archived sessions', () async {
    final client = await connect();
    await client.mux.ready();
    host.onOpen = (socket, id, endpoint, payload) {
      expect(endpoint, 'session/searchStream');
      expect(payload, {
        'args': {
          'request': {'query': '登录', 'archived': 'include'},
        },
      });
      for (final session in ['s2', 's1']) {
        socket.item(id, {
          'type': 'matches',
          'items': [
            {'sessionId': session, 'snippet': '登录 $session', 'field': 'user'},
          ],
        });
      }
      socket.item(id, {'type': 'done', 'available': true, 'complete': true, 'hasMore': true});
      socket.send({'type': 'end', 'streamId': id});
    };
    final page = await client.searchSessionsPage('登录');
    expect(page.items.map((item) => item.sessionId), ['s2', 's1']);
    expect(page.items.first.snippet, '登录 s2');
    expect(page.hasMore, isTrue);
    expect(host.rpcCalls, isEmpty);
  });

  test('continuations exclude all delivered IDs and stop on a repeated window, independent of coverage', () async {
    final client = await connect();
    await client.mux.ready();
    var count = 0;
    host.onOpen = (socket, id, endpoint, payload) {
      expect(endpoint, 'session/searchStream');
      expect(payload, {
        'args': {
          'request': {
            'query': 'needle',
            'archived': 'include',
            if (count > 0) ...{
              'expanded': true,
              'continuation': true,
              'seen': ['s1', if (count == 2) 's2'],
            },
          },
        },
      });
      socket.item(id, {
        'type': 'matches',
        'items': [
          {'sessionId': 's1', 'snippet': 'needle'},
          if (count > 0) {'sessionId': 's2', 'snippet': 'second'},
        ],
      });
      socket.item(id, {'type': 'done', 'available': true, 'complete': count == 0, 'hasMore': true});
      socket.send({'type': 'end', 'streamId': id});
      count++;
    };
    final first = await client.searchSessionsWindow('needle');
    expect(first.canLoadMore, isTrue);
    final second = await client.searchSessionsWindow('needle', seen: ['s1']);
    expect(second.canLoadMore, isTrue);
    expect(second.page.items.single.sessionId, 's2');
    final last = await client.searchSessionsWindow('needle', seen: ['s1', 's1', 's2']);
    expect(last.page.items, isEmpty);
    expect(last.canLoadMore, isFalse);
    expect(last.page.hasMore, isFalse);
    expect(count, 3);
    expect(host.rpcCalls, isEmpty);
  });

  test('a partial index allows one explicit empty-window refresh without starting another discovery', () async {
    final client = await connect();
    await client.mux.ready();
    var count = 0;
    host.onOpen = (socket, id, endpoint, payload) {
      expect(payload, {
        'args': {
          'request': {'query': 'needle', 'archived': 'include', if (count > 0) 'continuation': true},
        },
      });
      socket.item(id, {
        'type': 'done',
        'available': true,
        'complete': false,
        'progress': {'state': 'indexing'},
        'hasMore': false,
      });
      socket.send({'type': 'end', 'streamId': id});
      count++;
    };
    final first = await client.searchSessionsWindow('needle');
    expect(first.page.hasMore, isFalse);
    expect(first.canLoadMore, isTrue);
    final refresh = await client.searchSessionsWindow('needle', seen: []);
    expect(refresh.canLoadMore, isFalse);
    expect(count, 2);
  });

  test('unary-only connection opens the stream if the legacy export is missing', () async {
    final client = await connect();
    host.onOpen = (socket, id, endpoint, payload) {
      expect(endpoint, 'session/searchStream');
      socket.item(id, {'type': 'done', 'available': false, 'complete': true, 'hasMore': false});
    };
    await expectLater(
      client.searchSessionsPage('x'),
      throwsA(isA<DshRemoteException>().having((e) => e.code, 'code', 'session/search-disabled')),
    );
    expect(host.rpcCalls.single['method'], 'session/search');
  });

  test('a truncated search stream cannot return partial hits as a completed page', () async {
    final client = await connect();
    await client.mux.ready();
    host.onOpen = (socket, id, endpoint, payload) {
      socket.item(id, {
        'type': 'matches',
        'items': [
          {'sessionId': 's', 'snippet': 'x'},
        ],
      });
      socket.send({'type': 'end', 'streamId': id});
    };
    await expectLater(client.searchSessionsPage('x'), throwsA(isA<DshProtocolException>()));
    expect(host.rpcCalls, isEmpty);
  });

  for (final (current, legacy) in [('session/searchStream', 'session/search'), ('session/events', 'session/page')]) {
    test('$current falls back only for a missing export on the same endpoint', () async {
      final client = await connect();
      await client.mux.ready();
      var missing = 'session/another';
      Map<String, Object?> error() => {
        'code': 'gateway/invocation-unavailable',
        'message': 'missing endpoint',
        'details': {'endpoint': missing},
      };
      host.onOpen = (socket, id, endpoint, payload) {
        expect(endpoint, current);
        socket.send({'type': 'error', 'streamId': id, 'error': error()});
      };
      host.handlers[current] = (_) => {'ok': false, 'error': error()};
      host.handlers[legacy] = (args) {
        if (legacy == 'session/page') {
          expect(args['request'], {
            'address': {'kind': 'session', 'sessionId': 's'},
            'throughSeq': 13,
            'beforeSeq': 9,
          });
        } else {
          expect(args['request'], {'query': 'x'});
        }
        return {
          'ok': true,
          'value': {'items': [], 'records': [], 'hasMore': true},
        };
      };
      Future<bool> read() async => current == 'session/events'
          ? (await client.history('s', throughSeq: 13, beforeSeq: 9)).hasMore
          : (await client.searchSessionsPage('x')).hasMore;
      await expectLater(read(), throwsA(isA<DshRemoteException>()));
      expect(host.rpcCalls.where((call) => call['method'] == legacy), isEmpty);
      missing = current;
      expect(await read(), isTrue);
      expect(host.rpcCalls.last['method'], legacy);
    });
  }
}
