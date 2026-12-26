import 'dart:async';

import 'package:dsh_app/plugins/native/native_model.dart';
import 'package:dsh_app/plugins/native/native_state.dart';
import 'package:dsh_app/plugins/native/native_surface.dart';
import 'package:dsh_app/state/plugins_state.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support.dart';

const _panel = NativeSurfaceKey(package: 'example', surface: NativeSurface.panel, id: 'panel', live: false);
const _strip = NativeSurfaceKey(package: 'example', surface: NativeSurface.composerStrip, id: 'strip');
const _missing = DshRemoteException('dsh-go/no-handler', 'old registration retired');
const _offline = DshTransportException('offline');
const _view = DshGoView(pkg: 'example', id: 'panel', view: {'type': 'text', 'text': 'new handler'});

DshGoContributions _declaredCatalog() => contributions([
  plugin(
    'example',
    panels: [
      {'id': 'panel', 'title': 'Panel'},
    ],
    strip: [
      {'id': 'strip', 'live': true},
    ],
  ),
]);

class _Bridge extends FakeBridge {
  _Bridge() : super(_declaredCatalog());

  int viewReads = 0;
  Object? catalogError;
  Object? viewError = _missing;
  Completer<DshGoContributions?>? holdCatalog;
  Completer<DshGoView>? holdView;

  @override
  Future<DshGoContributions?> contributions(DshGoCaps caps, {DshGoContributions? previous}) async {
    contributionReads++;
    if (holdCatalog case final hold?) {
      holdCatalog = null;
      return hold.future;
    }
    if (catalogError case final error?) throw error;
    // A real successful 304 returns the same object as the previous read.
    return raw;
  }

  @override
  Future<DshGoView> view(String pkg, String id, {DshGoScope scope = DshGoScope.none, required DshGoCaps caps}) async {
    viewReads++;
    if (holdView case final hold?) {
      holdView = null;
      return hold.future;
    }
    if (viewError case final error?) throw error;
    return _view;
  }
}

class _Harness {
  _Harness(this.bridge, this.container, this.key);
  final _Bridge bridge;
  final ProviderContainer container;
  final NativeSurfaceKey key;

  NativeSurfaceState get state => container.read(nativeSurfaceProvider(key));

  static Future<_Harness> open(_Bridge bridge, {NativeSurfaceKey key = _panel}) async {
    final container = ProviderContainer(overrides: nativeOverrides(bridge));
    addTearDown(container.dispose);
    await container.read(installedPluginsProvider.future);
    await container.read(nativeRawContributionsProvider.future);
    container.listen(nativeSurfaceProvider(key), (_, _) {});
    final harness = _Harness(bridge, container, key);
    await harness.flush();
    return harness;
  }

  Future<void> flush() async {
    for (var i = 0; i < 8; i++) {
      await Future<void>.delayed(Duration.zero);
      await container.pump();
    }
  }

