part of 'agent_backends_api.dart';

/// Scoped by the caller to one account. Only directly linked nodes qualify.
abstract interface class HiveRoomCache {
  Future<JsonMap?> read(String node);
  Future<void> write(String node, JsonMap snapshot);
  (String, String)? get selected;
  Future<void> loadSelection();
  Future<void> select(String node, String room);
}

/// Never resume from a cursor without the complete log it describes.
({RoomLog log, FeedPosition from})? _restoreRoom(Object? value, String? Function() host) {
  if (value case {
    'epoch': final String epoch,
    'after': final int after,
    'records': final List<Object?> records,
    'count': final int count,
  } when epoch.isNotEmpty && after > 0 && count > 0 && count == records.length) {
    final log = RoomLog();
    for (final row in records) {
      final record = RoomRecord.fromJson(row, host: host);
      if (record == null || record.deleted || !log.know(record)) return null;
    }
    return (log: log, from: FeedPosition(epoch: epoch, after: after, mark: asString(asMapOrEmpty(value)['mark'])));
  }
  return null;
}

extension _HiveSnapshots on HiveWatch {
  void _dirty() {
    if (_cache == null || _closed) return;
    _save ??= Timer(const Duration(seconds: 1), _flush);
  }

  void _flush() {
    _save?.cancel();
    _save = null;
    final node = _host;
    if (node == null) return;
    final snapshot = <String, Object?>{for (final id in _deletedRooms) id: null};
    for (final MapEntry(key: id, value: log) in _rooms.entries) {
      final position = _feeds['t/$id']?.position;
      if (position?.epoch == null || log.all.isEmpty) continue;
      snapshot[id] = {
        ...position!.toJson(),
        'count': log.all.length,
        'records': [for (final record in log.all) record.json],
      };
    }
    unawaited(_cache!.write(node, snapshot));
  }
}
