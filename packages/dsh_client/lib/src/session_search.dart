import 'endpoint_compat.dart';
import 'errors.dart';
import 'json.dart';
import 'plugins_api.dart' show compareSemver;
import 'session_api.dart';

typedef SessionSearchHit = ({String sessionId, String snippet});
typedef SessionSearchPage = ({List<SessionSearchHit> items, bool hasMore});

const _current = 'session/searchStream';
const _legacy = 'session/search';

/// Prefer the connected stream without starting a WebSocket for old unary-only
/// clients. Probe the other route only when the Host does not export this one.
Future<SessionSearchPage> searchSessionPage(DshClient client, String query) async {
  final version = client.carrier.hostVersion;
  final streamFirst = client.mux.generation != null && (version == null || compareSemver(version, '0.4.0-rc.1') >= 0);
  final first = streamFirst ? _current : _legacy;
  final second = streamFirst ? _legacy : _current;
  Future<SessionSearchPage> read(String endpoint) => endpoint == _current ? _stream(client, query) : _unary(client, query);

  if (client.supportsEndpoint(first)) {
    try {
      return await read(first);
    } catch (error) {
      if (!client.isOptionalEndpointAbsent(error, first) || !client.supportsEndpoint(second)) rethrow;
    }
  }
  return read(second);
}

Future<SessionSearchPage> _unary(DshClient client, String query) async {
  final value = asMapOrEmpty(
    await client.rpc.call(_legacy, {
      'request': {'query': query},
    }),
  );
  return (items: _items(value).toList(growable: false), hasMore: value['hasMore'] == true);
}

Future<SessionSearchPage> _stream(DshClient client, String query) async {
  final stream = client.mux.open(_current, {
    // The app separates active and archived hits after ranking. DSH 0.4
    // excludes archived Sessions unless explicitly asked for both.
    'request': {'query': query, 'archived': 'include'},
  });
  final items = <SessionSearchHit>[];
  await for (final raw in stream.items.timeout(const Duration(seconds: 20))) {
    final frame = asMapOrEmpty(raw);
    switch (frame['type']) {
      case 'matches':
        items.addAll(_items(frame));
      case 'done':
        if (frame['available'] == false) {
          throw const DshRemoteException('session/search-disabled', 'Session search is disabled');
        }
        return (items: items, hasMore: frame['hasMore'] == true);
    }
  }
  throw const DshProtocolException('session/searchStream ended without a done frame');
}

Iterable<SessionSearchHit> _items(JsonMap frame) => asListOrEmpty(frame['items']).map((i) {
  final item = asMapOrEmpty(i);
  return (sessionId: asString(item['sessionId']) ?? '', snippet: asString(item['snippet']) ?? '');
});
