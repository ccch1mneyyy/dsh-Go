import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import 'account_state.dart';
import 'computers_state.dart';
import 'connection_state.dart';
import 'hosts_state.dart';
import 'unified_hosts.dart';
import 'read_list_identity.dart';

final hiveRoomCacheProvider = Provider.autoDispose.family<HiveRoomCache?, DshClient>((ref, client) => null);
final activeHiveWatchesProvider = Provider((ref) => <HiveWatch>{});

String? confirmedHiveKey(RelayAccountState account, RelayHost host, {PairedComputer? paired}) {
  if (!account.signedIn ||
      account.loggingIn ||
      account.hostsFailed ||
      account.user!.id.isEmpty ||
      account.hostById(host.id) != host ||
      host.identityKey?.isNotEmpty != true ||
      host.trust == RelayTrust.keyChanged) {
    return null;
  }
  if (paired != null ? paired.key != host.identityKey : host.trust != RelayTrust.pinned) return null;
  return host.identityKey;
}

typedef _Scope = ({String account, String client});

final _scopeProvider = Provider.autoDispose.family<_Scope?, DshClient>((ref, client) {
  final account = ref.watch(accountProvider);
  final controller = ref.read(accountProvider.notifier);
  if (!controller.readListIdentityKnown) return null;
  final id = account.profile?.id ?? '';
  final scope = ['hive-v2', account.phase.name, id];
  final accountKey = ReadListIdentity.of(scope).digest;
  if (!controller.readListIdentityFor(client)) {
    final relay = ref.watch(relayAccountProvider);
    if (relay.isLoading || relay.hasError || relay.value == null) return null;
    final state = relay.value!;
    bool owns(HostRef host) {
      final provider = remoteConnectionProvider(host);
      if (!ref.exists(provider)) return false;
      final current = ref.watch(provider);
      return !current.isLoading && !current.hasError && identical(current.value?.client, client);
    }

    String? key;
    for (final host in state.hosts) {
      if (owns(HostRef.relay(host.id, name: host.name))) {
        key = confirmedHiveKey(state, host);
        break;
      }
    }
    if (key == null) {
      for (final paired in ref.watch(computersProvider).computers) {
        if (!owns(HostRef.computer(paired.id))) continue;
        final host = matchingRelayHost(paired, state.hosts);
        if (host != null) key = confirmedHiveKey(state, host, paired: paired);
        break;
      }
    }
    if (key == null) return null;
    scope.addAll([state.server, state.user!.provider ?? '', state.user!.id, key]);
  }
  return (account: accountKey, client: ReadListIdentity.of(scope).digest);
});

class HiveRoomSelection {
  HiveRoomSelection(this._account);
  final String _account;
  (String, String, String)? _choice;
}

final _selectionProvider = Provider.autoDispose.family<HiveRoomSelection, String>(
  (ref, account) => HiveRoomSelection(account),
);

final diskHiveRoomCache = hiveRoomCacheProvider.overrideWith((ref, client) {
  final scope = ref.watch(_scopeProvider(client));
  if (scope == null) return null;
  return DiskHiveRoomCache(
    scope.client,
    getApplicationCacheDirectory,
    selection: ref.watch(_selectionProvider(scope.account)),
  );
});

/// The node is minted at Host startup. A different process must start at zero.
class DiskHiveRoomCache implements HiveRoomCache {
  DiskHiveRoomCache(this._scope, this._root, {HiveRoomSelection? selection})
    : _selection = selection ?? HiveRoomSelection(_scope);

  final HiveRoomSelection _selection;
  final String _scope;
  final Future<Directory> Function() _root;
  // Queue before resolving the directory: a new instance may resolve it first.
  static Future<void> _writes = Future.value();
  static Future<void> drain() => _writes;

  Future<File> _file(String? node) async {
    final key = ReadListIdentity.of([node == null ? _selection._account : _scope, node]).digest;
    return File('${(await _root()).path}/hive-v1/$key');
  }

  Future<Map<String, Object?>?> _read(String? node) async {
    try {
      await _writes;
      final file = await _file(node);
      return await Isolate.run(() => _decode(file));
    } on Object {
      return null; // Missing, evicted or corrupt: read the feed from zero.
    }
  }

  static Future<Map<String, Object?>?> _decode(File file) async {
    final data = await file.readAsBytes();
    if (data.length <= 32) return null;
    final bytes = data.sublist(32);
    if (sha256.convert(bytes) != Digest(data.sublist(0, 32))) return null;
    return jsonDecode(utf8.decode(bytes)) as Map<String, Object?>;
  }

  Future<void> _write(String? node, Map<String, Object?> data) => _writes = _writes.then((_) async {
    try {
      final file = await _file(node);
      await _store(file, data, merge: node != null);
    } on Object {
      // Cache storage is optional; keep the previous complete checkpoint.
    }
  });

  // Keep the write queue (a Future) out of the isolate closure.
  static Future<void> _store(File file, Map<String, Object?> data, {required bool merge}) => Isolate.run(() async {
    // A partial checkpoint must not erase rooms whose first frame is still pending.
    if (merge) {
      Map<String, Object?>? previous;
      try {
        previous = await _decode(file);
      } on FileSystemException {
        if (await file.exists()) rethrow;
      } on FormatException {
        // Replace a malformed checkpoint.
      }
      data = {...?previous, ...data}..removeWhere((_, value) => value == null);
    }
    await _replace(file, data);
  });

  static Future<void> _replace(File file, Map<String, Object?> data) async {
    final bytes = utf8.encode(jsonEncode(data));
    await file.parent.create(recursive: true);
    final temp = File('${file.path}.${newHiveId()}.tmp');
    await temp.writeAsBytes([...sha256.convert(bytes).bytes, ...bytes], flush: true);
    await temp.rename(file.path);
  }

  @override
  Future<Map<String, Object?>?> read(String node) => _read(node);

  @override
  Future<void> write(String node, Map<String, Object?> snapshot) => _write(node, snapshot);

  @override
  (String, String)? get selected {
    final choice = _selection._choice;
    return choice != null && choice.$1 == _scope ? (choice.$2, choice.$3) : null;
  }

  @override
  Future<void> loadSelection() async {
    if (_selection._choice != null) return;
    if (await _read(null) case {'scope': final String scope, 'node': final String node, 'room': final String room}) {
      _selection._choice ??= (scope, node, room);
    }
  }

  @override
  Future<void> select(String node, String room) {
    _selection._choice = (_scope, node, room);
    return _write(null, {'scope': _scope, 'node': node, 'room': room});
  }
}
