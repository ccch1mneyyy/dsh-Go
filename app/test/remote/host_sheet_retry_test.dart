// SPDX-License-Identifier: MIT
import 'dart:async';
import 'dart:convert';

import 'package:dsh_app/remote/link_status.dart' show HostLink;
import 'package:dsh_app/runtime/runtime_state.dart';
import 'package:dsh_app/state/computers_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/ui/remote/host_switcher.dart';
import 'package:dsh_app/ui/settings/settings_widgets.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../plugins/support/fake_plugin_host.dart';
import '../shell/golden_harness.dart';
import 'support/fake_relay.dart';

const _pc = HostRef.computer('fixture-pc');
const _relay = HostRef.relay('fixture-relay');
const _ssh = HostRef.ssh('fixture-ssh');
const _temporary = HostLinkError(HostLinkErrorKind.unreachable, 'simulated network interruption', retryable: true);
const _failed = HostLinkStatus(HostLinkPhase.failed, error: _temporary);
const _backoff = HostLinkStatus(HostLinkPhase.reconnecting, error: _temporary);

class _Computers extends ComputersController {
  @override
  ComputersState build() => const ComputersState(
    loaded: true,
    computers: [PairedComputer(id: 'fixture-pc', key: 'synthetic-display-only', name: '测试电脑')],
  );
}

class _Active extends ActiveHostController {
  _Active(this.initial);
  final HostRef initial;
  @override
  HostRef build() => initial;
  @override
  void select(HostRef host) => state = host;
}

// A controlled, in-memory network boundary. RemoteConnectionController, its
// status stream, the chooser route and the actual row gesture stay real.
class _Link implements HostLink {
  _Link(this.status);
  @override
  HostLinkStatus status;
  final _events = StreamController<HostLinkStatus>.broadcast();
  final _clients = StreamController<DshClient>.broadcast();
  final _ready = Completer<DshClient>();
  final client = DshClient.withCarrier(FakePluginCarrier());
  bool recover = false;
  int opens = 0, retries = 0;
  @override
  Stream<HostLinkStatus> get statuses => _events.stream;
  @override
  Stream<DshClient> get clients => _clients.stream;
  @override
  DshClient? get currentClient => status.isConnected ? client : null;
  @override
  Future<DshClient> open() async {
    opens++;
    if (status.isConnected) return client;
    if (status.phase != HostLinkPhase.failed) return _ready.future;
    if (!recover) throw status.error ?? StateError('synthetic failure');
    _online();
    return client;
  }

  void _online() {
    status = const HostLinkStatus(HostLinkPhase.connected);
    _events.add(status);
    if (!_ready.isCompleted) _ready.complete(client);
  }

  @override
  void retry() {
    retries++;
    if (recover) _online();
  }

  @override
  void kick() {}
  @override
  Future<void> close() async {
    await _events.close();
    await _clients.close();
    await client.close();
  }
}

Future<void> _frames(WidgetTester t, [int n = 5]) async {
  for (var i = 0; i < n; i++) {
    await t.pump(const Duration(milliseconds: 90));
  }
}

Future<({ProviderContainer scope, _Link link, FakeRelayBackend relay, Finder row, void Function(_Link) replace})> _show(
  WidgetTester t,
  HostRef selected,
  HostLinkStatus status,
) async {
  usePhoneSurface(t);
  final link = _Link(status);
  var installed = link;
  final relay = FakeRelayBackend(
    user: sampleRelayUser,
    hosts: const [RelayHost(id: 'fixture-relay', name: '测试中继', online: true)],
  );
  addTearDown(link.close);
  await t.pumpWidget(
    ProviderScope(
      retry: (_, _) => null, // isolate an explicit tap, not Riverpod's error timer
      overrides: [
        activeHostProvider.overrideWith(() => _Active(selected)),
        computersProvider.overrideWith(_Computers.new),
        relayBackendProvider.overrideWithValue(relay),
        networkKicksProvider.overrideWithValue(const Stream.empty()),
        hostLinkProvider.overrideWith((ref, h) => h == selected ? installed : null),
        localRuntimeProvider.overrideWith(
          () => FakeRuntime(const LocalRuntimeState(loaded: true, status: runningStatus)),
        ),
      ],
      child: MaterialApp(
        theme: buildLightTheme(),
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: Builder(
          builder: (c) => Scaffold(
            body: TextButton(
              onPressed: () => showHostSheet(c, onManage: () {}),
              child: const Text('chooser'),
            ),
          ),
        ),
      ),
    ),
  );
  final scope = ProviderScope.containerOf(t.element(find.byType(MaterialApp)));
  final lease = scope.listen(remoteConnectionProvider(selected), (_, _) {});
  addTearDown(lease.close);
  await _frames(t);
  await t.tap(find.text('chooser'));
  await _frames(t);
  final row = find.byKey(ValueKey('host-row-${selected.kind.name}-${selected.id}'));
  expect(row, findsOneWidget);
  return (
    scope: scope,
    link: link,
    relay: relay,
    row: row,
    replace: (_Link replacement) {
      installed = replacement;
      scope.invalidate(hostLinkProvider(selected));
    },
  );
}

