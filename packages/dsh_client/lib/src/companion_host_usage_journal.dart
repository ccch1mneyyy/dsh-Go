part of 'companion_memory_store.dart';

typedef _WaitingHostUsage = ({String deliveryId, int at, String snapshot});

/// The bridge may retire after a successful GET. Keep the returned observation
/// on this phone until the original delivery can accept it.
extension CompanionHostUsageJournal on CompanionMemoryStore {
  static final _waiting = <(String, String), Map<_WaitingHostUsage, MemoryRow>>{};
  static final _parked = <(String, String), Timer>{};
  bool get hasUnwrittenHostChatUsage => _waiting.containsKey((_mainFile, archiveId));

  bool deferHostChatUsage({
    required String archiveId,
    required String deliveryId,
    required Map<String, Object?> snapshot,
    int? observedAtMs,
    MemoryRow? delivery,
  }) {
    final observed = _checkedNow(observedAtMs);
    final incoming = CompanionChatUsageSnapshot.fromJson(snapshot);
    final original = delivery ?? _hostDeliveryRow(deliveryId);
    if (original['id'] != deliveryId || original['archive_id'] != archiveId) throw _conflict;
    _checkHostUsageBinding(original, incoming);
    final raw = _hostUsageSnapshot(incoming);
    return _withHostUsageJournal(
      (journal) => _writeObservation(journal, archiveId, deliveryId, raw, observed),
      create: true,
    );
  }

  String _hostUsageSnapshot(CompanionChatUsageSnapshot incoming) => _canonicalJson({
    ..._hostUsageCoverage(incoming),
    'receipts': [for (final receipt in incoming.receipts) _hostReceiptData(receipt)],
  });

  static void _writeObservation(Database journal, String archive, String id, String raw, int observed) {
    journal.execute('''CREATE TABLE IF NOT EXISTS observed_host_usage (
      checksum TEXT PRIMARY KEY, archive_id TEXT NOT NULL, delivery_id TEXT NOT NULL,
      snapshot TEXT NOT NULL, observed_at_ms INTEGER NOT NULL
    )''');
    journal.execute('INSERT OR IGNORE INTO observed_host_usage VALUES(?,?,?,?,?)', [
      _screenUsageChecksum([archive, id, raw, observed]), archive, id, raw, observed,
    ]);
  }

  /// The bridge may be gone by the time either file accepts this observation.
  bool? retainObservedHostChatUsage(MemoryRow delivery, Map<String, Object?> snapshot, int observedAt) {
    final key = (_mainFile, archiveId);
    final waiting = _waiting[key];
    if (waiting == null) {
      final saved = _saveHostChatUsage(delivery, snapshot, observedAt);
      if (saved != null || _mainFile.isEmpty) return saved;
    } else {
      _checkedNow(observedAt);
      if (delivery['archive_id'] != archiveId) throw _conflict;
      _checkHostUsageBinding(delivery, CompanionChatUsageSnapshot.fromJson(snapshot));
    }
    final item = (deliveryId: delivery['id']! as String, at: observedAt, snapshot: _hostUsageSnapshot(CompanionChatUsageSnapshot.fromJson(snapshot)));
    final queue = _waiting.putIfAbsent(key, () => {});
    queue.putIfAbsent(item, () => Map.of(delivery));
    if (waiting == null) return null;
    final changed = _flushWaitingHostUsage(queue, current: item);
    return queue.containsKey(item) ? null : changed;
  }

  bool _flushWaitingHostUsage(Map<_WaitingHostUsage, MemoryRow> queue, {_WaitingHostUsage? current}) {
    var changed = false;
    try {
      while (queue.isNotEmpty) {
        final first = queue.entries.first;
        final item = first.key;
        try {
          final saved = _saveHostChatUsage(first.value, jsonDecode(item.snapshot) as MemoryRow, item.at);
          if (saved == null) break;
          if (saved) changed = true;
        } on SqliteException catch (error) {
          // Only a row rejected by SQLite can be retired. An inaccessible
          // archive can recover later, and cannot establish that its data is invalid.
          if (error.resultCode != SqlError.SQLITE_CONSTRAINT && error.resultCode != SqlError.SQLITE_MISMATCH) {
            if (current == item) rethrow;
            log('Pending Host usage is unavailable (SQLite ${error.extendedResultCode})', name: 'companion.usage');
            break;
          }
          queue.remove(item);
          if (current == item) rethrow;
          log('Rejected pending Host usage (SQLite ${error.extendedResultCode})', name: 'companion.usage');
          continue;
        } on DshRemoteException catch (error) {
          queue.remove(item);
          if (current == item) rethrow;
          log('Rejected pending Host usage (${error.code})', name: 'companion.usage');
          continue;
        }
        queue.remove(item);
        if (current == item) break;
      }
    } finally {
      if (queue.isEmpty) _waiting.remove((_mainFile, archiveId));
    }
    return changed;
  }

