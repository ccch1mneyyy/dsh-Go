import 'endpoint_compat.dart';
import 'errors.dart';
import 'json.dart';
import 'plugins_api.dart' show compareSemver;
import 'session_api.dart';

typedef SessionSearchHit = ({String sessionId, String snippet});
typedef SessionSearchPage = ({List<SessionSearchHit> items, bool hasMore});

/// Unary search can report a truncated result but only a stream can continue it.
typedef SessionSearchWindow = ({SessionSearchPage page, bool canLoadMore});

const _current = 'session/searchStream';
const _legacy = 'session/search';

/// Prefer the connected stream without starting a WebSocket for old unary-only
/// clients. Probe the other route only when the Host does not export this one.
Future<SessionSearchWindow> searchSessionWindow(DshClient client, String query, List<String>? seen) async {
  // The old endpoint has no exclusion argument. Never replay the first page
  // there, even if the Host changed or a continuation request was refused.
  if (seen != null) return _stream(client, query, seen);
  final version = client.carrier.hostVersion;
  final streamFirst = client.mux.generation != null && (version == null || compareSemver(version, '0.4.0-rc.1') >= 0);
  final first = streamFirst ? _current : _legacy;
  final second = streamFirst ? _legacy : _current;
  Future<SessionSearchWindow> read(String endpoint) async {
    if (endpoint == _current) return _stream(client, query, null);
    return (page: await _unary(client, query), canLoadMore: false);
  }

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

Future<SessionSearchWindow> _stream(DshClient client, String query, List<String>? seen) async {
  final included = seen?.toSet() ?? <String>{};
  final stream = client.mux.open(_current, {
    // The app separates active and archived hits after ranking. DSH 0.4
    // excludes archived Sessions unless explicitly asked for both.
    'request': {
      'query': query,
      'archived': 'include',
      if (seen != null) 'continuation': true,
      if (included.isNotEmpty) ...{'expanded': true, 'seen': included.toList()},
    },
  });
  final items = <SessionSearchHit>[];
  await for (final raw in stream.items.timeout(const Duration(seconds: 20))) {
    final frame = asMapOrEmpty(raw);
    switch (frame['type']) {
      case 'matches':
        for (final hit in _items(frame)) {
          if (hit.sessionId.isNotEmpty && included.add(hit.sessionId)) items.add(hit);
        }
      case 'done':
        if (frame['available'] == false) {
          throw const DshRemoteException('session/search-disabled', 'Session search is disabled');
        }
        // Index coverage (complete/progress) is independent of the page bound.
        // A repeated or empty window must not offer an unproductive next fetch.
        final more = frame['hasMore'] == true && items.isNotEmpty;
        // An index under construction can yield fewer than 20 matches even
        // with many more still to discover. Let the user refresh explicitly.
        final indexing = frame['complete'] == false && asMap(frame['progress'])?['state'] == 'indexing';
        final refresh = indexing && (seen == null || items.isNotEmpty);
        return (page: (items: items, hasMore: more), canLoadMore: more || refresh);
    }
  }
  throw const DshProtocolException('session/searchStream ended without a done frame');
}

Iterable<SessionSearchHit> _items(JsonMap frame) => asListOrEmpty(frame['items']).map((i) {
  final item = asMapOrEmpty(i);
  return (sessionId: asString(item['sessionId']) ?? '', snippet: asString(item['snippet']) ?? '');
});
