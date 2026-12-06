part of 'companion_memory_store.dart';

/// Everything captured by the phone when the display acknowledged this line.
typedef CompanionShownScreenLine = ({
  ({String id, int cutoff}) history, String id, String sessionId, String? characterId, String? hostKey,
  String words, int saidAtUtc, int offsetMinutes, String? saw, String? appLabel,
});

extension CompanionShownScreenStore on CompanionMemoryStore {
  MemoryRow saveShownScreenOriginal(CompanionShownScreenLine line) => submitMessage(
    id: line.id, sessionId: line.sessionId, characterId: line.characterId, sourceHostKey: line.hostKey,
    expectedScreenHistory: line.history, role: 'assistant', text: line.words, saidAtUtc: line.saidAtUtc,
    offsetMinutes: line.offsetMinutes, screenSaw: line.saw, screenAppLabel: line.appLabel,
  );

  bool deferShownScreenOriginal(CompanionShownScreenLine line) => _withScreenUsageJournal(create: true, (journal) {
    journal.execute('''CREATE TABLE IF NOT EXISTS shown_screen_lines (
      archive_id TEXT NOT NULL, source_id TEXT NOT NULL, cutoff INTEGER NOT NULL,
      session_id TEXT NOT NULL, character_id TEXT, host_key TEXT, words TEXT NOT NULL,
      said_at INTEGER NOT NULL, offset_minutes INTEGER NOT NULL, saw TEXT, app_label TEXT,
      checksum TEXT NOT NULL, PRIMARY KEY(archive_id,source_id)
    )''');
    final fields = [line.history.id, line.id, line.history.cutoff, line.sessionId, line.characterId,
      line.hostKey, line.words, line.saidAtUtc, line.offsetMinutes, line.saw, line.appLabel];
    journal.execute('INSERT OR IGNORE INTO shown_screen_lines VALUES(?,?,?,?,?,?,?,?,?,?,?,?)',
      [...fields, _screenUsageChecksum(fields)]);
  });

  void discardShownScreenReceipt(CompanionShownScreenLine line) {
    _withScreenUsageJournal(create: false, (journal) {
      journal.execute('PRAGMA secure_delete=ON');
      journal.execute('DELETE FROM shown_screen_lines WHERE archive_id=? AND source_id=?', [line.history.id, line.id]);
    });
  }

  void _recoverShownScreenLines() {
    // Recovery itself submits sources through the same transaction entry.
    _shownScreenRecoveryLocked = false;
    _withScreenUsageJournal(create: false, onLocked: () => _shownScreenRecoveryLocked = true, (journal) {
      if (journal.select("SELECT 1 FROM sqlite_master WHERE type='table' AND name='shown_screen_lines'").isEmpty) return;
      journal.execute('PRAGMA secure_delete=ON');
      final archiveId = archive['id']! as String;
      for (final row in journal.select('SELECT * FROM shown_screen_lines WHERE archive_id=? ORDER BY rowid', [archiveId])) {
        final fields = [row['archive_id'], row['source_id'], row['cutoff'], row['session_id'], row['character_id'],
          row['host_key'], row['words'], row['said_at'], row['offset_minutes'], row['saw'], row['app_label']];
        if (fields case [String _, final String id, final int cutoff, final String session, final String? role,
            final String? host, final String words, final int at, final int offset, final String? saw,
            final String? label] when id.startsWith('screen:') && _screenUsageChecksum(fields) == row['checksum']) {
          try {
            saveShownScreenOriginal((history: (id: archiveId, cutoff: cutoff), id: id, sessionId: session,
              characterId: role, hostKey: host, words: words, saidAtUtc: at, offsetMinutes: offset, saw: saw, appLabel: label));
          } on DshRemoteException catch (error) {
            // A control, correction, or tombstone committed since display wins.
            if (error.code != 'companion/conflict' && error.code != 'companion/deleted-source' &&
                error.code != 'companion/invalid-request') {
              rethrow;
            }
          }
          journal.execute('DELETE FROM shown_screen_lines WHERE archive_id=? AND source_id=? AND checksum=?',
            [archiveId, id, row['checksum']]);
        }
      }
    });
  }
}
