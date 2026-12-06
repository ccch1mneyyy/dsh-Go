import 'dart:io';

import 'package:dsh_client/companion.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void _charge(CompanionMemoryStore owner, String turn) {
  final id = owner.reserveAgentMaintenanceRequest(
    turnId: turn, provider: 'deepseek', model: 'deepseek-flash', inputTokens: 6, outputTokens: 6,
  )!;
  owner.markRequestSent(id);
  owner.recordUsage(id, {'input_uncached': 6, 'input_cache_read': 0, 'input_cache_write': 0, 'output_tokens': 6});
  owner.finishRequest(id, terminal: 'complete');
}

void main() {
  test('organize can retain its turn when even a new call receipt exceeds the page limit', () {
    final directory = Directory.systemTemp.createTempSync('organize-capacity-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final path = '${directory.path}/archive.sqlite';
    final start = DateTime.utc(2026, 11, 21, 1).millisecondsSinceEpoch;
    final database = sqlite3.open(path);
    final store = CompanionMemoryStore(database, nowMilliseconds: () => start);
    store.submitMessage(
      id: 'source', sessionId: store.lightSessionId, text: '渡口在旧楼东边。',
      saidAtUtc: start - Duration.millisecondsPerDay, offsetMinutes: 480,
    );
    MemoryRow? next(CompanionMemoryStore owner) =>
        owner.nextAgentMaintenance(kind: 'organize', offsetMinutes: 480, estimateTokens: (_) => 1);
    String begin(CompanionMemoryStore owner, MemoryRow claim) =>
        owner.beginAgentMaintenance(kind: 'organize', claimId: claim['id'] as String)['id'] as String;
    final claim = next(store)!;
    final turn = begin(store, claim);
    _charge(store, turn);
    // Fill the call table with normal read receipts. The failing write and
    // its recovery metadata both need an additional page in this database.
    final pages = database.select('PRAGMA page_count').single.values.single as int;
    database.execute('PRAGMA max_page_count=$pages');
    var reachedLimit = false;
    for (var i = 0; i < 1000; i++) {
      try {
        store.applyAgentMemoryTool(
          turnId: turn, callId: 'provider-receipt-loading-only-$i', toolName: 'recall', input: {'query': '渡口'},
        );
      } on SqliteException catch (error) {
        expect(error.resultCode, SqlError.SQLITE_FULL);
        reachedLimit = true;
        break;
      }
    }
    expect(reachedLimit, isTrue);
    const diary = {'text': '今天提到了渡口的方向。', 'sources': ['source']};
    expect(
      () => store.applyAgentMemoryTool(
        turnId: turn, callId: 'provider-receipt-missing-diary-0001', toolName: 'diary', input: diary,
      ),
      throwsA(isA<SqliteException>().having((error) => error.resultCode, 'resultCode', SqlError.SQLITE_FULL)),
    );
    expect(store.cards(), isEmpty);
    store.finishAgentMaintenance(turnId: turn, complete: true);
    store.close();

    final cold = CompanionMemoryStore(sqlite3.open(path), nowMilliseconds: () => start + Duration.millisecondsPerDay);
    addTearDown(cold.close);
    final recovered = next(cold);
    expect(recovered?['id'], claim['id']);
    final sameTurn = begin(cold, recovered!);
    expect(sameTurn, turn);
    _charge(cold, sameTurn);
    expect(cold.applyAgentMemoryTool(turnId: sameTurn, callId: 'next-day', toolName: 'diary', input: diary).applied, isTrue);
    cold.finishAgentMaintenance(turnId: sameTurn, complete: true);
    expect(cold.cards().single['text'], diary['text']);
    expect(cold.requests().map((row) => [row['terminal'], row['input_uncached']]), [
      ['complete', 6], ['complete', 6],
    ]);
  });
  for (final legacy in [false, true]) {
    for (final kind in ['same', 'cancel', 'pin']) {
      test('organize replays a reference only at its captured revision ($kind, legacy: $legacy)', () {
        final dir = Directory.systemTemp.createTempSync('organize-proof-');
        addTearDown(() => dir.deleteSync(recursive: true));
        final path = '${dir.path}/archive.sqlite';
        var now = DateTime.utc(2026, 11, 21, 1).millisecondsSinceEpoch;
        var db = sqlite3.open(path);
        var store = CompanionMemoryStore(db, nowMilliseconds: () => now);
        store.submitMessage(
          id: 'meeting', sessionId: store.lightSessionId, text: '我明天要在码头碰面，我把纪念票压在蓝信封里。',
          saidAtUtc: now - Duration.millisecondsPerDay, offsetMinutes: 480,
        );
        String begin() {
          final claim = store.nextAgentMaintenance(kind: 'organize', offsetMinutes: 480, estimateTokens: (_) => 1)!;
          return store.beginAgentMaintenance(kind: 'organize', claimId: claim['id'] as String)['id'] as String;
        }
        final turn = begin();
        _charge(store, turn);
        CompanionAgentMemoryResult write(String id, String name, MemoryRow input) =>
            store.applyAgentMemoryTool(turnId: turn, callId: id, toolName: name, input: input);
        final plan = write('plan', 'remember', {'kind': 'episode', 'text': '我明天要在码头碰面。', 'source': 'meeting'}).targetId!;
        final input = {'text': '纪念票放在蓝信封中。', 'source': 'meeting', 'references': [plan]};
        final original = write('initial', 'remember', input).targetId!;
        db.execute('CREATE TABLE pressure(data BLOB)');
        db.execute("CREATE TEMP TRIGGER full_diary BEFORE INSERT ON memory_cards WHEN NEW.collection='diary' "
            'BEGIN INSERT INTO pressure VALUES(zeroblob(4194304)); END');
        final pages = db.select('PRAGMA page_count').single.values.single as int;
        db.execute('PRAGMA max_page_count=${pages + 12}');
        expect(
          () => write('daily', 'diary', {'text': '今天提到了码头。', 'sources': ['meeting']}),
          throwsA(isA<SqliteException>().having((error) => error.resultCode, 'resultCode', SqlError.SQLITE_FULL)),
        );
        if (kind == 'cancel') {
          expect(write('cancel', 'cancel', {'card': plan}).applied, isTrue);
        }
        store.finishAgentMaintenance(turnId: turn, complete: true);
        store.close();
        now += Duration.millisecondsPerDay + 1;
        db = sqlite3.open(path);
        if (legacy) {
          // This is the earlier candidate's call journal: it had no frozen
          // per-call reference table. Keep all its real cards and receipts.
          db.execute('DROP TABLE IF EXISTS memory_agent_organize_references');
        }
        store = CompanionMemoryStore(db, nowMilliseconds: () => now);
        addTearDown(store.close);
        if (kind == 'pin') {
          store.setPinned(id: plan, expectedRowRev: 1, pinned: true);
        }
        expect(begin(), turn);
        _charge(store, turn);
        // Pinning can update a stored card reference without invalidating the
        // parent. Read the current card just as a fresh recall grant would.
        final revision = store.cards().singleWhere((r) => r['id'] == plan)['row_rev'] as int;
        store.grantAgentCards(turnId: turn, cardRevisions: {plan: revision});
        final result = write('next-day', 'remember', input);
        expect(result.applied, isTrue);
        expect(result.replayed, kind == 'same');
        expect(result.targetId == original, kind == 'same');
        final ref = db.select('SELECT parent_row_rev FROM memory_card_references WHERE card_id=? AND parent_card_id=?',
            [result.targetId, plan]).single;
        expect(ref['parent_row_rev'], revision);
      });
    }
  }
}
