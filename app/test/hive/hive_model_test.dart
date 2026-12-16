// What the pages are told, out of what the Hosts tell.
import 'package:dsh_app/state/hive_state.dart';
import 'package:dsh_app/l10n/gen/app_localizations.dart';
import 'package:dsh_app/ui/hive/hive_bits.dart';
import 'package:dsh_app/ui/hive/hive_doing.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../chat/support/harness.dart';
import 'hive_sample.dart';

void main() {
  setUpAll(loadTestFonts);

  test('a cell for every agent, and one more for each further session at work', () {
    final model = HiveModel.of(hiveSample());
    final pc = model.cells.values.where((cell) => cell.device == 1).toList();
    expect(pc.map((cell) => cell.agent), ['claude', 'codex', 'dsh', 'dsh', 'acp:agy']);
    expect((model.agents, model.busy), (6, 2));
    final [first, second] = pc.where((cell) => cell.agent == 'dsh').toList();
    expect((first.busy, first.waiting, first.task?.title), (true, false, '改接口超时'));
    expect((second.busy, second.waiting, second.task?.title), (false, true, '选签名密钥'));
    final codex = pc[1];
    expect((codex.task?.title, codex.task?.step, codex.room), ('补登录测试', 3, 'r1'));
    expect(model.matesOf(codex.id), {HiveCell.you, pc[0].id, first.id});
  });

  test('what happened reads in order, each thing at its cell', () {
    final model = HiveModel.of(hiveSample()), events = model.events;
    expect([for (final event in events) event.time], [for (final event in events) event.time]..sort());
    final last = events.last;
    expect((last.kind, last.ask, last.text), (HiveEventKind.say, true, '锁放在 submit 里，还是放在按钮上？'));
    expect(model.cells[last.to.single]!.agent, 'claude');
    final opening = events.first;
    expect((opening.from, opening.all, opening.to.length), (HiveCell.you, true, 3));
    final found = events.firstWhere((event) => event.text.startsWith('找到了'));
    expect(found.headline, '找到了：连点两次会发出两个请求。');
    final reply = events.lastWhere((event) => event.about == 'a2');
    expect((reply.ask, reply.headline), (false, '好，我这边一起改。'));
    expect(events.where((event) => event.kind == HiveEventKind.need).single.text, '这次用哪一把签名密钥？');
  });

  test('an earlier moment shows what was in hand then, and nothing from later', () {
    final model = HiveModel.of(hiveSample(), until: hiveNow - 45 * 60000);
    expect(model.rooms.single.view.title, '登录重构');
    expect(model.rooms.single.done, 0);
    expect(model.cells.values.where((cell) => cell.busy).map((cell) => cell.task!.title), ['找出重复提交', '改接口超时']);
    expect(model.events.every((event) => event.time <= hiveNow - 45 * 60000), isTrue);
    expect(model.cells.length, HiveModel.of(hiveSample()).cells.length, reason: 'the map keeps its shape');
  });

  test('what an agent does right now, in words', () {
    final model = HiveModel.of(hiveSample(more: 1));
    String? at(String agent) =>
        switch (model.cells.values.firstWhere((cell) => cell.device == 1 && cell.agent == agent).doing) {
          final doing? => hiveDoingText(doing),
          null => null,
        };
    expect((at('codex'), at('dsh'), at('claude')), ('编辑 login_test.dart', '运行 flutter test test/api_test.dart', null));
    expect(hiveDoingShows((name: 'Read', args: {'file_path': 'a'}, title: null)), isFalse);
    expect(hiveDoingText((name: 'other', args: {}, title: 'list_agents')), isNotEmpty);
    expect(HiveModel.of(hiveSample(), until: hiveNow - 1).cells.values.every((cell) => cell.doing == null), isTrue);
  });

  test('a room with work left where nobody is at anything asks for a word', () {
    HiveModel at({bool busy = false}) {
      final log = RoomLog();
      for (final (at, body) in const [
        {
          'open': {'title': '三样东西', 'cwd': '/work'},
        },
        {
          'seat': {'id': 'codex', 'agent': 'codex', 'node': 'pc', 'label': 'Codex'},
        },
        {
          'add': {'id': 't1', 'title': '收货地址', 'steps': <String>[], 'needs': <String>[]},
        },
      ].indexed) {
        log.know(
          RoomRecord.fromJson({
            'id': '$at',
            'at': [at + 1, 'pc'],
            'time': hiveNow + at,
            'by': 'you',
            ...body,
          })!,
        );
      }
      return HiveModel.of([
        HiveSource(
          host: hiveSample().last.host,
          name: '电脑',
          phone: false,
          view: HiveHostView(
            id: 'pc',
            name: '电脑',
            agents: const [(id: 'codex', label: 'Codex')],
            sessions: [hiveSession('codex/1', room: 'r1', busy: busy)],
            rooms: {'r1': log},
            talk: const [],
          ),
        ),
      ]);
    }

    final still = at(), room = still.rooms.single, l10n = lookupL10n(const Locale('zh'));
    expect(still.stuck(room, room.last + 1000), isNull);
    expect(roomStatus(l10n, room, still, room.last + 100_000), ('停在「收货地址」', true));
    final busy = at(busy: true);
    expect(busy.stuck(busy.rooms.single, busy.rooms.single.last + 100_000), isNull);
  });

  test('on their own: each answer is its author\'s words, and nobody claims anything', () {
    final model = HiveModel.of(hiveSampleEach()), room = model.rooms.single;
    expect(room.view.tasks.values.map((task) => task.title), ['Claude 的看法', 'Codex 的看法', 'DSH 的看法']);
    expect(model.events.map((event) => event.kind).toSet(), {HiveEventKind.say});
    expect(model.events.last.headline, '同一类失败在三个地方长得不一样。');
    expect(roomStatus(lookupL10n(const Locale('zh')), room, model, hiveNow), ('DSH 还在想', false));
  });

  test('a room over two devices is one room, its members each where they are', () {
    final model = HiveModel.of(hiveSampleAcross()), room = model.rooms.single;
    expect(room.spread, isTrue);
    expect(room.places, {'claude': '书房电脑', 'codex': '书房电脑', 'dsh': '这台手机'});
    expect(
      {for (final seat in room.cells.entries) seat.key: model.cells[seat.value]?.device},
      {'you': 0, 'claude': 1, 'codex': 1, 'dsh': 0},
    );
    final across = model.events.firstWhere((event) => event.text.startsWith('手机上的系统'));
    expect((model.cells[across.from]!.device, model.cells[across.to.single]!.device), (1, 0));
    expect(room.away, isEmpty);

    final alone = HiveModel.of(hiveSampleAcross(away: true)).rooms.single;
    expect(alone.away.map((seat) => seat.id), ['dsh']);
    final left = HiveModel.of(hiveSampleAcross(away: true));
    expect(left.cells.values.map((cell) => cell.device), everyElement(isNonNegative));
    final said = left.events.firstWhere((event) => event.text.startsWith('装好了'));
    expect((left.who(said.from)?.name, left.placeOf(left.who(said.from)!)), ('DSH', null));
    expect(roomStatus(lookupL10n(const Locale('zh')), room, model, hiveNow), ('Codex 6 分钟没动静了', true));
  });

  test('who waits for a permission in its own conversation is told apart from a decision', () {
    final model = HiveModel.of(hiveSample(more: 4));
    expect(model.heldUp(model.room('r1')!).map((cell) => cell.agent), ['claude']);
    expect(model.heldUp(model.room('r2')!), isEmpty, reason: 'that one asked in the room');
  });

  test('a member goes by its own name, in the room and as a cell; its agent keeps its own elsewhere', () {
    final model = HiveModel.of(hiveSample(named: true)), room = model.room('r1')!;
    expect(room.view.seats.values.map(hiveSeatName), ['洋槐', '椴树', '枇杷']);
    expect([for (final seat in room.view.seats.keys) model.cells[room.cells[seat]]!.name], ['洋槐', '椴树', '枇杷']);
    expect(model.room('r2')!.view.seats.values.map(hiveSeatName), ['DSH', 'Antigravity']);
  });

  test('who cannot go on says so', () {
    final event = HiveModel.of(hiveSample(more: 3)).events.singleWhere((event) => event.kind == HiveEventKind.trouble);
    expect((event.from, event.text, event.to.length), ('ssh:pc/codex', '额度用完了', 0));
  });

  test('agents nobody has spoken to are there, at rest', () {
    final model = HiveModel.of(hiveSample(quiet: true));
    expect((model.agents, model.busy, model.rooms.length, model.events.length), (4, 0, 0, 0));
    expect(model.cells.values.every((cell) => !cell.waiting && cell.task == null), isTrue);
    expect(HiveModel.of(const []).cells.keys, [HiveCell.you]);
  });

  test('a seat whose session is gone stays on its agent', () {
    final sources = hiveSample(), pc = sources[1];
    final model = HiveModel.of([
      sources[0],
      HiveSource(
        host: pc.host,
        name: pc.name,
        phone: false,
        view: HiveHostView(
          id: 'pc',
          name: 'pc',
          agents: pc.view.agents,
          sessions: const [],
          rooms: pc.view.rooms,
          talk: const [],
        ),
      ),
    ]);
    final codex = model.cells.values.singleWhere((cell) => cell.agent == 'codex');
    expect((codex.session, codex.busy, codex.task?.title), (null, false, '补登录测试'));
  });
}
