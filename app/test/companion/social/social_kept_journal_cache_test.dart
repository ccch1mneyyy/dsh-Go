import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/companion/social/social_store.dart';
import 'package:dsh_app/companion/social/social_types.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

const _own = SocialCard(fishId: 'me', fishName: '小蓝', ownerAlias: '岛主', tags: ['茶']);
const _peer = SocialCard(fishId: 'friend', fishName: '小鲸', ownerAlias: '屋主', tags: ['云']);
final _at = DateTime(2026, 12, 10, 10);
const _first = 'received.friend.visit-0';

VisitPostcard _post(int number, {bool kept = true, String report = '原来的回忆。'}) => VisitPostcard(
  id: 'visit-$number',
  kind: PostcardKind.received,
  guest: _peer,
  host: _own,
  at: _at.add(Duration(seconds: number)),
  report: report,
  guestGift: '茶',
  hostGift: '石子',
  kept: kept,
  transcript: const [
    VisitLine(VisitSpeaker.guest, '来喝杯茶吧。'),
    VisitLine(VisitSpeaker.host, '窗边的云很漂亮。'),
  ],
);

// Counts bytes in actual returned data cells, not inferred query text. Missing
// operations fail loudly: a future prepare/iterate path cannot bypass counting.
class _ObservedDatabase implements Database {
  _ObservedDatabase(this.inner);
  final Database inner;
  int bodyRows = 0;
  int bodyBytes = 0;
  int bodyReads = 0;
  void Function(ResultSet result)? afterSelect;
  void Function(String sql)? afterExecute;

  void resetCounts() {
    bodyRows = 0;
    bodyBytes = 0;
    bodyReads = 0;
  }

  @override
  ResultSet select(String sql, [List<Object?> parameters = const []]) {
    final result = inner.select(sql, parameters);
    final dataIndex = result.columnNames.indexOf('data');
    if (dataIndex >= 0 && result.isNotEmpty) {
      bodyReads++;
      for (final values in result.rows) {
        final data = values[dataIndex];
        if (data is String) {
          bodyRows++;
          bodyBytes += utf8.encode(data).length;
        }
      }
    }
    afterSelect?.call(result);
    return result;
  }

  @override
  void execute(String sql, [List<Object?> parameters = const []]) {
    inner.execute(sql, parameters);
    afterExecute?.call(sql);
  }

  @override
  int get userVersion => inner.userVersion;
  @override
  set userVersion(int value) => inner.userVersion = value;
  @override
  int get updatedRows => inner.updatedRows;
  @override
  bool get autocommit => inner.autocommit;
  @override
  void close() => inner.close();
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('Unobserved database operation: ${invocation.memberName}');
}

void _replaceBody(Database writer) {
  writer.execute('BEGIN IMMEDIATE');
  final encoded = writer.select('SELECT data FROM postcards WHERE id=?', [_first]).single['data'] as String;
  final body = jsonDecode(encoded) as Map<String, dynamic>;
  body['report'] = '外部连接写入的新回忆。';
  writer.execute('UPDATE postcards SET data=?,at=?,seen=1,kept=1 WHERE id=?', [
    jsonEncode(body),
    _at.add(const Duration(days: 1)).millisecondsSinceEpoch,
    _first,
  ]);
  writer.execute('UPDATE settings SET hidden=1');
  writer.execute('COMMIT');
}

List<Object> _projection(CompanionSocialState state) {
  final card = state.postcards.single;
  return [state.hidden, card.report, card.read, card.kept, card.at.millisecondsSinceEpoch];
}

List<Object> get _old => [false, '原来的回忆。', false, false, _at.millisecondsSinceEpoch];
List<Object> get _new => [
  true,
  '外部连接写入的新回忆。',
  true,
  true,
  _at.add(const Duration(days: 1)).millisecondsSinceEpoch,
];