  bool? _saveHostChatUsage(MemoryRow delivery, Map<String, Object?> snapshot, int observedAt) {
    final prior = _restoreHostChatUsage();
    if (prior.ready) {
      try {
        final updated = importHostChatUsage(
          deliveryId: delivery['id']! as String,
          snapshot: snapshot,
          observedAtMs: observedAt,
        );
        return updated || prior.changed;
      } on SqliteException catch (error) {
        if (error.resultCode != SqlError.SQLITE_BUSY && error.resultCode != SqlError.SQLITE_LOCKED &&
            error.resultCode != SqlError.SQLITE_FULL) {
          rethrow;
        }
      }
    }
    final durable = deferHostChatUsage(
      archiveId: delivery['archive_id']! as String,
      deliveryId: delivery['id']! as String,
      snapshot: snapshot,
      observedAtMs: observedAt,
      delivery: delivery,
    );
    return durable ? prior.changed : null;
  }

  // Only a closed connection hands off its undurable rows. Do not retain
  // the room, its database handle, or any network client in this timer.
  void _parkUnwrittenHostUsage() {
    final key = (_mainFile, archiveId);
    if (_waiting.containsKey(key)) _scheduleParkedUsage(key, const Duration(seconds: 1));
  }

  static void _scheduleParkedUsage((String, String) key, Duration delay) {
    _parked.putIfAbsent(key, () => Timer(delay, () {
      _parked.remove(key);
      final queue = _waiting[key];
      if (queue == null) return;
      Database? main;
      try {
        // Reading an existing archive by its persisted id prevents a new phone
        // archive at the same path from inheriting the previous one's journal.
        File(key.$1).openSync().closeSync();
        main = sqlite3.open(key.$1, mode: OpenMode.readOnly);
        final rows = main.select('SELECT id FROM memory_archive WHERE singleton=1');
        final identity = rows.length == 1 ? rows.first['id'] : null;
        if (identity is String && identity.isNotEmpty) {
          if (identity != key.$2) return;
          _accessUsageJournal('${key.$1}.host-usage.sqlite', (journal) {
            while (queue.isNotEmpty) {
              final item = queue.keys.first;
              _writeObservation(journal, key.$2, item.deliveryId, item.snapshot, item.at);
              queue.remove(item);
            }
          }, create: true);
        }
      } on SqliteException catch (error) {
        log('Pending Host usage is unavailable (SQLite ${error.extendedResultCode})', name: 'companion.usage');
      } on FileSystemException {
        log('Pending Host usage archive is inaccessible', name: 'companion.usage');
      } finally {
        main?.close();
      }
      if (queue.isEmpty) {
        _waiting.remove(key);
      } else {
        _scheduleParkedUsage(key, const Duration(seconds: 15));
      }
    }));
  }

  bool retryDeferredHostChatUsage() {
    final waiting = _waiting[(_mainFile, archiveId)];
    return waiting == null ? _restoreHostChatUsage().changed : _flushWaitingHostUsage(waiting);
  }

  ({bool changed, bool ready}) _restoreHostChatUsage() {
    var changed = false, ready = true;
    void replay(Database journal) {
      final completed = <({String table, Object? checksum})>[];
      final tables = journal
          .select(
            "SELECT name FROM sqlite_schema WHERE type='table' AND name IN ('host_chat_snapshots','observed_host_usage')",
          )
          .map((row) => row['name'])
          .toSet();
      Object? archiveId;
      try {
        archiveId = archive['id'];
      } on SqliteException {
        // An unreadable main archive does not say anything about these journal bytes.
        return;
      }
      SqliteException? unreadable;
      // The first format had no phone observation clock. Old code can read its own entries in either direction.
      for (final table in ['host_chat_snapshots', 'observed_host_usage']) {
        if (!tables.contains(table)) continue;
        ResultSet savedRows;
        try {
          savedRows = journal.select('SELECT * FROM $table WHERE archive_id=? ORDER BY rowid', [archiveId]);
        } on SqliteException catch (error) {
          if (error.resultCode != SqlError.SQLITE_CORRUPT && error.resultCode != SqlError.SQLITE_NOTADB) {
            rethrow;
          }
          unreadable ??= error;
          continue;
        }
        for (final saved in savedRows) {
          try {
            if (_importSavedHostUsage(archiveId, saved, timed: table == 'observed_host_usage')) changed = true;
          } on SqliteException {
            // The main transaction did not finish. Keep this observation available for replay.
            return;
          } on Object catch (error) {
            if (error is FormatException || error is DshProtocolException) {
              log('Skipping a malformed Host usage observation', name: 'companion.usage');
            } else if (error is! DshRemoteException || error.code != _conflict.code) {
              rethrow;
            }
          }
          // A crash after main commit can replay the same receipt once more.
          completed.add((table: table, checksum: saved['checksum']));
        }
      }
      // A writer can keep the WAL write lock while all of its committed observations are still readable.
      ready = true;
      for (final row in completed) {
        journal.execute('DELETE FROM ${row.table} WHERE archive_id=? AND checksum IS ?', [archiveId, row.checksum]);
      }
      if (unreadable != null) {
        throw unreadable;
      }
    }

    if (_mainFile.isEmpty) return (changed: false, ready: true);
    // Earlier versions mixed Host observations with screen accounting. Replay that file first.
    for (final suffix in ['screen-usage.sqlite', 'host-usage.sqlite']) {
      final path = '$_mainFile.$suffix';
      if (!ready) break;
      final type = FileSystemEntity.typeSync(path, followLinks: false);
      if (type == FileSystemEntityType.directory ||
          (type == FileSystemEntityType.link && FileSystemEntity.isDirectorySync(path))) {
        continue;
      }
      if (type == FileSystemEntityType.notFound) {
        // A directory that cannot be searched also looks empty to typeSync.
        try {
          File(path).openSync().closeSync();
        } on PathNotFoundException {
          continue;
        } on FileSystemException {
          return (changed: changed, ready: false);
        }
      }
      ready = false;
      _withHostUsageJournal(replay, create: false, path: path, onIsolated: () => ready = true);
    }
    return (changed: changed, ready: ready);
  }

