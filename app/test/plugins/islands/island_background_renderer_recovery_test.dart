// ignore_for_file: depend_on_referenced_packages
// #4295 independent regression: the occupancy is deliberately fresh, unlike #3241.
import 'dart:async';

import 'package:dsh_app/plugins/seams/seams.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/ui/plugins/islands/islands.dart';
import 'package:dsh_app/ui/plugins/seats/plugin_overlay_layer.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:dsh_client/dsh_client.dart' show ClientInventoryTier;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import 'support/fakes.dart';

const _package = 'dsh-k4-probe';
const _inventory = SeatInventory(
  tier: ClientInventoryTier.bridge,
  webReachable: true,
  routeGuard: true,
  bootRev: 'fresh-boot',
  occupancy: {
    Slots.shellOverlay: [SlotOccupant(slot: Slots.shellOverlay, package: _package, cell: 'probe-overlay')],
  },
  packages: {_package: PluginClientInfo(package: _package, installed: true, enabled: true, hasClient: true)},
);
final _url = Uri.parse('http://127.0.0.1:3080/?token=synthetic-test-only');

class _FixedHost extends ActiveHostController {
  @override
  HostRef build() => HostRef.local;
}

class _Flag extends Notifier<bool> {
  @override
  bool build() => true;
  void set(bool value) => state = value;
}

final _enabled = NotifierProvider<_Flag, bool>(_Flag.new);
final _allowed = NotifierProvider<_Flag, bool>(_Flag.new);
final _urlAvailable = NotifierProvider<_Flag, bool>(_Flag.new);

class _IDWeb extends FakeWebViewPlatform {
  @override
  PlatformWebViewController createPlatformWebViewController(PlatformWebViewControllerCreationParams params) {
    final c = _IDController(params, controllers.length + 1);
    controllers.add(c);
    return c;
  }
}

class _IDController extends FakeWebViewController {
  _IDController(super.params, this.webViewIdentifier);
  final int webViewIdentifier;
}

class _Platform extends FakeIslandPlatform {
  final List<int> destroyed = [];
  Completer<void>? destroyGate, attachGate;
  int delayedAttaches = 0;
  int? failDestroyId;
  final _syncEvents = StreamController<IslandPlatformEvent>.broadcast(sync: true);
  bool syncEvents = false;

  @override
  Stream<IslandPlatformEvent> get events => _syncEvents.stream;

  @override
  void emit(IslandPlatformEvent event) {
    if (syncEvents) {
      _syncEvents.add(event);
    } else {
      scheduleMicrotask(() => _syncEvents.add(event));
    }
  }

  @override
  Future<bool> attach(int webViewId, {required bool dark, required int textZoom}) async {
    final result = await super.attach(webViewId, dark: dark, textZoom: textZoom);
    if (attachGate case final gate?) {
      attachGate = null;
      delayedAttaches++;
      await gate.future;
    }
    return result;
  }

  @override
  Future<void> destroy(int webViewId) async {
    destroyed.add(webViewId);
    if (destroyGate case final gate?) await gate.future;
    if (webViewId == failDestroyId) throw StateError('controlled cleanup failure');
    await super.destroy(webViewId);
  }
}

class _Assets extends TestIslandAssets {
  Completer<void>? recipeGate, runtimeGate;
  int recipesWaiting = 0, runtimeWaiting = 0;

  @override
  Future<IslandRecipeBook> get recipes async {
    if (recipeGate case final gate?) {
      recipeGate = null;
      recipesWaiting++;
      await gate.future;
    }
    return super.recipes;
  }

  @override
  Future<String> get runtime async {
    if (runtimeGate case final gate?) {
      runtimeGate = null;
      runtimeWaiting++;
      await gate.future;
    }
    return super.runtime;
  }
}

