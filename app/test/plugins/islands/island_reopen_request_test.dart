// ignore_for_file: depend_on_referenced_packages
import 'dart:async';

import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/plugins/seams/seams.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/ui/plugins/islands/islands.dart';
import 'package:dsh_app/ui/plugins/seats/seat_probe.dart';
import 'package:dsh_client/dsh_client.dart' show ClientInventoryTier;
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import '../../support/test_fonts.dart' show withTestFonts;
import 'support/fakes.dart';

const _models = IslandSpec(host: HostRef.local, form: IslandForm.page, slot: 'settings.section', cell: 'models');
const _schedules = IslandSpec(host: HostRef.local, form: IslandForm.page, slot: 'main', cell: 'schedules');
final _url = Uri.parse('http://127.0.0.1:3080/?token=synthetic-only');
const _channel = MethodChannel('dsh/test/island-reopen-request');

class _FixedHost extends ActiveHostController {
  @override
  HostRef build() => HostRef.local;
}

class _SetupController extends FakeWebViewController {
  _SetupController(super.params, this.webViewIdentifier, this.gate);
  final int webViewIdentifier;
  final Completer<void>? gate;

  @override
  Future<void> setJavaScriptMode(JavaScriptMode mode) async {
    await gate?.future;
    await super.setJavaScriptMode(mode);
  }
}

class _Web extends FakeWebViewPlatform {
  _Web(this.setup);
  final Completer<void>? setup;

  @override
  PlatformWebViewController createPlatformWebViewController(PlatformWebViewControllerCreationParams params) {
    final id = controllers.length + 1;
    final controller = _SetupController(params, id, id == 1 ? setup : null);
    controllers.add(controller);
    return controller;
  }
}

class _Recipes extends TestIslandAssets {
  _Recipes({required this.failOnce});
  bool failOnce;

  @override
  Future<IslandRecipeBook> get recipes async {
    if (failOnce) {
      failOnce = false;
      throw StateError('controlled pre-start recipe error');
    }
    return super.recipes;
  }
}

/// Real IslandHost/IslandView/IslandHandle and MethodChannelIslandPlatform.
/// Only the OS WebView controller and native channel replies are controlled.
class _Fixture {
  _Fixture(WidgetTester tester, {bool delaySetup = false, bool failRecipe = false, this.locale = AppLocale.en})
    : setup = delaySetup ? Completer<void>() : null {
    web = _Web(setup);
    previous = WebViewPlatform.instance;
    WebViewPlatform.instance = web;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    AppLocale.use(locale);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    messenger.setMockMethodCallHandler(_channel, (call) async {
      if (call.method == 'device') return {'totalMem': 8 << 30};
      if (call.method == 'attach') {
        attached.add((call.arguments as Map)['id'] as int);
        return true;
      }
      if (call.method == 'destroy') {
        final id = (call.arguments as Map)['id'] as int;
        destroyed.add(id);
        final gate = destroyGates[id];
        if (gate != null) await gate.future;
        final result = destroyReplies.containsKey(id) ? destroyReplies[id] : true;
        if (result is Exception) throw result;
        return result;
      }
      return null;
    });
    host = IslandHost(
      platform: MethodChannelIslandPlatform(_channel, 'android'),
      assets: _Recipes(failOnce: failRecipe),
    );
  }

