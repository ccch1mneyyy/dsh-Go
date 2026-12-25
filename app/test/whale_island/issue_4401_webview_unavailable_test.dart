// Missing platform implementation is the actual Linux/Windows plugin boundary.
// No real account, browser, external request, or WebView is needed for this test.
import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/state/easter_egg_state.dart';
import 'package:dsh_app/ui/whale_island/whale_island_stage_sheet.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:dsh_app/whale_island/whale_island_client.dart';
import 'package:dsh_app/whale_island/whale_island_dna.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../support/test_fonts.dart';

const _dna = WhaleIslandDna(
  theme: WhaleIslandTheme.sakuraLoft,
  layout: WhaleIslandLayout.cozyLoft,
  windowStyle: WhaleIslandWindowStyle.archedFrench,
  whalePalette: WhaleIslandWhalePalette.sakuraMochi,
  whaleAccessory: WhaleIslandWhaleAccessory.starryCap,
  accentPalette: WhaleIslandAccentPalette.dustyRose,
  plantStyle: WhaleIslandPlantStyle.bonsaiPine,
  heroProp: WhaleIslandHeroProp.vinylTurntable,
  defaultMood: WhaleIslandMood.sunset,
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Widget host(ProviderContainer c, Widget page, {Locale locale = const Locale('zh', 'CN'), double textScale = 1}) =>
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          theme: withTestFonts(buildDarkTheme()),
          locale: locale,
          supportedLocales: AppLocale.supported,
          localizationsDelegates: L10n.localizationsDelegates,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: page,
        ),
      );

  test('the actual unregistered WebView platform cannot construct its controller', () {
    expect(WebViewPlatform.instance, isNull);
    expect(() => WebViewController(), throwsA(isA<AssertionError>()));
  });

  for (final guest in [false, true]) {
    testWidgets('no engine means honest static theme preview, no impossible 3D controls (guest=$guest)', (
      tester,
    ) async {
      expect(WebViewPlatform.instance, isNull);
      final scope = ProviderContainer(overrides: [whaleIslandTotalClaimedProvider.overrideWith((_) async => 0)]);
      addTearDown(scope.dispose);
      if (!guest) {
        await scope.read(easterEggProvider.notifier).ready;
        scope
            .read(easterEggProvider.notifier)
            .recordWhaleIslandClaim(
              const WhaleIslandClaimResult(
                serialNo: 42,
                githubId: 4242,
                handle: 'example',
                dna: _dna,
                dnaHash: 'fake-locally-stored',
                claimedAt: '2026-12-01T08:00:00Z',
                totalClaimed: 99,
              ),
            );
      }
      final before = scope.read(easterEggProvider).stargazer;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1120, 760);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        host(
          scope,
          WhaleIslandStageSheet(
            guest: guest ? const WhaleIslandGuest(dna: _dna, serialNo: 42, handle: 'example') : null,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 40));
      final preview = find.byKey(const ValueKey('whale-island-static-preview'));
      expect(preview, findsOneWidget, reason: 'A known missing WebView must never start a futile loading/retry cycle');
      expect(
        find.descendant(
          of: preview,
          matching: find.byWidgetPredicate(
            (w) =>
                w is Image &&
                w.image is AssetImage &&
                (w.image as AssetImage).assetName == 'assets/whale_island/covers/sakura_loft.webp',
          ),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('WebView'), findsOneWidget);
      expect(find.byKey(const ValueKey('whale-island-stage-retry')), findsNothing);
      expect(find.byKey(const ValueKey('whale-island-cam-overview')), findsNothing);
      expect(find.byKey(const ValueKey('whale-island-mood-sunset')), findsNothing);
      expect(find.byKey(const ValueKey('stargazer-certificate-plate')), findsOneWidget);
      expect(scope.read(easterEggProvider).stargazer, before);
      expect(find.byKey(const ValueKey('whale-island-poster-button')), guest ? findsNothing : findsOneWidget);
      if (!guest) {
        await tester.tap(find.byKey(const ValueKey('whale-island-poster-button')));
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('whale-island-poster-sheet')), findsOneWidget);
        expect(find.byKey(const ValueKey('whale-island-poster-cover')), findsOneWidget);
        expect(find.byKey(const ValueKey('whale-island-poster-snapshot')), findsNothing);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(tester.takeException(), isNull);
    }, variant: TargetPlatformVariant(const {TargetPlatform.linux, TargetPlatform.windows}));
  }

  testWidgets('unsupported unclaimed page keeps its own identity and verification action; localized explanation', (
    tester,
  ) async {
    final scope = ProviderContainer(overrides: [whaleIslandTotalClaimedProvider.overrideWith((_) async => 0)]);
    addTearDown(scope.dispose);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(820, 740);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(host(scope, const WhaleIslandStageSheet(), locale: const Locale('en')));
    await tester.pump(const Duration(milliseconds: 40));
    expect(find.textContaining('embedded WebView'), findsOneWidget);
    expect(find.byKey(const ValueKey('whale-island-star-cta')), findsOneWidget);
    expect(find.byKey(const ValueKey('stargazer-verify-primary')), findsOneWidget);
    expect(find.byKey(const ValueKey('whale-island-stage-retry')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('no WebView implementation is not a recoverable load failure or Retry cycle', (tester) async {
    final scope = ProviderContainer(overrides: [whaleIslandTotalClaimedProvider.overrideWith((_) async => 0)]);
    addTearDown(scope.dispose);
    await tester.pumpWidget(host(scope, const WhaleIslandStageSheet(guest: WhaleIslandGuest(dna: _dna, serialNo: 42))));
    // Allow normal async startup (the old code binds its loopback and then
    // fails at WebViewController construction). No browser or external network.
    for (var i = 0; i < 40; i++) {
      if (find.byKey(const ValueKey('whale-island-stage-retry')).evaluate().isNotEmpty ||
          find.byKey(const ValueKey('whale-island-static-preview')).evaluate().isNotEmpty) {
        break;
      }
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
      await tester.pump(const Duration(milliseconds: 30));
    }
    expect(
      find.byKey(const ValueKey('whale-island-stage-retry')),
      findsNothing,
      reason: 'A permanently absent WebView must not become a transient Retry',
    );
    expect(find.byKey(const ValueKey('whale-island-stage-loading')), findsNothing);
    expect(find.byKey(const ValueKey('whale-island-static-preview')), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  for (final size in [const Size(880, 600), const Size(320, 400)]) {
    testWidgets('large text in unsupported compact window keeps explanation and actions visible ($size)', (
      tester,
    ) async {
      final scope = ProviderContainer(overrides: [whaleIslandTotalClaimedProvider.overrideWith((_) async => 0)]);
      addTearDown(scope.dispose);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(host(scope, const WhaleIslandStageSheet(), locale: const Locale('en'), textScale: 2));
      await tester.pumpAndSettle();
      final message = find.textContaining('embedded WebView');
      final cta = find.byKey(const ValueKey('whale-island-star-cta'));
      final verify = find.byKey(const ValueKey('stargazer-verify-primary'));
      expect(message, findsOneWidget);
      expect(cta, findsOneWidget);
      expect(
        tester.getRect(message).bottom,
        lessThanOrEqualTo(tester.getRect(cta).top),
        reason: 'The unsupported explanation must not sit behind the bottom claim card',
      );
      await tester.ensureVisible(verify);
      await tester.pumpAndSettle();
      expect(verify.hitTestable(), findsOneWidget);
      await tester.ensureVisible(message);
      await tester.pumpAndSettle();
      final rect = tester.getRect(message);
      expect(rect.top, greaterThanOrEqualTo(-1));
      expect(rect.bottom, lessThanOrEqualTo(size.height + 1));
      final close = find.byKey(const ValueKey('whale-island-stage-close'));
      await tester.ensureVisible(close);
      await tester.pumpAndSettle();
      expect(close.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a supplied stage builder still mounts and keeps the interactive controls', (tester) async {
    final scope = ProviderContainer(overrides: [whaleIslandTotalClaimedProvider.overrideWith((_) async => 0)]);
    addTearDown(scope.dispose);
    final calls = <String>[];
    late WhaleIslandStageEvents events;
    await tester.pumpWidget(
      host(
        scope,
        WhaleIslandStageSheet(
          guest: const WhaleIslandGuest(dna: _dna, serialNo: 42),
          controller: WhaleIslandStageController(onCommand: (name, _) => calls.add(name)),
          stageBuilder: (_, _, e) {
            events = e;
            return const SizedBox.expand(key: ValueKey('simulated-existing-platform'));
          },
        ),
      ),
    );
    expect(find.byKey(const ValueKey('simulated-existing-platform')), findsOneWidget);
    events.onReady();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('whale-island-static-preview')), findsNothing);
    expect(find.byKey(const ValueKey('whale-island-cam-whale')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('whale-island-cam-whale')));
    await tester.pump();
    expect(calls, contains('setCamera'));
    events.onFailed('renderer_gone');
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('whale-island-stage-retry')),
      findsOneWidget,
      reason: 'Recoverable platform/renderer errors must keep retry',
    );
    expect(find.byKey(const ValueKey('whale-island-static-preview')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  }, variant: TargetPlatformVariant(const {TargetPlatform.android, TargetPlatform.iOS, TargetPlatform.macOS}));
}