  bool _importSavedHostUsage(Object? archiveId, Row saved, {required bool timed}) {
    final id = saved['delivery_id'], raw = saved['snapshot'];
    final observed = timed ? saved['observed_at_ms'] : null;
    const invalid = FormatException('Invalid saved Host usage observation');
    if (id is! String || raw is! String || (timed && observed is! int)) throw invalid;
    if (_screenUsageChecksum([archiveId, id, raw, ?observed]) != saved['checksum']) throw invalid;
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, Object?>) throw invalid;
    if (observed is int) {
      try {
        _checkedNow(observed);
      } on DshRemoteException {
        throw invalid;
      }
    }
    return importHostChatUsage(deliveryId: id, snapshot: decoded, observedAtMs: observed as int?);
  }

  bool _withHostUsageJournal(void Function(Database) action, {
    required bool create,
    String? path,
    void Function()? onIsolated,
  }) {
    if (_mainFile.isEmpty) return false;
    return _accessUsageJournal(path ?? '$_mainFile.host-usage.sqlite', action, create: create, onIsolated: onIsolated,
        beforeMovingMixedJournal: path == '$_mainFile.screen-usage.sqlite'
            ? (journal) => _replayOriginals(journal, salvaging: true,
                pendingEarlierScreenIds: _pendingEarlierPhoneScreens?.call() ?? const {}) : null);
  }

  static bool _accessUsageJournal(String file, void Function(Database) action, {
    required bool create,
    void Function()? onIsolated,
    bool Function(Database)? beforeMovingMixedJournal,
  }) {
    Database? journal;
    try {
      journal = sqlite3.open(file, mode: create ? OpenMode.readWriteCreate : OpenMode.readWrite);
      if (file.endsWith('.screen-usage.sqlite')) journal.execute('PRAGMA busy_timeout=1000');
      if (create) journal.select('PRAGMA journal_mode=WAL');
      action(journal);
      return true;
    } on SqliteException catch (error) {
      if (error.resultCode == SqlError.SQLITE_BUSY || error.resultCode == SqlError.SQLITE_LOCKED ||
          (create && (error.resultCode == SqlError.SQLITE_FULL || error.resultCode == SqlError.SQLITE_CANTOPEN))) {
        return false;
      }
      if (error.resultCode == SqlError.SQLITE_CORRUPT || error.resultCode == SqlError.SQLITE_NOTADB) {
        journal?.close();
        journal = null;
        try {
          if (_isolateUnreadableUsageJournal(file, error.resultCode, checkWholeJournal: true,
              beforeIsolatingOriginals: beforeMovingMixedJournal)) {
            onIsolated?.call();
          }
        } on SqliteException {
          // The main archive may still be unable to accept a readable original.
          if (create) rethrow;
        }
      } else {
        log('Host usage journal failed with SQLite code ${error.extendedResultCode}', name: 'companion.usage');
      }
      // Permanent write failures still belong to the caller.
      if (create) rethrow;
      return false;
    } finally {
      journal?.close();
    }
  }

  static bool _isolateUnreadableUsageJournal(String path, int code, {
    bool checkWholeJournal = false, bool Function(Database)? beforeIsolatingOriginals,
  }) {
    // An original replay also writes to the main archive. Verify the side
    // independently, and leave it with a peer that still has a write transaction.
    Database? recovery;
    Database? probe;
    var locked = false;
    ResultSet? usageTables;
    try {
      // The pathname must still refer to the damaged journal after a Windows
      // sharing violation makes us close our own probe. Only recovery opens
      // this lock. SQLite releases it even if the recovering process dies.
      try {
        recovery = sqlite3.open('$path.recovery-lock');
        recovery.execute('BEGIN EXCLUSIVE');
      } on SqliteException {
        return false;
      }
      try {
        probe = sqlite3.open(path, mode: OpenMode.readWrite);
        probe.execute('PRAGMA locking_mode=EXCLUSIVE');
        probe.execute('BEGIN EXCLUSIVE');
        locked = true;
        usageTables = probe.select("""SELECT name FROM sqlite_schema WHERE type='table' AND name IN
          ('receipts','confirmed_receipts','unsent_receipts','host_chat_snapshots','observed_host_usage',
           'wording_receipts','maintenance_receipts','maintenance_unsent_receipts')""");
        final tables = probe.select("""SELECT name FROM sqlite_schema WHERE type='table' AND name IN
          ('shown_screen_lines','completed_chat_replies','confirmed_host_replies','original_receipt_order')""");
        if (beforeIsolatingOriginals != null && !checkWholeJournal &&
            tables.every((row) => probe!.select("PRAGMA quick_check('${row['name']}')").first.values.single == 'ok')) {
          return false;
        }
        if (checkWholeJournal && probe.select('PRAGMA quick_check(1)').first.values.single == 'ok') {
          return false;
        }
      } on SqliteException catch (error) {
        if (error.resultCode != SqlError.SQLITE_CORRUPT && error.resultCode != SqlError.SQLITE_NOTADB) return false;
        // With a damaged header SQLite can reject BEGIN before testing the
        // writer lock. A peer may still be using the rollback journal or WAL.
        if (!locked && ['-journal', '-wal', '-shm'].any((suffix) => File('$path$suffix').existsSync())) return false;
      }
      if (usageTables != null && beforeIsolatingOriginals != null && !beforeIsolatingOriginals(probe!)) {
        return false;
      }
      // Either recovery route can get here first in a mixed journal. A row
      // owned by the other route still needs its ordinary replay opportunity.
      if (usageTables != null) {
        for (final row in usageTables) {
          try {
            // Read whole rows: a row whose payload cannot be read can never be replayed.
            if (probe!.select("SELECT * FROM ${row['name']} NOT INDEXED").isNotEmpty) {
              return false;
            }
          } on SqliteException catch (error) {
            if (error.resultCode != SqlError.SQLITE_CORRUPT && error.resultCode != SqlError.SQLITE_NOTADB) {
              return false;
            }
          }
        }
      }
      // With a readable catalog a peer can save a new row without recovering
      // anything. Keep our SQLite lock for the move or leave that file in place.
      return _moveUnreadableUsageJournal(path, code, releaseProbe: usageTables != null ? null : () {
        probe?.close();
        probe = null;
      });
    } finally {
      probe?.close();
      recovery?.close();
    }
  }

  static bool _moveUnreadableUsageJournal(String path, int code, {void Function()? releaseProbe}) {
    final aside = '$path.unreadable-${uuidV4()}';
    log('Isolating unreadable usage journal (SQLite $code)', name: 'companion.usage');
    final moved = <String>[];
    try {
      // Keep the database and any existing journal companions together, including rollback mode.
      for (final suffix in ['-journal', '-wal', '-shm', '']) {
        final member = File('$path$suffix');
        if (suffix.isNotEmpty && !member.existsSync()) continue;
        member.renameSync('$aside$suffix');
        moved.add(suffix);
      }
      return true;
    } on FileSystemException catch (error) {
      var restored = true;
      for (final suffix in moved.reversed) {
        try {
          File('$aside$suffix').renameSync('$path$suffix');
        } on FileSystemException {
          restored = false;
          log('A usage journal companion remains isolated', name: 'companion.usage');
        }
      }
      // Prefer moving under the exclusive SQLite lock. Windows SQLite handles
      // do not share delete access, so our own probe can prevent that move.
      // Restore any companions before releasing it. A live peer can still
      // refuse the second move, which leaves the journal available for retry.
      final errno = error.osError?.errorCode;
      final sharingViolation = errno == 32 || (Platform.isWindows && (errno == 5 || errno == 33));
      if (restored && sharingViolation && releaseProbe != null) {
        releaseProbe();
        return _moveUnreadableUsageJournal(path, code);
      }
      log('Could not move unreadable usage journal (SQLite $code)', name: 'companion.usage');
      return false;
    }
  }
}