  final Completer<void>? setup;
  final Locale locale;
  late final _Web web;
  late final IslandHost host;
  late final WebViewPlatform? previous;
  final specs = ValueNotifier<List<IslandSpec>>(const [_models]);
  final showProbe = ValueNotifier(false);
  final attached = <int>[];
  final destroyed = <int>[];
  final destroyGates = <int, Completer<void>>{};
  final destroyReplies = <int, Object?>{};
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  Future<void> start(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          activeHostProvider.overrideWith(_FixedHost.new),
          islandHostProvider.overrideWithValue(host),
          islandHostUrlProvider.overrideWith((ref, host) => _url),
          islandHostGateProvider.overrideWith((ref, host) => true),
          seatInventoryProvider.overrideWith(
            (ref) => const SeatInventory(
              tier: ClientInventoryTier.bridge,
              bootRev: 'stale-probe-boot',
              occupancyStale: true,
              webReachable: true,
              routeGuard: true,
            ),
          ),
          bridgeInventoryProvider.overrideWith((ref) async => null),
        ],
        child: MaterialApp(
          theme: withTestFonts(buildLightTheme()),
          locale: locale,
          supportedLocales: AppLocale.supported,
          localizationsDelegates: const [L10n.delegate, ...GlobalMaterialLocalizations.delegates],
          home: Scaffold(
            body: Stack(
              children: [
                ValueListenableBuilder<List<IslandSpec>>(
                  valueListenable: specs,
                  builder: (_, list, _) => Column(
                    children: [
                      for (var i = 0; i < list.length; i++)
                        Expanded(
                          child: IslandView(key: ValueKey(i), spec: list[i], fallback: (_) => const Text('fallback')),
                        ),
                    ],
                  ),
                ),
                Positioned(
                  left: 0,
                  top: 0,
                  child: ValueListenableBuilder<bool>(
                    valueListenable: showProbe,
                    builder: (_, shown, _) => shown ? const SeatProbe() : const SizedBox.shrink(),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await settle(tester);
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
  }

  void hide(WidgetTester tester) {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
  }

  void show(WidgetTester tester) {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  }

  Future<void> gone(WidgetTester tester, int id, {bool crashed = true}) async {
    await messenger.handlePlatformMessage(
      _channel.name,
      _channel.codec.encodeMethodCall(MethodCall('rendererGone', {'id': id, 'crashed': crashed})),
      (_) {},
    );
    await settle(tester);
  }

  Future<void> ready(WidgetTester tester) async {
    final page = web.controllers.last;
    expect(page.loads, hasLength(1));
    await page.finish();
    await settle(tester);
    page.post('{"t":"ready","slot":"settings.section","found":1}');
    await settle(tester);
    expect(host.live.last.phase, IslandPhase.ready);
  }

  Future<void> dispose(WidgetTester tester) async {
    if (setup case final gate? when !gate.isCompleted) gate.complete();
    for (final gate in destroyGates.values) {
      if (!gate.isCompleted) gate.complete();
    }
    show(tester);
    await tester.pumpWidget(const SizedBox());
    host.dispose();
    await settle(tester);
    specs.dispose();
    showProbe.dispose();
    messenger.setMockMethodCallHandler(_channel, null);
    debugDefaultTargetPlatformOverride = null;
    if (previous != null) WebViewPlatform.instance = previous!;
    AppLocale.use(AppLocale.zhCN);
  }
}

Finder get _reopen => find.widgetWithText(TextButton, appL10n.pluginsReopen);
Finder get _loading => find.widgetWithText(TextButton, appL10n.pluginsLoading);

void main() {
  for (final (name, reply) in <(String, Object?)>[
    ('false', false),
    ('legacy null', null),
    ('channel failure', PlatformException(code: 'cleanup')),
    ('missing native method', MissingPluginException()),
  ]) {
    testWidgets('late controller identity: $name must not strand the already mounted view', (tester) async {
      final f = _Fixture(tester, delaySetup: true);
      f.destroyReplies[1] = reply;
      try {
        await f.start(tester);
        expect(f.web.controllers, hasLength(1));
        expect(f.host.live.single.webViewId, isNull, reason: 'controller setup has not published its identity');
        expect(f.web.controllers.single.loads, isEmpty);
        f.hide(tester);
        await f.settle(tester);
        await f.gone(tester, 1, crashed: false);
        f.show(tester);
        await f.settle(tester);
        expect(f.host.rendererLost, isTrue);
        expect(f.destroyed, isEmpty);
        expect(f.web.controllers, hasLength(1));
        f.setup!.complete();
        await f.settle(tester);
        expect(f.destroyed, [1]);
        expect(f.web.controllers, hasLength(1), reason: 'unconfirmed retirement may not auto-reopen');
        expect(f.host.rendererLost, isTrue);
        expect(f.web.controllers.single.loads, isEmpty, reason: 'the old controller was never loaded');
        expect(tester.takeException(), isNull, reason: 'acquisition errors must not escape the mounted view');

        // Do not remount: the same State must stop waiting for the failed
        // acquisition and actually obtain another handle on explicit reopen.
        await tester.tap(_reopen);
        await f.settle(tester);
        expect(f.web.controllers, hasLength(2));
        expect(f.host.rendererLost, isFalse);
        expect(f.attached, [2]);
        await f.ready(tester);

        // A later confirmed non-crash exit does not erase the old uncertainty.
        if (name == 'false') {
          f.hide(tester);
          await f.settle(tester);
          await f.gone(tester, 2, crashed: false);
          f.show(tester);
          await f.settle(tester);
          expect(f.host.rendererLost, isTrue);
          expect(f.web.controllers, hasLength(2));
          await tester.tap(_reopen);
          await f.settle(tester);
          expect(f.web.controllers, hasLength(3));
          await f.ready(tester);
        }
        expect(tester.takeException(), isNull);
      } finally {
        await f.dispose(tester);
      }
    });
  }

  for (final confirmed in [true, false]) {
    testWidgets('queued manual reopen is visible and confirmed=$confirmed', (tester) async {
      final f = _Fixture(tester);
      final gate = f.destroyGates[1] = Completer<void>();
      f.destroyReplies[1] = confirmed;
      try {
        await f.start(tester);
        await f.ready(tester);
        await f.gone(tester, 1);
        expect(f.destroyed, [1]);
        await tester.tap(_reopen);
        await f.settle(tester);
        expect(f.host.rendererLost, isTrue);
        expect(f.web.controllers, hasLength(1));
        expect(_reopen, findsNothing);
        expect(_loading, findsOneWidget);
        expect(tester.widget<TextButton>(_loading).onPressed, isNull);

        // A second view mounted during the wait sees the same request,
        // not a skeleton/fallback or a different independently queued reopen.
        f.specs.value = const [_models, _schedules];
        await f.settle(tester);
        expect(_loading, findsNWidgets(2));
        expect(f.web.controllers, hasLength(1));
        gate.complete();
        await f.settle(tester);

        if (!confirmed) {
          expect(f.host.rendererLost, isTrue);
          expect(f.web.controllers, hasLength(1));
          expect(_loading, findsNothing);
          expect(find.text(appL10n.commonFailedTryAgain), findsNWidgets(2));
          expect(_reopen, findsNWidgets(2));
          expect(tester.widget<TextButton>(_reopen.first).onPressed, isNotNull);
          // The refusal must survive extra frames and hide/show. No
          // automatic or queued request may create another WebView.
          f.hide(tester);
          await f.settle(tester);
          f.show(tester);
          await f.settle(tester);
          expect(f.web.controllers, hasLength(1));
          await tester.tap(_reopen.last);
          await f.settle(tester);
        }
        expect(f.host.rendererLost, isFalse);
        expect(f.web.controllers, hasLength(3), reason: 'one new handle per distinct admitted view');
        expect(f.attached, [1, 2, 3]);
        expect(f.destroyed, [1]);
        expect(f.web.controllers.skip(1).every((p) => p.loads.length == 1), isTrue);
        expect(_reopen, findsNothing);
        expect(find.text(appL10n.commonFailedTryAgain), findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        await f.dispose(tester);
      }
    });
  }

  testWidgets('a pre-controller recipe error falls back and a changed spec can acquire', (tester) async {
    final f = _Fixture(tester, failRecipe: true);
    try {
      await f.start(tester);
      expect(f.web.controllers, isEmpty);
      expect(tester.takeException(), isNull);
      expect(find.text('fallback'), findsOneWidget);
      f.specs.value = const [_schedules];
      await f.settle(tester);
      expect(f.web.controllers, hasLength(1));
      expect(f.web.controllers.single.loads, hasLength(1));
      expect(f.host.rendererLost, isFalse);
      expect(find.text('fallback'), findsNothing);
    } finally {
      await f.dispose(tester);
    }
  });

  for (final phase in ['already mounted', 'lost', 'pending', 'refused']) {
    testWidgets('actual one-pixel SeatProbe finishes without a closed-page control: $phase', (tester) async {
      final f = _Fixture(tester);
      try {
        await f.start(tester);
        await f.ready(tester);
        if (phase == 'already mounted') {
          f.showProbe.value = true;
          await f.settle(tester);
          expect(f.web.controllers, hasLength(2));
          expect(f.host.live.any((handle) => handle.spec.form == IslandForm.probe), isTrue);
        } else if (phase == 'pending' || phase == 'refused') {
          f.destroyGates[1] = Completer<void>();
          f.destroyReplies[1] = phase == 'pending';
        }
        await f.gone(tester, 1);
        if (phase == 'pending' || phase == 'refused') {
          f.host.reopen();
          await f.settle(tester);
          if (phase == 'refused') {
            f.destroyGates[1]!.complete();
            await f.settle(tester);
          }
        }
        expect(f.host.rendererLost, isTrue);
        final before = f.web.controllers.length;
        f.showProbe.value = true;
        await f.settle(tester);
        final probe = find.byType(SeatProbe);
        expect(probe, findsOneWidget);
        // The real SeatProbe fallback calls _finish for this boot revision.
        // It is one pixel, never a usable Reopen surface.
        expect(find.descendant(of: probe, matching: find.byType(IslandView)), findsNothing);
        expect(tester.takeException(), isNull);
        expect(f.web.controllers, hasLength(before));
        expect(f.host.live, isEmpty);
        if (phase == 'pending') {
          f.destroyGates[1]!.complete();
        } else {
          f.host.reopen();
        }
        await f.settle(tester);
        expect(f.host.rendererLost, isFalse);
        expect(f.web.controllers, hasLength(before + 1), reason: 'only the visible page comes back');
        expect(f.host.live.single.spec, _models);
        expect(find.descendant(of: probe, matching: find.byType(IslandView)), findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        await f.dispose(tester);
      }
    });
  }

  // Keep representative failing locales at the shortest tested body, plus
  // the normal-height control. test_fonts.dart names the real loaded fonts
  // on component styles as well as ordinary theme text.
  for (final (locale, height) in [
    (AppLocale.en, 180.0),
    (AppLocale.ru, 180.0),
    (AppLocale.es, 180.0),
    (AppLocale.en, 320.0),
  ]) {
    testWidgets('refused reopen remains reachable with real fonts, $locale, 320×$height at 2×', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(320, height);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final f = _Fixture(tester, locale: locale);
      final gate = f.destroyGates[1] = Completer<void>();
      f.destroyReplies[1] = false;
      try {
        await f.start(tester);
        final scaffold = find.byType(Scaffold);
        expect(tester.getSize(scaffold), Size(320, height));
        expect(MediaQuery.textScalerOf(tester.element(scaffold)).scale(10), 20);
        await f.ready(tester);
        await f.gone(tester, 1);
        expect(tester.takeException(), isNull, reason: 'ordinary closed UI fits');
        await tester.tap(_reopen);
        await f.settle(tester);
        expect(_loading, findsOneWidget);
        expect(tester.takeException(), isNull, reason: 'pending UI fits');
        gate.complete();
        await f.settle(tester);
        expect(f.host.rendererLost, isTrue);
        expect(find.text(appL10n.commonFailedTryAgain), findsOneWidget);
        expect(tester.takeException(), isNull, reason: 'refused feedback must not overflow');

        // Exercise a real gesture rather than only inspecting the widget tree:
        // small screens must be able to scroll to and tap the explicit action.
        if (_reopen.hitTestable().evaluate().isEmpty) {
          await tester.drag(find.byType(Scrollable).first, const Offset(0, -300));
          await tester.pumpAndSettle();
        }
        expect(_reopen.hitTestable(), findsOneWidget);
        await tester.tap(_reopen.hitTestable());
        await f.settle(tester);
        expect(f.host.rendererLost, isFalse);
        expect(f.web.controllers, hasLength(2));
        expect(f.web.controllers.last.loads, hasLength(1));
        expect(tester.takeException(), isNull);
      } finally {
        await f.dispose(tester);
      }
    });
  }
}
