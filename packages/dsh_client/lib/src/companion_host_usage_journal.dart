part of 'companion_memory_store.dart';

/// The bridge may retire after a successful GET. Keep the returned observation
/// on this phone until the original delivery can accept it.
extension CompanionHostUsageJournal on CompanionMemoryStore {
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
    final raw = _canonicalJson({
      ..._hostUsageCoverage(incoming),
      'receipts': [for (final receipt in incoming.receipts) _hostReceiptData(receipt)],
    });
    final checksum = _screenUsageChecksum([archiveId, deliveryId, raw, observed]);
    return _withHostUsageJournal(create: true, (journal) {
      journal.execute('''CREATE TABLE IF NOT EXISTS observed_host_usage (
        checksum TEXT PRIMARY KEY, archive_id TEXT NOT NULL, delivery_id TEXT NOT NULL,
        snapshot TEXT NOT NULL, observed_at_ms INTEGER NOT NULL
      )''');
      journal.execute('INSERT OR IGNORE INTO observed_host_usage VALUES(?,?,?,?,?)', [
        checksum,
        archiveId,
        deliveryId,
        raw,
        observed,
      ]);
    });
  }

  /// Null means both persistent routes were unavailable and the caller still owns the observation.
  bool? retainObservedHostChatUsage(MemoryRow delivery, Map<String, Object?> snapshot, int observedAt) {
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
        if (error.resultCode != SqlError.SQLITE_BUSY && error.resultCode != SqlError.SQLITE_LOCKED) rethrow;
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

  bool retryDeferredHostChatUsage() => _restoreHostChatUsage().changed;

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
    final file = path ?? '$_mainFile.host-usage.sqlite';
    Database? journal;
    try {
      journal = sqlite3.open(file, mode: create ? OpenMode.readWriteCreate : OpenMode.readWrite);
      if (file.endsWith('.screen-usage.sqlite')) journal.execute('PRAGMA busy_timeout=1000');
      if (create) journal.select('PRAGMA journal_mode=WAL');
      action(journal);
      return true;
    } on SqliteException catch (error) {
      if (error.resultCode == SqlError.SQLITE_BUSY || error.resultCode == SqlError.SQLITE_LOCKED ||
          (create && error.resultCode == SqlError.SQLITE_FULL)) {
        return false;
      }
      if (error.resultCode == SqlError.SQLITE_CORRUPT || error.resultCode == SqlError.SQLITE_NOTADB) {
        journal?.close();
        journal = null;
        if (_isolateUnreadableUsageJournal(file, error.resultCode)) onIsolated?.call();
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

  bool _isolateUnreadableUsageJournal(String path, int code, {bool originals = false}) {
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
        if (path.endsWith('.screen-usage.sqlite')) {
          final tables = probe.select("""SELECT name FROM sqlite_schema WHERE type='table' AND name IN
            ('shown_screen_lines','completed_chat_replies','confirmed_host_replies','original_receipt_order')""");
          var damagedOriginal = false;
          for (final row in tables) {
            final table = row['name'] as String;
            try {
              if (probe.select("PRAGMA quick_check('$table')").first.values.single != 'ok') {
                damagedOriginal = true;
              } else if (table != 'original_receipt_order' && probe.select('SELECT 1 FROM $table LIMIT 1').isNotEmpty) {
                // A readable original may still need a dispatch receipt or its live display callback.
                return false;
              }
            } on SqliteException catch (error) {
              if (error.resultCode != SqlError.SQLITE_CORRUPT && error.resultCode != SqlError.SQLITE_NOTADB) rethrow;
              damagedOriginal = true;
            }
          }
          if (originals && !damagedOriginal) return false;
        }
        if (!originals && probe.select('PRAGMA quick_check(1)').first.values.single == 'ok') {
          return false;
        }
      } on SqliteException catch (error) {
        if (error.resultCode != SqlError.SQLITE_CORRUPT && error.resultCode != SqlError.SQLITE_NOTADB) return false;
        // With a damaged header SQLite can reject BEGIN before testing the
        // writer lock. A peer may still be using the rollback journal or WAL.
        if (!locked && ['-journal', '-wal', '-shm'].any((suffix) => File('$path$suffix').existsSync())) return false;
      }
      // Either recovery route can get here first in a mixed journal. A row
      // owned by the other route still needs its ordinary replay opportunity.
      if (usageTables != null) {
        for (final row in usageTables) {
          try {
            if (probe!.select("SELECT 1 FROM ${row['name']} NOT INDEXED LIMIT 1").isNotEmpty) {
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

  bool _moveUnreadableUsageJournal(String path, int code, {void Function()? releaseProbe}) {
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
