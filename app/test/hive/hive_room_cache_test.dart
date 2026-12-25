import 'dart:async';
import 'dart:io';

import 'package:dsh_app/state/computers_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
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
  test('only confirmed Relay identities or matching paired keys may cache', () {
    const user = RelayUser(id: 'account', displayName: 'user');
    const paired = PairedComputer(id: 'pc', name: 'same', key: 'known');
    const other = PairedComputer(id: 'other', name: 'same', key: 'different');
    const host = RelayHost(id: 'h', name: 'same', online: true, identityKey: 'known');
    const account = RelayAccountState(user: user, hosts: [host]);
    expect(confirmedHiveKey(account, host), 'known');
    expect(confirmedHiveKey(account, host, paired: paired), 'known');
    expect(confirmedHiveKey(account, host, paired: other), isNull);
    expect(confirmedHiveKey(const RelayAccountState(hosts: [host]), host), isNull);
    expect(confirmedHiveKey(const RelayAccountState(user: user), host), isNull);
    expect(confirmedHiveKey(const RelayAccountState(user: user, hosts: [host], hostsFailed: true), host), isNull);
    const changed = RelayHost(id: 'h', name: 'same', online: true, identityKey: 'known', trust: RelayTrust.keyChanged);
    expect(
      confirmedHiveKey(
        const RelayAccountState(user: user, hosts: [changed]),
        changed,
        paired: paired,
      ),
      isNull,
    );
  });

  test('a later cache instance waits for earlier writes and merges incomplete checkpoints', () async {
    final root = await Directory.systemTemp.createTemp();
    addTearDown(() => root.delete(recursive: true));
    final gate = Completer<Directory>();
    final old = DiskHiveRoomCache('test', () => gate.future);
    final current = DiskHiveRoomCache('test', () async => root);
    unawaited(old.write('node', {'pending': 1, 'changed': 1, 'deleted': 1}));
    unawaited(current.write('node', {'changed': 2, 'deleted': null}));
    unawaited(current.select('node', 'changed'));
    gate.complete(root);
    await DiskHiveRoomCache.drain();
    expect(await current.read('node'), {'pending': 1, 'changed': 2});
    final restored = DiskHiveRoomCache('test', () async => root);
    await restored.loadSelection();
    expect(restored.selected, ('node', 'changed'));
  });

  test('last selection leads the list without filtering events or approvals', () async {
    final sources = hiveSample(asking: true);
    final before = HiveModel.of(sources);
    final chosen = before.rooms.last.id;
    final watch = _Selected(chosen);
    addTearDown(watch.dispose);
    final pc = sources.last;
    sources.last = HiveSource(host: pc.host, name: pc.name, phone: false, view: pc.view, watch: watch);
    final holder = _Selected('none');
    addTearDown(holder.dispose);
    final copy = HiveHostView(
      id: 'copy',
      name: 'copy',
      agents: const [],
      sessions: const [],
      rooms: {chosen: pc.view.rooms[chosen]!},
      talk: const [],
    );
    sources.add(HiveSource(host: pc.host, name: pc.name, phone: false, view: pc.view, watch: watch));
    sources[1] = HiveSource(host: pc.host, name: 'copy', phone: false, view: copy, watch: holder);
    final after = HiveModel.of(sources);
    expect(after.rooms.first.source.watch, same(holder));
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
