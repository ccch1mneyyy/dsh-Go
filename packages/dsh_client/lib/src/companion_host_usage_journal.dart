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
    final imported = <(String, Object?)>{};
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
        Iterable<Row> savedRows;
        try {
          savedRows = journal.select('SELECT * FROM $table WHERE archive_id=? ORDER BY rowid', [archiveId]);
        } on SqliteException catch (error) {
          if (error.resultCode != SqlError.SQLITE_CORRUPT && error.resultCode != SqlError.SQLITE_NOTADB) {
            rethrow;
          }
          unreadable ??= error;
          savedRows = _readableUsageRows(journal, table).where((row) => row['archive_id'] == archiveId);
        }
        for (final saved in savedRows) {
          try {
            if (_importSavedHostUsage(archiveId, saved, timed: table == 'observed_host_usage')) changed = true;
            imported.add((table, saved['checksum']));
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
          File(path).lastModifiedSync();
        } on PathNotFoundException {
          continue;
        } on FileSystemException {
          return (changed: changed, ready: false);
        }
      }
      ready = false;
      imported.clear();
      _withHostUsageJournal(replay, create: false, path: path, imported: imported, onIsolated: () => ready = true);
    }
    return (changed: changed, ready: ready);
  }

  bool _importSavedHostUsage(Object? archiveId, Row saved, {required bool timed}) {
    final row = _journalHostUsage(saved, timed: timed);
    if (row == null || saved['archive_id'] != archiveId) throw const FormatException('Invalid saved Host usage observation');
    return importHostChatUsage(deliveryId: row.id, snapshot: row.snapshot, observedAtMs: row.observed);
  }

  bool _withHostUsageJournal(void Function(Database) action, {
    required bool create,
    String? path,
    void Function()? onIsolated,
    Set<(String, Object?)> imported = const {},
  }) {
    if (_mainFile.isEmpty) return false;
    final file = path ?? '$_mainFile.host-usage.sqlite';
    Database? journal, guard;
    try {
      journal = sqlite3.open(file, mode: create ? OpenMode.readWriteCreate : OpenMode.readWrite);
      if (create) guard = _usageWriterGuard(file);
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
        journal?.config.setIntConfig(_noCheckpointOnClose, 1);
        journal?.close();
        journal = null;
        guard?.close();
        guard = null;
        if (_isolateUnreadableUsageJournal(file, error.resultCode, imported: imported)) onIsolated?.call();
      } else {
        log('Host usage journal failed with SQLite code ${error.extendedResultCode}', name: 'companion.usage');
      }
      // Permanent write failures still belong to the caller.
      if (create) rethrow;
      return false;
    } finally {
      journal?.close();
      guard?.close();
    }
  }

  bool _isolateUnreadableUsageJournal(String path, int code, {
    bool originals = false, Set<(String, Object?)> imported = const {}, Set<(String, Object?)> expired = const {},
  }) {
    // An original replay also writes to the main archive. Verify the side
    // independently, and leave it with a peer that still has a write transaction.
    final mixed = path.endsWith('.screen-usage.sqlite');
    if (mixed) _settledDamagedCopies.addAll(imported);
    final consumed = mixed ? {..._settledDamagedCopies, ...expired} : imported;
    Database? recovery;
    Database? probe;
    var locked = false;
    ResultSet? usageTables;
    try {
      // The pathname must still refer to the damaged journal after a Windows
      // sharing violation makes us close our own probe. Only recovery takes
      // this guard exclusively. SQLite releases it even if the recovering process dies.
      try {
        recovery = sqlite3.open('$path.recovery-lock');
        recovery.execute('BEGIN EXCLUSIVE');
      } on SqliteException {
        return false;
      }
      try {
        probe = sqlite3.open(path, mode: OpenMode.readWrite);
        probe.config.setIntConfig(_noCheckpointOnClose, 1);
        probe.execute('PRAGMA locking_mode=EXCLUSIVE');
        probe.execute('BEGIN EXCLUSIVE');
        locked = true;
        usageTables = probe.select("""SELECT name FROM sqlite_schema WHERE type='table' AND name IN
          ('receipts','confirmed_receipts','unsent_receipts','host_chat_snapshots','observed_host_usage',
           'wording_receipts','maintenance_receipts','maintenance_unsent_receipts')""");
        if (mixed) {
          final tables = probe.select("""SELECT name FROM sqlite_schema WHERE type='table' AND name IN
            ('shown_screen_lines','completed_chat_replies','confirmed_host_replies','original_receipt_order')""");
          var damagedOriginal = false;
          for (final row in tables) {
            final table = row['name'] as String;
            try {
              if (probe.select("PRAGMA quick_check('$table')").first.values.single != 'ok') {
                damagedOriginal = true;
              }
              if (table != 'original_receipt_order' && _hasVerifiedOriginal(probe, table, archiveId, consumed)) {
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
          if (mixed) _settledDamagedCopies.clear();
          return false;
        }
      } on SqliteException catch (error) {
        if (error.resultCode != SqlError.SQLITE_CORRUPT && error.resultCode != SqlError.SQLITE_NOTADB) return false;
        // A writer can hold RESERVED before its first page write creates a journal.
        if (!locked && !Platform.isWindows) {
          probe?.close();
          probe = _claimDamagedJournal(path);
          if (probe == null) return false;
        }
      }
      // Either recovery route can get here first in a mixed journal. A row
      // owned by the other route still needs its ordinary replay opportunity.
      if (usageTables != null) {
        for (final row in usageTables) {
          try {
            if (_hasVerifiedUsageRow(probe!, row['name'] as String, archiveId, consumed)) {
              return false;
            }
          } on SqliteException catch (error) {
            if (error.resultCode != SqlError.SQLITE_CORRUPT && error.resultCode != SqlError.SQLITE_NOTADB) {
              return false;
            }
          }
        }
      }
      // Keep the recovery guard exclusive across both rename attempts.
      final moved = _moveUnreadableUsageJournal(path, code, primaryFirst: Platform.isWindows && !locked, releaseProbe: () {
        probe?.close();
        probe = null;
      });
      if (moved && mixed) _settledDamagedCopies.clear();
      return moved;
    } finally {
      probe?.close();
      recovery?.close();
    }
  }

  bool _moveUnreadableUsageJournal(String path, int code, {bool primaryFirst = false, void Function()? releaseProbe}) {
    final aside = '$path.unreadable-${uuidV4()}';
    log('Isolating unreadable usage journal (SQLite $code)', name: 'companion.usage');
    final moved = <String>[];
    try {
      // Keep the database and any existing journal companions together, including rollback mode.
      // With an unreadable Windows header let an active handle reject the
      // primary rename before touching any companion files.
      final members = primaryFirst ? ['', '-journal', '-wal', '-shm'] : ['-journal', '-wal', '-shm', ''];
      for (final suffix in members) {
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
        return _moveUnreadableUsageJournal(path, code, primaryFirst: primaryFirst);
      }
      log('Could not move unreadable usage journal (SQLite $code)', name: 'companion.usage');
      return false;
    }
  }
}
