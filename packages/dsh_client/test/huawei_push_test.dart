import 'dart:convert';
import 'dart:io';

import 'package:dsh_client/dsh_client.dart';
import 'package:test/test.dart';

void main() {
  test('register and unregister use the authenticated mounted bridge and require explicit ack', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final incoming = <(String, String?, Map<String, Object?>)>[];
    var reply = '{"ok":true}';
    server.listen((req) async {
      incoming.add((
        req.uri.path,
        req.headers.value('cookie'),
        jsonDecode(await utf8.decoder.bind(req).join()) as Map<String, Object?>,
      ));
      req.response.headers.contentType = ContentType.json;
      req.response.write(reply);
      await req.response.close();
    });
    final connection = DshConnection(Uri.parse('http://127.0.0.1:${server.port}/host/'));
    final client = DshClient(connection);
    addTearDown(() async {
      await client.close();
      await server.close(force: true);
    });
    await expectLater(client.updateHuaweiPush(binding: 'test', token: 'fixture'), throwsA(isA<DshRemoteException>()));
    expect(incoming, isEmpty);
    connection.cookie = const DshCookie(name: 'dsh-auth-test', value: 'fixture', authority: '127.0.0.1');
    await client.updateHuaweiPush(binding: 'test', token: 'fixture', kinds: ['question']);
    await client.updateHuaweiPush(binding: 'test');
    expect(incoming[0].$1, '/host/dsh-go/v1/push/register');
    expect(incoming[0].$2, 'dsh-auth-test=fixture');
    expect(incoming[0].$3, {
      'binding': 'test',
      'token': 'fixture',
      'kinds': ['question'],
    });
    expect(incoming[1].$1, '/host/dsh-go/v1/push/unregister');
    expect(incoming[1].$3, {'binding': 'test'});
    reply = '{"registered":true}';
    await expectLater(client.updateHuaweiPush(binding: 'test'), throwsA(isA<DshProtocolException>()));
  });
}