void main() {
  test('warm journal changes return no unchanged postcard body bytes', () {
    final counted = _ObservedDatabase(sqlite3.openInMemory());
    final store = SocialStore(counted);
    addTearDown(store.close);
    store.addNeighbor(_peer, {'updatedAtMs': 1}, _at);
    for (var i = 0; i < 128; i++) {
      expect(store.receivePostcard(_post(i, kept: i != 0)), isTrue);
    }
    counted.resetCounts();
    final cold = store.snapshot(_at);
    expect(cold.postcards, hasLength(128));
    expect(counted.bodyRows, 128);
    expect(counted.bodyReads, 1, reason: 'Cold loading must remain a batch operation.');
    expect(counted.bodyBytes, greaterThan(0));
    final coldBytes = counted.bodyBytes;

    counted.resetCounts();
    store.markRead(_first);
    store.keepPostcard(_first);
    store.setSharePulse(false);
    final warm = store.snapshot(_at);
    final changed = warm.postcards.singleWhere((card) => card.id == _first);
    expect(warm.postcards.map((card) => card.id), cold.postcards.map((card) => card.id));
    expect((changed.read, changed.kept, warm.sharePulse), (true, true, false));
    print(jsonEncode({'cold_body_bytes': coldBytes, 'warm_body_bytes': counted.bodyBytes}));
    expect(counted.bodyRows, 0);
    expect(counted.bodyBytes, 0);

    counted.resetCounts();
    store.receivePostcard(_post(128));
    final added = store.snapshot(_at);
    expect(added.postcards, hasLength(129));
    expect(added.postcards.first.id, 'received.friend.visit-128');
    expect(counted.bodyRows, 1);
    expect(counted.bodyReads, 1);
  });

  test('changing an old snapshot list cannot alter the next journal snapshot', () {
    final store = SocialStore(sqlite3.openInMemory());
    addTearDown(store.close);
    store.addNeighbor(_peer, {'updatedAtMs': 1}, _at);
    store.receivePostcard(_post(0));
    final first = store.snapshot(_at).postcards.single;
    first.guest.tags.add('仅调用者改动');
    first.host.tags.clear();
    first.transcript.clear();
    final next = store.snapshot(_at).postcards.single;
    expect(next.guest.tags, ['云']);
    expect(next.host.tags, ['茶']);
    expect(next.transcript.map((line) => line.text), ['来喝杯茶吧。', '窗边的云很漂亮。']);
  });

  for (final phase in ['begin', 'version', 'settings', 'commit']) {
    test('another connection commits at $phase without mixing journal snapshots', () {
      final folder = Directory.systemTemp.createTempSync('social-journal-race-');
      final raw = sqlite3.open('${folder.path}/social.sqlite');
      expect(raw.select('PRAGMA journal_mode=WAL').single.values.single, 'wal');
      final counted = _ObservedDatabase(raw);
      final store = SocialStore(counted);
      store.addNeighbor(_peer, {'updatedAtMs': 1}, _at);
      store.receivePostcard(_post(0, kept: false));
      expect(_projection(store.snapshot(_at)), _old);
      final writer = sqlite3.open('${folder.path}/social.sqlite');
      var fired = false;
      void change() {
        if (fired) return;
        fired = true;
        _replaceBody(writer);
      }

      counted.afterExecute = (sql) {
        if (phase == 'begin' && sql.trim().toUpperCase() == 'BEGIN') change();
        if (phase == 'commit' && sql.trim().toUpperCase() == 'COMMIT') change();
      };
      counted.afterSelect = (result) {
        if (phase == 'version' && result.columnNames.contains('data_version')) change();
        if (phase == 'settings' && result.columnNames.contains('pace') && result.columnNames.contains('pulse')) change();
      };
      try {
        final current = _projection(store.snapshot(_at));
        expect(fired, isTrue, reason: 'The intended real two-connection boundary must have been reached.');
        if (phase == 'begin') {
          expect(current, _new);
        } else if (phase == 'settings' || phase == 'commit') {
          expect(current, _old);
        } else {
          // The actual engine decides if the first PRAGMA is already an anchor.
          expect(current, anyOf(equals(_old), equals(_new)));
        }
        expect(_projection(store.snapshot(_at)), _new);
      } finally {
        counted.afterSelect = null;
        counted.afterExecute = null;
        writer.close();
        store.close();
        folder.deleteSync(recursive: true);
      }
    });
  }

  test('same-id body replacement and SQLite restore refresh a warm journal', () async {
    final folder = Directory.systemTemp.createTempSync('social-journal-restore-');
    final counted = _ObservedDatabase(sqlite3.open('${folder.path}/social.sqlite'));
    final store = SocialStore(counted);
    final writer = sqlite3.open('${folder.path}/social.sqlite');
    final restoreDb = sqlite3.openInMemory();
    final restored = SocialStore(restoreDb);
    try {
      store.addNeighbor(_peer, {'updatedAtMs': 1}, _at);
      store.receivePostcard(_post(0, kept: false));
      expect(_projection(store.snapshot(_at)), _old);
      _replaceBody(writer);
      expect(_projection(store.snapshot(_at)), _new);

      restored.addNeighbor(_peer, {'updatedAtMs': 1}, _at);
      restored.receivePostcard(_post(0, report: '从合法 SQLite 备份恢复的正文。'));
      await restoreDb.backup(writer).drain<void>();
      final afterRestore = store.snapshot(_at);
      expect(afterRestore.hidden, isFalse);
      expect(afterRestore.postcards.single.report, '从合法 SQLite 备份恢复的正文。');
      expect(afterRestore.postcards.single.read, isFalse);
    } finally {
      restored.close();
      writer.close();
      store.close();
      folder.deleteSync(recursive: true);
    }
  });
}
