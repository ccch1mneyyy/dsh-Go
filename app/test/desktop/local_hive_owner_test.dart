import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/desktop/local_computer.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('only the local agent channel carries the desktop proof', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final seen = <bool>[];
    server.listen((request) async {
      seen.add(request.cookies.any((c) => c.name == 'dsh_local_owner' && c.value == 'fixture'));
      final socket = await WebSocketTransformer.upgrade(request);
      await socket.close();
    });
    final authority = '127.0.0.1:${server.port}';
    final client = DshConnection(
      Uri.http(authority, ''),
      hostHeader: authority,
      cookie: DshCookie(name: 'dsh-go-agents-auth', value: 'test', authority: authority),
      localOwner: 'fixture',
    );
    addTearDown(client.close);
    for (final path in ['/dsh-go/v1/agent-backends/channel', '/other']) {
      final socket = await client.connectWebSocket(path);
      await socket.drain<void>();
    }
    expect(seen, [true, false]);
  });
  test('local owner proof is restricted to the exact running host', () async {
    final root = await Directory.systemTemp.createTemp('local-hive-test-');
    addTearDown(() => root.delete(recursive: true));
    final local = LocalHost(
      place: LocalHostPlace(home: root, dataRoot: root),
      loadPackage: () => throw UnimplementedError(),
    );
    const found = AgentHostPlace(port: 8080, token: 'test');
    await File('${root.path}/host.json')
        .writeAsString(jsonEncode({'pid': 22, 'url': 'http://127.0.0.1:8080', 'token': 'test'}));
    expect(await local.localOwner(found), isNull);
    final file = File('${root.path}/local-owner.json');
    final proof = 'a' * 43;
    await file.writeAsString(jsonEncode({'pid': 21, 'localOwner': proof}));
    expect(await local.localOwner(found), isNull);
    await file.writeAsString(jsonEncode({'pid': 22, 'localOwner': proof}));
    expect(await local.localOwner(found), proof);
    expect(await local.localOwner(const AgentHostPlace(port: 8081, token: 'test')), isNull);
    expect(await local.localOwner(const AgentHostPlace(port: 8080, token: 'old')), isNull);
  });
}