void main() {
  setUp(
    () => SharedPreferences.setMockInitialValues({
      HostsController.prefsKey: jsonEncode([
        const SshHostConfig(id: 'fixture-ssh', name: '测试 SSH', host: 'example.invalid', user: 'fixture').toJson(),
      ]),
    }),
  );
  for (final host in [_pc, _relay, _ssh]) {
    for (final status in [_failed, _backoff]) {
      testWidgets('${host.kind} ${status.phase}: tapping the selected row recovers that same host', (t) async {
        final f = await _show(t, host, status);
        final opens = f.link.opens;
        expect(f.link.retries, 0);
        expect(f.scope.read(activeHostProvider), host);
        f.link.recover = true;
        await t.tap(f.row);
        await _frames(t);
        expect(
          f.link.status.phase,
          HostLinkPhase.connected,
          reason: 'the selected broken row must not merely dismiss the chooser',
        );
        expect(f.link.opens - opens, status.phase == HostLinkPhase.failed ? 1 : 0);
        expect(f.link.retries, status.phase == HostLinkPhase.reconnecting ? 1 : 0);
        expect(f.scope.read(remoteConnectionProvider(host)).value?.hostId, host.id);
        expect(f.scope.read(activeHostProvider), host);
        expect(find.byType(HostSheet), findsNothing);
        expect(f.relay.approved, isEmpty);
        expect(f.relay.loginProviderIds, isEmpty);
      }, variant: TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS}));
    }
  }
  for (final status in [
    const HostLinkStatus(HostLinkPhase.connected),
    const HostLinkStatus(HostLinkPhase.connecting),
    const HostLinkStatus(HostLinkPhase.failed, error: HostLinkError(HostLinkErrorKind.notLoggedIn, 'login required')),
    const HostLinkStatus(
      HostLinkPhase.failed,
      error: HostLinkError(HostLinkErrorKind.hostKeyMismatch, 'reverify the device'),
    ),
    const HostLinkStatus(HostLinkPhase.failed),
  ]) {
    testWidgets('no plain retry for ${status.phase}/${status.error?.kind}', (t) async {
      final f = await _show(t, _relay, status);
      final opens = f.link.opens;
      expect(find.descendant(of: f.row, matching: find.text('重新连接')), findsNothing);
      await t.tap(f.row);
      await _frames(t);
      expect(f.link.opens, opens);
      expect(f.link.retries, 0);
      expect(f.scope.read(activeHostProvider), _relay);
      expect(find.byType(HostSheet), findsNothing);
      expect(f.relay.approved, isEmpty);
      expect(f.relay.forgotten, isEmpty);
      expect(f.relay.loginProviderIds, isEmpty);
    });
  }
  testWidgets('a stale retry intent must not act on another host or a changed failure', (t) async {
    final f = await _show(t, _pc, _failed);
    final tile = find.descendant(of: f.row, matching: find.byType(SettingsTile));
    final tap = t.widget<SettingsTile>(tile).onTap!;
    expect(find.descendant(of: f.row, matching: find.text('重新连接')), findsOneWidget);
    final opens = f.link.opens;
    // Change the live transport *before* its async status has reached the frame.
    f.link.status = const HostLinkStatus(
      HostLinkPhase.failed,
      error: HostLinkError(HostLinkErrorKind.notLoggedIn, 'login required'),
    );
    tap();
    expect(f.link.opens, opens);
    expect(f.link.retries, 0);
    f.link.status = _failed;
    f.scope.read(activeHostProvider.notifier).select(_relay);
    tap();
    await _frames(t);
    expect(f.scope.read(activeHostProvider), _relay);
    expect(f.link.opens, opens);
    expect(f.link.retries, 0);
    expect(f.relay.approved, isEmpty);
    expect(f.relay.loginProviderIds, isEmpty);
  });
  testWidgets('an old retry callback cannot accelerate a replacement link with the same HostRef', (t) async {
    final f = await _show(t, _pc, _failed);
    final tile = find.descendant(of: f.row, matching: find.byType(SettingsTile));
    final oldAction = t.widget<SettingsTile>(tile).onTap!;
    final replacement = _Link(_backoff);
    addTearDown(replacement.close);
    f.replace(replacement);
    expect(f.scope.read(activeHostProvider), _pc);
    expect(identical(f.scope.read(hostLinkProvider(_pc)), replacement), isTrue);
    oldAction();
    await _frames(t);
    expect(replacement.retries, 0, reason: 'the retry intent belonged to the retired link, not this replacement');
    expect(f.link.retries, 0);
    expect(f.relay.approved, isEmpty);
  });
}
