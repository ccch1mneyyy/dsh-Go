import 'dart:io';

import 'package:dsh_app/state/hive_room_cache.dart';
import 'package:dsh_app/state/hive_state.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_test/flutter_test.dart';

import 'hive_sample.dart';

class _Selected extends HiveWatch {
  _Selected(this.preferredRoom) : super(AgentChannel(() => throw StateError('offline')));
  @override
  final String preferredRoom;
}

void main() {
  test('last selection leads the list without filtering events or approvals', () async {
    final sources = hiveSample(asking: true);
    final before = HiveModel.of(sources);
    final chosen = before.rooms.last.id;
    final watch = _Selected(chosen);
    addTearDown(watch.dispose);
    final pc = sources.last;
    sources.last = HiveSource(host: pc.host, name: pc.name, phone: false, view: pc.view, watch: watch);
    final after = HiveModel.of(sources);
    expect(after.rooms.first.id, chosen);
    expect(after.events.map((e) => e.id), before.events.map((e) => e.id));
    expect(after.cells.values.expand((c) => c.asks), isNotEmpty);
  });

  test('checkpoints survive a restart but not account/node changes or corruption', () async {
    final root = await Directory.systemTemp.createTemp();
    addTearDown(() => root.delete(recursive: true));
    DiskHiveRoomCache open(String account) => DiskHiveRoomCache(account, () async => root);
    final a = open('a');
    final data = {
      'r': {
        'after': 1,
        'epoch': 'one',
        'records': [
          {'id': 'one'},
        ],
      },
    };
    await a.write('host', data);
    expect(await open('a').read('host'), data);
    expect(await open('b').read('host'), isNull);
    expect(await a.read('other'), isNull);
    final file = await root.list(recursive: true).where((entry) => entry is File).single as File;
    final bytes = await file.readAsBytes();
    bytes.last ^= 1;
    await file.writeAsBytes(bytes);
    expect(await a.read('host'), isNull);
    await a.select('host', 'chosen');
    final same = open('a'), other = open('b');
    await same.loadSelection();
    await other.loadSelection();
    expect(same.selected, ('host', 'chosen'));
    expect(other.selected, isNull);
  });
}