class _Fixture {
  _Fixture() : web = _IDWeb(), platform = _Platform(), assets = _Assets() {
    host = IslandHost(platform: platform, assets: assets);
  }
  final _Assets assets;
  final _IDWeb web;
  final _Platform platform;
  late final IslandHost host;
  late final ProviderContainer c;
  late final WebViewPlatform priorWeb;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) await tester.pump(const Duration(milliseconds: 10));
  }

  Future<void> ready(WidgetTester tester) async {
    final page = web.controllers.last;
    await page.finish();
    await settle(tester);
    page.post('{"t":"ready","slot":"shell.overlay","release":"0.2.1-rc.2","found":1}');
    await settle(tester);
  }

  Future<void> start(WidgetTester tester, {bool direct = false, bool initiallyReady = true}) async {
    // All actual planning, runtime, view and WebView lifecycle code is used. Only
    // the authenticated host gate/inventory and system WebView are represented in tests.
    priorWeb = WebViewPlatform.instance!;
    WebViewPlatform.instance = web;
    c = ProviderContainer(
      overrides: [
        activeHostProvider.overrideWith(_FixedHost.new),
        seatInventoryProvider.overrideWith((ref) => _inventory),
        bridgeInventoryProvider.overrideWith((ref) async => null),
        seatOverridesProvider.overrideWith(
          (ref) => ref.watch(_enabled)
              ? const SeatOverrides({
                  Slots.shellOverlay: {_package: SeatOverride.island},
                })
              : SeatOverrides.none,
        ),
        islandHostProvider.overrideWithValue(host),
        islandHostGateProvider.overrideWith((ref, host) => ref.watch(_allowed)),
        islandHostUrlProvider.overrideWith((ref, host) => ref.watch(_urlAvailable) ? _url : null),
      ],
    );
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          theme: buildLightTheme(),
          home: Scaffold(
            body: direct
                ? IslandView(
                    spec: const IslandSpec(
                      host: HostRef.local,
                      form: IslandForm.overlay,
                      slot: Slots.shellOverlay,
                      package: _package,
                      cell: 'probe-overlay',
                      maskOfficial: true,
                    ),
                    fallback: (_) => const SizedBox(),
                  )
                : const PluginOverlayLayer(),
          ),
        ),
      ),
    );
    await settle(tester);
    expect(web.controllers, hasLength(1));
    if (initiallyReady) {
      await ready(tester);
      expect(host.live.single.phase, IslandPhase.ready);
      expect(find.byKey(fakeWebViewKey), findsOneWidget);
    } else {
      expect(host.live.single.phase, IslandPhase.loading);
    }
    if (!direct) expect(c.read(seatPlanProvider(PluginOverlayLayer.request)).items.single.mode, SeatMode.island);
  }

  void hide(WidgetTester tester) {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
  }

  void show(WidgetTester tester) {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  }

  void gone({required bool crashed}) => platform.emit(IslandRendererGone(webViewId: 1, crashed: crashed));
  Future<void> dispose(WidgetTester tester) async {
    if (platform.destroyGate case final gate? when !gate.isCompleted) gate.complete();
    show(tester);
    await tester.pumpWidget(const SizedBox());
    c.dispose();
    host.dispose();
    await tester.pump();
    WebViewPlatform.instance = priorWeb;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  void check(
    String name,
    Future<void> Function(WidgetTester, _Fixture) body, {
    bool direct = false,
    bool initiallyReady = true,
  }) {
    testWidgets(name, (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      // Initialize one fake platform before fixture.start saves and replaces it.
      WebViewPlatform.instance = FakeWebViewPlatform();
      final f = _Fixture();
      try {
        await f.start(tester, direct: direct, initiallyReady: initiallyReady);
        await body(tester, f);
      } finally {
        await f.dispose(tester);
      }
    });
  }

  check('fresh inventory overlay: system renderer reclaimed in background returns once on foreground', (
    tester,
    f,
  ) async {
    f.hide(tester);
    await f.settle(tester);
    f.gone(crashed: false);
    await f.settle(tester);
    expect(f.host.live, isEmpty);
    expect(f.web.controllers, hasLength(1));
    expect(f.host.rendererLost, isTrue);
    f.show(tester);
    await f.settle(tester);
    expect(
      f.web.controllers,
      hasLength(2),
      reason: 'a confirmed system reclamation during background must get a fresh overlay after show',
    );
    expect(f.host.rendererLost, isFalse);
    await f.ready(tester);
    expect(f.host.live.single.phase, IslandPhase.ready);
    await f.settle(tester);
    expect(f.web.controllers, hasLength(2));
  });

  check('recovery waits for old renderer resource retirement, then opens exactly once', (tester, f) async {
    f.platform.destroyGate = Completer<void>();
    f.hide(tester);
    await f.settle(tester);
    f.gone(crashed: false);
    await f.settle(tester);
    expect(f.platform.destroyed, [1]);
    f.show(tester);
    await f.settle(tester);
    expect(f.web.controllers, hasLength(1), reason: 'do not race outstanding native destroy');
    f.platform.destroyGate!.complete();
    await f.settle(tester);
    expect(f.web.controllers, hasLength(2));
    await f.ready(tester);
    expect(f.platform.destroyed, [1]);
  });

  check('a still mounted direct island also recovers when the shared host recovers', (tester, f) async {
    f.hide(tester);
    await f.settle(tester);
    f.gone(crashed: false);
    await f.settle(tester);
    f.show(tester);
    await f.settle(tester);
    expect(f.web.controllers, hasLength(2));
    await f.ready(tester);
    expect(find.byKey(fakeWebViewKey), findsOneWidget);
  }, direct: true);

  check('a real renderer crash while hidden stays stopped on resume', (tester, f) async {
    f.hide(tester);
    await f.settle(tester);
    f.gone(crashed: true);
    await f.settle(tester);
    f.show(tester);
    await f.settle(tester);
    expect(f.host.rendererLost, isTrue);
    expect(f.web.controllers, hasLength(1));
  });

  check('duplicate notification that says crash cancels a pending non-crash recovery', (tester, f) async {
    f.hide(tester);
    await f.settle(tester);
    f.gone(crashed: false);
    f.gone(crashed: true);
    await f.settle(tester);
    f.show(tester);
    await f.settle(tester);
    expect(f.host.rendererLost, isTrue);
    expect(f.web.controllers, hasLength(1));
  });

  check('user has disabled the overlay while hidden: becoming visible never enables it', (tester, f) async {
    f.hide(tester);
    await f.settle(tester);
    f.gone(crashed: false);
    await f.settle(tester);
    f.c.read(_enabled.notifier).set(false);
    await f.settle(tester);
    f.show(tester);
    await f.settle(tester);
    expect(f.web.controllers, hasLength(1));
    expect(f.host.live, isEmpty);
    expect(f.c.read(seatOverridesProvider), SeatOverrides.none);
  });

  check('host security gate denied on return: no overlay is opened', (tester, f) async {
    f.hide(tester);
    await f.settle(tester);
    f.gone(crashed: false);
    await f.settle(tester);
    f.c.read(_allowed.notifier).set(false);
    await f.settle(tester);
    f.show(tester);
    await f.settle(tester);
    expect(f.web.controllers, hasLength(1));
    expect(f.host.live, isEmpty);
  });

  for (final (name, flag) in [('disabled overlay', _enabled), ('withdrawn Host gate', _allowed)]) {
    check('late recipe cannot start after $name', (tester, f) async {
      final gate = Completer<void>();
      f.assets.recipeGate = gate;
      f.hide(tester);
      await f.settle(tester);
      f.gone(crashed: false);
      await f.settle(tester);
      f.show(tester);
      await f.settle(tester);
      expect(f.assets.recipesWaiting, 1);
      expect(f.web.controllers, hasLength(1));
      f.c.read(flag.notifier).set(false);
      // Do not wait for the widget to disappear: the pending task itself
      // must validate the live admission before constructing a controller.
      gate.complete();
      await f.settle(tester);
      expect(f.web.controllers, hasLength(1));
      expect(f.host.live, isEmpty);
    });
  }

  check('late native attach after gate withdrawal cannot load the old page', (tester, f) async {
    final gate = Completer<void>();
    f.platform.attachGate = gate;
    f.hide(tester);
    await f.settle(tester);
    f.gone(crashed: false);
    await f.settle(tester);
    f.show(tester);
    await f.settle(tester);
    expect(f.platform.delayedAttaches, 1);
    expect(f.web.controllers, hasLength(2));
    final abandoned = f.web.controllers.last;
    f.c.read(_allowed.notifier).set(false);
    gate.complete();
    await f.settle(tester);
    expect(abandoned.loads, isEmpty);
    expect(f.platform.destroyed, contains(2));
    expect(f.host.live, isEmpty);
  });

  check('a pending direct view drops an obsolete URL and can use a valid URL again', (tester, f) async {
    final gate = Completer<void>();
    f.assets.recipeGate = gate;
    f.hide(tester);
    await f.settle(tester);
    f.gone(crashed: false);
    await f.settle(tester);
    f.show(tester);
    await f.settle(tester);
    expect(f.assets.recipesWaiting, 1);
    f.c.read(_urlAvailable.notifier).set(false);
    gate.complete();
    await f.settle(tester);
    expect(f.web.controllers, hasLength(1));
    expect(f.host.live, isEmpty);
    f.c.read(_urlAvailable.notifier).set(true);
    await f.settle(tester);
    expect(f.web.controllers, hasLength(2));
    await f.ready(tester);
  }, direct: true);

  check('paused old request subscriber cannot hold native renderer retirement', (tester, f) async {
    final paused = f.host.live.single.requests.listen((_) {})..pause();
    try {
      f.hide(tester);
      await f.settle(tester);
      f.gone(crashed: false);
      await f.settle(tester);
      f.show(tester);
      await f.settle(tester);
      expect(f.host.rendererLost, isFalse);
      expect(f.web.controllers, hasLength(2));
      await f.ready(tester);
    } finally {
      // Resume only after the assertions: cancellation itself is not the
      // native resource barrier and should not keep the test's zone waiting.
      paused.resume();
      unawaited(paused.cancel());
      await tester.pump();
    }
  });

  check('a loss while foreground is never converted into automatic recovery by a later hide/show', (tester, f) async {
    f.gone(crashed: false);
    await f.settle(tester);
    f.hide(tester);
    await f.settle(tester);
    f.show(tester);
    await f.settle(tester);
    expect(f.host.rendererLost, isTrue);
    expect(f.web.controllers, hasLength(1));
  });

  check('old renderer notifications cannot retire a new ready overlay', (tester, f) async {
    f.hide(tester);
    await f.settle(tester);
    f.gone(crashed: false);
    await f.settle(tester);
    f.show(tester);
    await f.settle(tester);
    await f.ready(tester);
    final replacement = f.host.live.single;
    expect(replacement.webViewId, 2);
    f.gone(crashed: true); // old id 1, not the live replacement
    await f.settle(tester);
    expect(f.host.live.single, same(replacement));
    expect(f.host.rendererLost, isFalse);
    expect(f.web.controllers, hasLength(2));
  });

  check('prior loss callbacks do not veto a new unrelated recovery', (tester, f) async {
    f.hide(tester);
    await f.settle(tester);
    f.gone(crashed: false);
    await f.settle(tester);
    f.show(tester);
    await f.settle(tester);
    expect(f.web.controllers, hasLength(2));
    await f.ready(tester);
    f.platform.destroyGate = Completer<void>();
    f.hide(tester);
    await f.settle(tester);
    f.platform.emit(const IslandRendererGone(webViewId: 2, crashed: false));
    await f.settle(tester);
    f.gone(crashed: true); // a delayed callback from the prior loss
    await f.settle(tester);
    f.show(tester);
    await f.settle(tester);
    expect(f.web.controllers, hasLength(2));
    f.platform.destroyGate!.complete();
    await f.settle(tester);
    expect(f.web.controllers, hasLength(3));
    expect(f.host.rendererLost, isFalse);
    await f.ready(tester);
  });

  check('ordinary hidden pause and memory eviction without renderer loss keep existing behavior', (tester, f) async {
    f.hide(tester);
    await f.settle(tester);
    expect(f.host.rendererLost, isFalse);
    expect(f.web.controllers, hasLength(1));
    f.show(tester);
    await f.settle(tester);
    expect(f.web.controllers, hasLength(1), reason: 'a suspended healthy view is resumed, not replaced');
    f.hide(tester);
    await f.settle(tester);
    f.platform.emit(const IslandTrimMemory(10));
    await f.settle(tester);
    expect(f.host.rendererLost, isFalse);
    expect(f.platform.destroyed, [1]);
    f.show(tester);
    await f.settle(tester);
    expect(f.web.controllers, hasLength(2), reason: 'ordinary eviction remains reloadable');
    await f.ready(tester);
  });

  check('memory-pressure retirement already in flight is part of recovery barrier', (tester, f) async {
    f.platform.destroyGate = Completer<void>();
    f.hide(tester);
    await f.settle(tester);
    f.platform.emit(const IslandTrimMemory(10));
    await f.settle(tester);
    expect(f.host.live, isEmpty);
    expect(f.platform.destroyed, [1]);
    f.gone(crashed: false);
    await f.settle(tester);
    f.show(tester);
    await f.settle(tester);
    expect(f.host.rendererLost, isTrue);
    expect(f.web.controllers, hasLength(1));
    f.platform.destroyGate!.complete();
    await f.settle(tester);
    expect(f.web.controllers, hasLength(2));
    await f.ready(tester);
    expect(f.host.live.single.phase, IslandPhase.ready);
  });

  check('unknown termination is never evidence for automatic recovery', (tester, f) async {
    f.hide(tester);
    await f.settle(tester);
    f.platform.emit(const IslandRendererGone.unknown(webViewId: 1));
    f.gone(crashed: false);
    await f.settle(tester);
    f.show(tester);
    await f.settle(tester);
    expect(f.host.rendererLost, isTrue);
    expect(f.web.controllers, hasLength(1));
  });

  check('unknown duplicate vetoes the queued automatic recovery', (tester, f) async {
    f.hide(tester);
    await f.settle(tester);
    f.gone(crashed: false);
    f.platform.emit(const IslandRendererGone.unknown(webViewId: 1));
    await f.settle(tester);
    f.show(tester);
    await f.settle(tester);
    expect(f.host.rendererLost, isTrue);
    expect(f.web.controllers, hasLength(1));
  });

  check('pre-loss async recipe acquisition cannot attach in the next generation', (tester, f) async {
    final gate = Completer<void>();
    f.assets.recipeGate = gate;
    final stale = f.host.acquire(
      const IslandSpec(host: HostRef.local, form: IslandForm.page, slot: 'settings.section', cell: 'models'),
      url: _url,
      theme: IslandTheme.fromTheme(buildLightTheme(), textScale: 1),
    );
    await f.settle(tester);
    expect(f.assets.recipesWaiting, 1);
    f.hide(tester);
    await f.settle(tester);
    f.gone(crashed: false);
    await f.settle(tester);
    f.show(tester);
    await f.settle(tester);
    expect(f.web.controllers, hasLength(2));
    gate.complete();
    await f.settle(tester);
    expect(await stale, isNull);
    expect(f.web.controllers, hasLength(2));
    await f.ready(tester);
  });

  check('retirement waits for in-flight native attach before reusing the pool', (tester, f) async {
    final gate = Completer<void>();
    f.platform.attachGate = gate;
    final stale = f.host.acquire(
      const IslandSpec(host: HostRef.local, form: IslandForm.page, slot: 'settings.section', cell: 'models'),
      url: _url,
      theme: IslandTheme.fromTheme(buildLightTheme()),
    );
    await f.settle(tester);
    expect(f.platform.delayedAttaches, 1);
    expect(f.web.controllers, hasLength(2));
    final oldPage = f.web.controllers.last;
    f.hide(tester);
    await f.settle(tester);
    f.gone(crashed: false);
    await f.settle(tester);
    f.show(tester);
    await f.settle(tester);
    expect(f.host.rendererLost, isTrue);
    expect(f.web.controllers, hasLength(2));
    gate.complete();
    await f.settle(tester);
    expect(await stale, isNull);
    expect(oldPage.loads, isEmpty);
    expect(f.platform.destroyed, containsAll([1, 2]));
    expect(f.host.rendererLost, isFalse);
    expect(f.web.controllers, hasLength(3));
    await f.ready(tester);
  });

  check('a remaining admitted view keeps a shared pending startup when another leaves', (tester, f) async {
    const spec = IslandSpec(host: HostRef.local, form: IslandForm.page, slot: 'settings.section', cell: 'models');
    final gate = Completer<void>();
    f.platform.attachGate = gate;
    var admittedA = true;
    final first = f.host.acquire(
      spec,
      url: _url,
      theme: IslandTheme.fromTheme(buildLightTheme()),
      mayAcquire: () => admittedA,
    );
    await f.settle(tester);
    expect(f.platform.delayedAttaches, 1);
    expect(f.web.controllers, hasLength(2));
    final second = f.host.acquire(spec, url: _url, theme: IslandTheme.fromTheme(buildLightTheme()));
    await f.settle(tester);
    final shared = f.host.live.singleWhere((h) => h.spec == spec);
    expect(shared.views, 2);
    admittedA = false;
    gate.complete();
    await f.settle(tester);
    expect(await first, isNull);
    final remaining = await second;
    expect(remaining, same(shared));
    expect(f.host.live, contains(shared));
    expect(shared.views, 1);
    expect(f.web.controllers.last.loads, hasLength(1));
    expect(f.platform.destroyed, isNot(contains(2)));
    f.host.detachView(shared);
  });

  check('a shared pending startup does not load once both admissions are gone', (tester, f) async {
    const spec = IslandSpec(host: HostRef.local, form: IslandForm.page, slot: 'settings.section', cell: 'models');
    final gate = Completer<void>();
    f.platform.attachGate = gate;
    var allowed = true;
    final first = f.host.acquire(
      spec,
      url: _url,
      theme: IslandTheme.fromTheme(buildLightTheme()),
      mayAcquire: () => allowed,
    );
    await f.settle(tester);
    final second = f.host.acquire(
      spec,
      url: _url,
      theme: IslandTheme.fromTheme(buildLightTheme()),
      mayAcquire: () => allowed,
    );
    await f.settle(tester);
    expect(f.host.live.singleWhere((h) => h.spec == spec).views, 2);
    allowed = false;
    gate.complete();
    await f.settle(tester);
    expect(await first, isNull);
    expect(await second, isNull);
    expect(f.web.controllers.last.loads, isEmpty);
    expect(f.platform.destroyed, contains(2));
  });

  check('cleanup failure never auto retries, and still waits for pending start', (tester, f) async {
    final gate = Completer<void>();
    f.platform.attachGate = gate;
    final stale = f.host.acquire(
      const IslandSpec(host: HostRef.local, form: IslandForm.page, slot: 'settings.section', cell: 'models'),
      url: _url,
      theme: IslandTheme.fromTheme(buildLightTheme()),
    );
    await f.settle(tester);
    expect(f.platform.delayedAttaches, 1);
    f.platform.failDestroyId = 2;
    f.hide(tester);
    await f.settle(tester);
    f.gone(crashed: false);
    await f.settle(tester);
    f.show(tester);
    await f.settle(tester);
    f.host.reopen(); // explicit request must still wait for the pending start
    await f.settle(tester);
    expect(f.host.rendererLost, isTrue);
    expect(f.web.controllers, hasLength(2));
    gate.complete();
    await f.settle(tester);
    expect(await stale, isNull);
    expect(f.host.rendererLost, isTrue);
    expect(f.web.controllers, hasLength(2), reason: 'a failed cleanup cancels automatic/queued reopen');
    f.host.reopen(); // only a new explicit request can start a fresh view
    await f.settle(tester);
    expect(f.host.rendererLost, isFalse);
    expect(f.web.controllers, hasLength(3));
    await f.ready(tester);
  });

  check('earlier unconfirmed cleanup cannot become confirmed at the next renderer loss', (tester, f) async {
    final handle = await f.host.acquire(
      const IslandSpec(host: HostRef.local, form: IslandForm.page, slot: 'settings.section', cell: 'models'),
      url: _url,
      theme: IslandTheme.fromTheme(buildLightTheme()),
    );
    expect(handle, isNotNull);
    f.host.detachView(handle!);
    f.platform.failDestroyId = 2;
    await f.host.closeWhere((h) => identical(h, handle), IslandFailure.evicted);
    await f.settle(tester);
    expect(f.platform.destroyed, [2]);
    expect(f.host.live, isNot(contains(handle)));
    f.hide(tester);
    await f.settle(tester);
    f.gone(crashed: false);
    await f.settle(tester);
    f.show(tester);
    await f.settle(tester);
    expect(f.host.rendererLost, isTrue);
    expect(f.web.controllers, hasLength(2));
  });

  check('synchronous loss during eviction does not register a stranded owner', (tester, f) async {
    f.host.maxOverride = 1;
    f.platform.syncEvents = true;
    var fired = false;
    f.host.addListener(() {
      if (!fired && f.host.live.isEmpty) {
        fired = true;
        f.gone(crashed: true);
      }
    });
    final stale = f.host.acquire(
      const IslandSpec(host: HostRef.local, form: IslandForm.page, slot: 'settings.section', cell: 'models'),
      url: _url,
      theme: IslandTheme.fromTheme(buildLightTheme()),
    );
    await f.settle(tester);
    expect(fired, isTrue);
    expect(await stale, isNull);
    expect(f.host.rendererLost, isTrue);
    expect(f.host.live, isEmpty);
    expect(f.web.controllers, hasLength(1));
    expect(f.platform.destroyed, [1]);
  });

  check('late runtime asset from a retired page cannot inject into that page', (tester, f) async {
    final old = f.web.controllers.single;
    final gate = Completer<void>();
    f.assets.runtimeGate = gate;
    await old.finish();
    await f.settle(tester);
    expect(f.assets.runtimeWaiting, 1);
    expect(old.scripts, ['/* open bridge */']);
    f.hide(tester);
    await f.settle(tester);
    f.gone(crashed: false);
    await f.settle(tester);
    f.show(tester);
    await f.settle(tester);
    expect(f.web.controllers, hasLength(2));
    gate.complete();
    await f.settle(tester);
    expect(old.scripts, ['/* open bridge */']);
    await f.ready(tester);
    expect(f.web.controllers.last.scripts, contains('/* island runtime */'));
  }, initiallyReady: false);

  check('synchronous manual request also waits for the old retirement', (tester, f) async {
    f.platform.destroyGate = Completer<void>();
    var requested = false;
    f.host.addListener(() {
      if (f.host.rendererLost && !requested) {
        requested = true;
        f.host.reopen();
      }
    });
    f.gone(crashed: true);
    await f.settle(tester);
    expect(requested, isTrue);
    expect(f.host.rendererLost, isTrue);
    expect(f.platform.destroyed, [1]);
    expect(f.web.controllers, hasLength(1));
    f.platform.destroyGate!.complete();
    await f.settle(tester);
    expect(f.host.rendererLost, isFalse);
    expect(f.web.controllers, hasLength(2));
    await f.ready(tester);
  });

  for (final (name, reply) in <(String, Object?)>[
    ('confirmed', true),
    ('unconfirmed', false),
    ('legacy/no acknowledgement', null),
    ('channel failure', PlatformException(code: 'cleanup')),
    ('missing method', MissingPluginException()),
  ]) {
    testWidgets('Android retirement channel: $name', (tester) async {
      final before = WebViewPlatform.instance;
      final web = _IDWeb();
      WebViewPlatform.instance = web;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      const channel = MethodChannel('dsh/test/retirement');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var destroys = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case 'device':
            return {'totalMem': 8 << 30};
          case 'attach':
            return true;
          case 'destroy':
            destroys++;
            if (reply is Exception) throw reply;
            return reply;
          default:
            return null;
        }
      });
      final host = IslandHost(platform: MethodChannelIslandPlatform(channel, 'android'), assets: TestIslandAssets());
      try {
        await tester.pump();
        final handle = await host.acquire(
          const IslandSpec(host: HostRef.local, form: IslandForm.page, slot: 'settings.section', cell: 'models'),
          url: _url,
          theme: IslandTheme.fromTheme(buildLightTheme()),
        );
        expect(handle, isNotNull);
        expect(handle!.webViewId, 1);
        // The real view detaches during renderer-loss notification. This
        // standalone warm handle has no widget to release its view lease.
        host.detachView(handle);
        expect(handle.views, 0);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        await tester.pump();
        await messenger.handlePlatformMessage(
          channel.name,
          channel.codec.encodeMethodCall(const MethodCall('rendererGone', {'id': 1, 'crashed': false})),
          (_) {},
        );
        for (var i = 0; i < 5; i++) await tester.pump(const Duration(milliseconds: 10));
        expect(destroys, 1);
        expect(host.rendererLost, isTrue);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        for (var i = 0; i < 5; i++) await tester.pump(const Duration(milliseconds: 10));
        expect(host.rendererLost, reply != true);
      } finally {
        host.dispose();
        await tester.pump();
        messenger.setMockMethodCallHandler(channel, null);
        debugDefaultTargetPlatformOverride = null;
        if (before != null) WebViewPlatform.instance = before;
      }
    });
  }

  for (final (label, reply) in <(String, Object?)>[
    ('false', false),
    ('channel error', PlatformException(code: 'cleanup')),
  ]) {
    testWidgets('disposing a pool with Android $label cleanup leaves no uncaught error', (tester) async {
      final before = WebViewPlatform.instance;
      WebViewPlatform.instance = _IDWeb();
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      const channel = MethodChannel('dsh/test/dispose-retirement');
      final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var destroys = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'device') return {'totalMem': 8 << 30};
        if (call.method == 'attach') return true;
        if (call.method == 'destroy') {
          destroys++;
          if (reply is Exception) throw reply;
          return reply;
        }
        return null;
      });
      final host = IslandHost(platform: MethodChannelIslandPlatform(channel, 'android'), assets: TestIslandAssets());
      try {
        await tester.pump();
        final handle = await host.acquire(
          const IslandSpec(host: HostRef.local, form: IslandForm.page, slot: 'settings.section', cell: 'models'),
          url: _url,
          theme: IslandTheme.fromTheme(buildLightTheme()),
        );
        expect(handle?.webViewId, 1);
        host.detachView(handle!);
        host.dispose();
        for (var i = 0; i < 5; i++) await tester.pump(const Duration(milliseconds: 10));
        expect(destroys, 1);
        expect(tester.takeException(), isNull);
      } finally {
        messenger.setMockMethodCallHandler(channel, null);
        debugDefaultTargetPlatformOverride = null;
        if (before != null) WebViewPlatform.instance = before;
      }
    });
  }

  testWidgets('Android unidentified controller is not loaded or considered retired', (tester) async {
    final before = WebViewPlatform.instance;
    final web = FakeWebViewPlatform(); // no webViewIdentifier in the platform fixture
    WebViewPlatform.instance = web;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    const channel = MethodChannel('dsh/test/unidentified-retirement');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async => call.method == 'device' ? {'totalMem': 8 << 30} : null);
    final host = IslandHost(platform: MethodChannelIslandPlatform(channel, 'android'), assets: TestIslandAssets());
    try {
      await tester.pump();
      final acquired = await host.acquire(
        const IslandSpec(host: HostRef.local, form: IslandForm.page, slot: 'settings.section', cell: 'models'),
        url: _url,
        theme: IslandTheme.fromTheme(buildLightTheme()),
      );
      expect(acquired, isNull);
      expect(web.controllers.single.loads, isEmpty);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(const MethodCall('rendererGone', {'id': 1, 'crashed': false})),
        (_) {},
      );
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(host.rendererLost, isTrue);
    } finally {
      host.dispose();
      await tester.pump();
      messenger.setMockMethodCallHandler(channel, null);
      debugDefaultTargetPlatformOverride = null;
      if (before != null) WebViewPlatform.instance = before;
    }
  });

  testWidgets('a late owner release or visibility update after host disposal is harmless', (tester) async {
    final priorWeb = WebViewPlatform.instance;
    final web = _IDWeb();
    WebViewPlatform.instance = web;
    final host = IslandHost(platform: _Platform(), assets: TestIslandAssets());
    await tester.pump();
    final acquired = await host.acquire(
      const IslandSpec(host: HostRef.local, form: IslandForm.page, slot: 'settings.section', cell: 'models'),
      url: _url,
      theme: IslandTheme.fromTheme(buildLightTheme()),
    );
    expect(acquired, isNotNull);
    final handle = acquired!;
    host.dispose();
    expect(() => host.setVisible(handle, false), returnsNormally);
    expect(() => host.detachView(handle), returnsNormally);
    await tester.pump();
    if (priorWeb != null) WebViewPlatform.instance = priorWeb;
    expect(tester.takeException(), isNull);
  });
}
