// What the pages are told, out of what the Hosts tell.
import 'package:dsh_app/state/hive_state.dart';
import 'package:dsh_client/dsh_client.dart';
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
