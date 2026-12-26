import 'dart:convert';

import 'package:dsh_tavern/dsh_tavern.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

List<Object?> _fields(TavernTreeNode n) => [
  n.nodeId,
  n.parentId,
  n.role,
  n.speaker,
  n.preview,
  n.at,
  n.isCurrentPath,
  n.siblingIndex,
  n.siblingCount,
  n.hidden,
  n.branchName,
  n.speakerCharacterId,
];

/// Independent reference with the old full-row reader. Only this test needs
/// the historical documents to prove the narrow projection is equivalent.
List<List<Object?>> _fullRowReference(ChatStore store, String chat) {
  final nodes = store.allNodes(chat);
  final byId = {for (final node in nodes) node.message.nodeId: node};
  final currentPath = <String>{};
  var id = store.chat(chat).currentLeafId;
  while (id != null) {
    final node = byId[id];
    if (node == null || !currentPath.add(id)) throw StateError('disconnected path');
    id = node.message.parentId;
  }
  String? label(StoredNode node) {
    final own = node.extra['dshgo'];
    final value = own is Map<String, Object?> ? own['branchName'] : null;
    return value is String ? value : null;
  }

  return [
    for (final n in nodes)
      [
        n.message.nodeId,
        n.message.parentId,
        n.message.role,
        n.message.speaker,
        String.fromCharCodes(n.message.text.runes.take(64)),
        n.message.at,
        currentPath.contains(n.message.nodeId),
        n.message.siblingIndex,
        n.message.siblingCount,
        n.message.hidden,
        label(n),
        n.message.speakerCharacterId,
      ],
  ];
}

