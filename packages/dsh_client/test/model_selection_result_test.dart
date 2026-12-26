import 'package:dsh_client/dsh_client.dart';
import 'package:test/test.dart';

import 'support/fake_dsh.dart';

void main() {
  late FakeDsh host;
  late DshClient client;

  setUp(() async {
    host = await FakeDsh.start();
    client = await DshClient.connect(baseUri: host.baseUri, token: FakeDsh.token, startMux: false);
  });
  tearDown(() async {
    await client.close();
    await host.close();
  });

  const child = SubagentAddress(parentSessionId: 'parent', childSessionId: 'child', mode: SubagentMode.continuable);
  test('a continuable child only changes its own selection and returns the Host receipt', () async {
    client.routeSubagent(child);
    host.handlers['subagents/selectModelByUser'] = (args) {
      expect(args, {
        'request': {'childSessionId': 'child', 'provider': 'p', 'model': 'm', 'reasoningEffort': 'high'},
      });
      return {
        'ok': true,
        'value': {
          'selected': {'provider': 'p', 'model': 'normalized', 'reasoningEffort': 'medium'},
        },
      };
    };
    final result = await client.setModelResult('child', provider: 'p', model: 'm', reasoningEffort: 'high');
    expect(result.selected.toJson(), {'provider': 'p', 'model': 'normalized', 'reasoningEffort': 'medium'});
    expect(result.defaultSave, isNull);
    expect(host.rpcCalls, hasLength(1));
  });

  for (final code in [
    'gateway/invocation-unavailable',
    'subagent/model-selection-unconfirmed',
    'subagent/unauthorized',
  ]) {
    test('a child model failure is never replayed as a default-saving session choice ($code)', () async {
      client.routeSubagent(child);
      host.handlers['subagents/selectModelByUser'] = (args) {
        expect(args['request'], {'childSessionId': 'child', 'provider': 'p', 'model': 'm'});
        return {
          'ok': false,
          'error': {
            'code': code,
            'message': 'refused',
            'details': {'endpoint': 'subagents/selectModelByUser'},
          },
        };
      };
      await expectLater(
        client.setModel('child', provider: 'p', model: 'm'),
        throwsA(isA<DshRemoteException>().having((e) => e.code, 'code', code)),
      );
      expect(host.rpcCalls.map((e) => e['method']), ['subagents/selectModelByUser']);
    });
  }

  test('a one-shot child is read-only without dispatch', () async {
    client.routeSubagent(child.withMode(SubagentMode.oneShot));
    await expectLater(client.setModel('child', provider: 'p', model: 'm'), throwsA(isA<SubagentReadOnlyException>()));
    expect(host.rpcCalls, isEmpty);
  });

  test('the normalized session selection and saved default are independent', () async {
    host.handlers['session/selectModel'] = (args) {
      expect(args, {
        'request': {'sessionId': 's', 'provider': 'p', 'model': 'm', 'reasoningEffort': 'high'},
      });
      return {
        'ok': true,
        'value': {
          'selected': {'provider': 'p', 'model': 'normalized', 'reasoningEffort': 'medium'},
          'defaultSave': {'status': 'saved'},
        },
      };
    };

    final result = await client.setModelResult('s', provider: 'p', model: 'm', reasoningEffort: 'high');
    expect(result.selected.toJson(), {'provider': 'p', 'model': 'normalized', 'reasoningEffort': 'medium'});
    expect(result.defaultSave!.status, ModelDefaultSaveStatus.saved);
    expect(result.defaultSave!.code, isNull);
    expect(host.rpcCalls, hasLength(1));
  });

  for (final entry in [
    (wire: 'failed', status: ModelDefaultSaveStatus.failed, code: 'settings/default-save-failed'),
    (wire: 'skipped', status: ModelDefaultSaveStatus.skipped, code: 'settings/fixed-default'),
  ]) {
    test('${entry.wire} persistence keeps the accepted session selection', () async {
      host.handlers['session/selectModel'] = (_) => {
        'ok': true,
        'value': {
          'selected': {'provider': 'p', 'model': 'accepted'},
          'defaultSave': {'status': entry.wire, 'code': entry.code},
        },
      };

      final result = await client.setModelResult('s', provider: 'p', model: 'm');
      expect(result.selected.model, 'accepted');
      expect(result.defaultSave!.status, entry.status);
      expect(result.defaultSave!.code, entry.code);
      // Existing callers still receive the accepted model, not a save failure.
      expect((await client.setModel('s', provider: 'p', model: 'm')).model, 'accepted');
    });
  }

  test('old hosts cannot be mistaken for a persistence acknowledgement', () async {
    host.handlers['session/selectModel'] = (_) => {
      'ok': true,
      'value': {
        'selected': {'provider': 'p', 'model': 'legacy', 'reasoningEffort': 'high'},
      },
    };

    final result = await client.setModelResult('s', provider: 'p', model: 'm');
    expect(result.selected.model, 'legacy');
    expect(result.selected.reasoningEffort, 'high');
    expect(result.defaultSave, isNull);
    expect((await client.setModel('s', provider: 'p', model: 'm')).model, 'legacy');
  });

  test('unknown or malformed acknowledgements never mean saved', () async {
    for (final acknowledgement in [
      {'status': 'future-state'},
      {'status': true},
      <String, Object?>{},
    ]) {
      host.handlers['session/selectModel'] = (_) => {
        'ok': true,
        'value': {
          'selected': {'provider': 'p', 'model': 'accepted'},
          'defaultSave': acknowledgement,
        },
      };
      final result = await client.setModelResult('s', provider: 'p', model: 'm');
      expect(result.selected.model, 'accepted');
      expect(result.defaultSave!.status, ModelDefaultSaveStatus.unknown);
    }
    expect(ModelDefaultSave.fromJson('invalid'), isNull);
  });

  test('model rejection remains a remote failure, not a default-save warning', () async {
    host.handlers['session/selectModel'] = (_) => {
      'ok': false,
      'error': {'code': 'session/model-unavailable', 'message': 'Unavailable', 'details': <String, Object?>{}},
    };

    await expectLater(
      client.setModelResult('s', provider: 'p', model: 'm'),
      throwsA(isA<DshRemoteException>().having((e) => e.code, 'code', 'session/model-unavailable')),
    );
  });
}