  Future<DshGoContributions?> refreshCatalog() async {
    container.invalidate(nativeRawContributionsProvider);
    final raw = await container.read(nativeRawContributionsProvider.future);
    await flush();
    return raw;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('failed catalog fallback must not retry a failed panel or replace its registration failure', () async {
    final bridge = _Bridge();
    final h = await _Harness.open(bridge);
    expect(h.state.failure, 'no-handler');
    expect(h.state.offline, isFalse);
    final reads = bridge.viewReads;
    bridge
      ..catalogError = _offline
      ..viewError = _offline;
    expect(await h.refreshCatalog(), same(bridge.raw));
    expect(bridge.viewReads, reads);
    expect(h.state.failure, 'no-handler');
    expect(h.state.offline, isFalse);
    bridge
      ..catalogError = null
      ..viewError = null;
    expect(await h.refreshCatalog(), same(bridge.raw));
    expect(bridge.viewReads, reads + 1);
    expect(h.state.view, _view.view);
    expect(h.state.failure, isNull);
  });

  for (final catalogFirst in [false, true]) {
    test('identical successful catalog and old missing reply recover in either order ($catalogFirst)', () async {
      final hold = Completer<DshGoView>();
      final bridge = _Bridge()..holdView = hold;
      final h = await _Harness.open(bridge);
      expect(h.state.loading, isTrue);
      expect(bridge.viewReads, 1);
      bridge.viewError = null;
      if (catalogFirst) {
        expect(await h.refreshCatalog(), same(bridge.raw));
        expect(bridge.viewReads, 1);
      }
      hold.completeError(_missing);
      await h.flush();
      if (!catalogFirst) {
        expect(h.state.failure, 'no-handler');
        expect(await h.refreshCatalog(), same(bridge.raw));
      }
      expect(h.state.view, _view.view);
      expect(bridge.viewReads, 2, reason: 'exactly one recovery, regardless of response order');
    });
  }

  test('a persistently absent handler settles after a single late-validation retry', () async {
    final hold = Completer<DshGoView>();
    final bridge = _Bridge()..holdView = hold;
    final h = await _Harness.open(bridge);
    await h.refreshCatalog();
    hold.completeError(_missing);
    await h.flush();
    expect(bridge.viewReads, 2);
    expect(h.state.failure, 'no-handler');
    final catalogReads = bridge.contributionReads;
    await h.flush();
    expect(bridge.contributionReads, catalogReads, reason: 'recovery must not poll the catalog');
    expect(bridge.viewReads, 2);
    bridge.catalogError = _offline;
    await h.refreshCatalog();
    expect(bridge.viewReads, 2, reason: 'a fallback cannot purchase another retry');
  });

  test('fallback completed during a pending read is not newer validation', () async {
    final hold = Completer<DshGoView>();
    final bridge = _Bridge()..holdView = hold;
    final h = await _Harness.open(bridge);
    bridge.catalogError = _offline;
    expect(await h.refreshCatalog(), same(bridge.raw));
    hold.completeError(_missing);
    await h.flush();
    expect(bridge.viewReads, 1);
    expect(h.state.failure, 'no-handler');
  });

  test('a superseded successful read must not become a recovery validation', () async {
    final bridge = _Bridge();
    final h = await _Harness.open(bridge);
    final late = Completer<DshGoContributions?>();
    bridge.holdCatalog = late;
    h.container.invalidate(nativeRawContributionsProvider);
    h.container.read(nativeRawContributionsProvider);
    await h.flush();
    expect(bridge.holdCatalog, isNull);
    bridge.catalogError = _offline;
    expect(await h.refreshCatalog(), same(bridge.raw));
    late.complete(bridge.raw);
    await h.flush();
    expect(bridge.viewReads, 1);
    expect(h.state.failure, 'no-handler');
  });

  test('confirmed absence cannot resurrect a catalog on a subsequent failed read', () async {
    final bridge = _Bridge();
    final h = await _Harness.open(bridge);
    expect(await h.refreshCatalog(), same(bridge.raw));
    bridge.raw = null;
    expect(await h.refreshCatalog(), isNull);
    bridge.catalogError = _offline;
    expect(await h.refreshCatalog(), isNull, reason: 'there is no current validated catalog to fall back to');
  });

  test('real removal supersedes an old missing reply instead of reopening the panel', () async {
    final hold = Completer<DshGoView>();
    final bridge = _Bridge()..holdView = hold;
    final h = await _Harness.open(bridge);
    bridge.raw = contributions([], rev: 'removed');
    await h.refreshCatalog();
    hold.completeError(_missing);
    await h.flush();
    expect(bridge.viewReads, 1);
    expect(h.state.failure, 'not-found');
  });

  test('a read queued by an invalidated build cannot dispatch on its replacement', () async {
    final bridge = _Bridge()..viewError = null;
    final container = ProviderContainer(overrides: nativeOverrides(bridge));
    addTearDown(container.dispose);
    await container.read(installedPluginsProvider.future);
    await container.read(nativeRawContributionsProvider.future);
    container.listen(nativeSurfaceProvider(_panel), (_, _) {});
    // The first build scheduled a view microtask. Replace it in the very same
    // event-loop turn, before either microtask can enter the Host.
    container.invalidate(nativeSurfaceProvider(_panel));
    container.read(nativeSurfaceProvider(_panel));
    final h = _Harness(bridge, container, _panel);
    await h.flush();
    expect(bridge.viewReads, 1);
    expect(h.state.view, _view.view);
  });

  test('a late missing-feed end after validation follows exactly once again', () async {
    final bridge = _Bridge();
    final h = await _Harness.open(bridge, key: _strip);
    final first = bridge.socket.subOf('strip')!;
    final oldSocket = bridge.socket;
    int subscriptions() =>
        bridge.sockets.expand((s) => s.sent).where((m) => m['t'] == 'sub' && m['id'] == 'strip').length;
    expect(subscriptions(), 1);
    await h.refreshCatalog();
    expect(subscriptions(), 1);
    oldSocket.push({'t': 'end', 'sub': first['sub'], 'reason': 'not-found'});
    await h.flush();
    expect(subscriptions(), 2);
    final second = bridge.socket.subOf('strip')!;
    bridge.socket.push({
      't': 'data',
      'sub': second['sub'],
      'data': {'text': 'restored'},
      'rev': 'new',
    });
    await h.flush();
    expect(h.state.data, {'text': 'restored'});
    expect(h.state.failure, isNull);
    // A second end without another validation settles and brings no loop.
    bridge.socket.push({'t': 'end', 'sub': second['sub'], 'reason': 'not-found'});
    await h.flush();
    expect(subscriptions(), 2);
    expect(h.state.failure, 'not-found');
  });
}