void main() {
  late Database db;
  late ChatStore store;
  setUp(() {
    db = sqlite3.openInMemory();
    store = ChatStore.fromDatabase(db);
  });
  tearDown(() async => store.close());

  test('tree projection matches every old field without changing retained evidence', () {
    final chat = store.createChat(characterId: 'character');
    final foreign = store.createChat(characterId: 'foreign');
    final root = store
        .append(
          chat,
          parentId: null,
          role: TavernRole.user,
          speaker: '\ufeffUser',
          text: '\ufeff\u0001😀\u0000尾${List.filled(70, '海').join()}',
        )
        .nodeId;
    final evidence = TavernTurnInspection(
      chatId: chat,
      nodeId: 'labeled',
      contextNodeId: root,
      generationType: 'normal',
      startedAt: DateTime.utc(2026, 1, 1),
      status: TavernInspectionStatus.completed,
      reportedUsage: const TavernUsage(
        promptTokens: 42,
        cacheHitTokens: 30,
        completionTokens: 9,
        model: 'local-fixture',
      ),
      worldInfo: {'opaque': List.filled(128 * 1024, '字').join()},
    ).toJson();
    final labeled = store
        .append(
          chat,
          id: 'labeled',
          parentId: root,
          role: TavernRole.character,
          speaker: '🦉',
          speakerCharacterId: 'character',
          text: 'old reply',
          hidden: true,
          extra: {
            'dshgo': {'branchName': '\ufeff\u0001😀\u0000名\r\n', 'inspection': evidence},
            'foreign': {'unknown': 'keep'},
          },
          original: {'old': List.filled(1024, 'original').join()},
        )
        .nodeId;
    final alternate = store
        .append(
          chat,
          parentId: root,
          role: TavernRole.character,
          speaker: 'Other',
          text: 'alternate',
          extra: {
            'dshgo': {'branchName': 3},
          },
        )
        .nodeId;
    store.append(
      chat,
      parentId: labeled,
      role: TavernRole.user,
      speaker: 'User',
      text: 'inactive child',
      makeCurrent: false,
      extra: {
        'dshgo': {'branchName': ''},
      },
    );
    final removed = store
        .append(
          chat,
          parentId: root,
          role: TavernRole.character,
          speaker: 'Removed',
          text: 'removed',
          makeCurrent: false,
        )
        .nodeId;
    store.append(foreign, parentId: null, role: TavernRole.character, speaker: 'Foreign', text: 'not in this chat');
    final token = store.softDeleteFrom(chat, removed);
    final before = db
        .select('SELECT id,extra,original,reported_usage FROM nodes ORDER BY seq')
        .map((r) => r.values.toList())
        .toList();
    expect(store.tree(chat).map(_fields).toList(), _fullRowReference(store, chat));
    expect(store.tree(chat).singleWhere((n) => n.nodeId == labeled).branchName, '\ufeff\u0001😀\u0000名\r\n');
    expect(store.tree(chat).singleWhere((n) => n.nodeId == alternate).branchName, isNull);
    expect(store.tree(chat).singleWhere((n) => n.nodeId == root).preview.runes.length, 64);
    expect(store.tree(chat).singleWhere((n) => n.nodeId == root).preview, contains('\u0000尾'));
    expect(store.tree(chat).any((n) => n.nodeId == removed), isFalse);
    expect(
      db
          .select('SELECT id,extra,original,reported_usage FROM nodes ORDER BY seq')
          .map((r) => r.values.toList())
          .toList(),
      before,
    );
    expect(store.rawNodeExtra(chat, labeled)['dshgo'], containsPair('inspection', evidence));
    expect(store.undoDeleteFrom(chat, token), isTrue);
    expect(store.tree(chat).map(_fields).toList(), _fullRowReference(store, chat));
    store.beginStreamingWrites();
    try {
      store.writeStreamingBody(chat, labeled, text: '', reasoning: 'separate large reasoning');
      expect(store.tree(chat).singleWhere((n) => n.nodeId == labeled).preview, '');
      expect(store.tree(chat).map(_fields).toList(), _fullRowReference(store, chat));
      expect(store.rawNodeExtra(chat, labeled)['dshgo'], containsPair('inspection', evidence));
    } finally {
      store.endStreamingWrites();
    }
  });

  test('Dart-written extra beyond SQLite JSON nesting limit preserves branch name', () {
    final chat = store.createChat(characterId: 'card');
    Object? deep = 'synthetic';
    for (var i = 0; i < 1001; i++) {
      deep = [deep];
    }
    final node = store.append(
      chat,
      parentId: null,
      role: TavernRole.character,
      speaker: 'A',
      text: 'old',
      extra: {
        'dshgo': {'branchName': 'deep label', 'unknown': deep},
      },
    );
    final sql = db.select('SELECT extra,json_valid(extra) AS sqlite_valid FROM nodes WHERE id=?', [node.nodeId]).single;
    expect(sql['sqlite_valid'], 0);
    expect(store.tree(chat).single.branchName, 'deep label');
    expect(store.tree(chat).map(_fields).toList(), _fullRowReference(store, chat));
    expect(db.select('SELECT extra FROM nodes WHERE id=?', [node.nodeId]).single['extra'], sql['extra']);
    expect(jsonEncode(store.rawNodeExtra(chat, node.nodeId)), sql['extra']);
  });

  test('JSON-escaped isolated UTF-16 code units survive projection', () {
    final chat = store.createChat(characterId: 'card');
    final label = '\ufeff${String.fromCharCode(0xd800)}middle${String.fromCharCode(0xdc00)}';
    final node = store.append(
      chat,
      parentId: null,
      role: TavernRole.character,
      speaker: 'A',
      text: 'root',
      extra: {
        'dshgo': {'branchName': label},
      },
    );
    final expected = (store.rawNodeExtra(chat, node.nodeId)['dshgo']! as Map<String, Object?>)['branchName'] as String;
    expect(store.tree(chat).single.branchName!.codeUnits, expected.codeUnits);
    expect(store.tree(chat).map(_fields).toList(), _fullRowReference(store, chat));
  });

  test('missing chat or a cyclic selected ancestry remains an error', () {
    final chat = store.createChat(characterId: 'card');
    final node = store.append(chat, parentId: null, role: TavernRole.character, speaker: 'A', text: 'root');
    expect(() => store.tree('missing'), throwsStateError);
    db.execute('UPDATE nodes SET parent_id=? WHERE id=?', [node.nodeId, node.nodeId]);
    expect(() => store.tree(chat), throwsStateError);
  });
}
