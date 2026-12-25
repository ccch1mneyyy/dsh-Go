import 'package:dsh_app/state/balance_state.dart';
import 'package:dsh_app/ui/chat/balance_widgets.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:dsh_app/l10n/gen/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/harness.dart';

class _Balance extends BalanceController {
  @override
  BalanceState build() => const BalanceState(
    status: BalanceStatus.ok,
    balance: DeepSeekBalance(currency: 'CNY', total: 3.2),
  );
  @override
  Future<void> refresh() async {}
}

Future<ProviderContainer> open(
  WidgetTester tester, {
  required Locale locale,
  required Size logicalSize,
  required double scale,
  bool accessible = false,
  bool keyboard = false,
  bool ohos = false,
}) async {
  SharedPreferences.setMockInitialValues({});
  tester.view.devicePixelRatio = 2;
  tester.view.physicalSize = logicalSize * 2;
  tester.view.padding = FakeViewPadding(top: 48, bottom: keyboard ? 0 : 32);
  tester.view.viewPadding = const FakeViewPadding(top: 48, bottom: 32);
  if (keyboard) tester.view.viewInsets = const FakeViewPadding(bottom: 460);
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = scale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  tester.platformDispatcher.accessibilityFeaturesTestValue = FakeAccessibilityFeatures(
    accessibleNavigation: accessible,
  );
  addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
  final container = ProviderContainer(overrides: [balanceProvider.overrideWith(_Balance.new)]);
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: testTheme(Brightness.light).copyWith(platform: ohos ? themePlatformFor('ohos') : null),
        locale: locale,
        supportedLocales: L10n.supportedLocales,
        localizationsDelegates: L10n.localizationsDelegates,
        home: Scaffold(
          body: Column(
            children: [
              const Expanded(child: SizedBox()),
              const LowBalanceBanner(),
              if (keyboard) const SizedBox(height: 44, child: TextField()),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final context = tester.element(find.byType(LowBalanceBanner));
  final l10n = L10n.of(context);
  if (ohos) expect(Theme.of(context).platform, TargetPlatform.android);
  await tester.tap(find.descendant(of: find.byType(LowBalanceBanner), matching: find.byTooltip(l10n.commonClose)));
  await tester.pumpAndSettle();
  expect(find.byType(SnackBar), findsOneWidget);
  expect(find.text(l10n.viewBalanceBannerHidden), findsOneWidget);
  return container;
}

void main() {
  setUpAll(loadTestFonts);
  for (final variant in [
    (locale: const Locale('en'), size: const Size(390, 844), scale: 1.0, keyboard: true, ohos: false),
    (locale: const Locale('zh', 'CN'), size: const Size(320, 568), scale: 1.0, keyboard: false, ohos: true),
    (locale: const Locale('ru'), size: const Size(320, 568), scale: 2.0, keyboard: false, ohos: false),
  ]) {
    testWidgets('independent ordinary timeout $variant', (tester) async {
      final c = await open(
        tester,
        locale: variant.locale,
        logicalSize: variant.size,
        scale: variant.scale,
        keyboard: variant.keyboard,
        ohos: variant.ohos,
      );
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(milliseconds: 1050));
      expect(find.byType(SnackBar), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 550));
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
      expect(c.read(balanceProvider).dismissed, isTrue);
      expect(c.read(balanceProvider).threshold, defaultLowBalanceThreshold);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getDouble('low_balance_threshold'), isNull);
      expect(tester.takeException(), isNull);
    });
  }
  for (final locale in L10n.supportedLocales) {
    testWidgets('independent accessibility narrow phone large text $locale', (tester) async {
      final c = await open(tester, locale: locale, logicalSize: const Size(320, 568), scale: 2, accessible: true);
      expect(tester.takeException(), isNull);
      await tester.pump(const Duration(seconds: 8));
      final bar = find.byType(SnackBar);
      expect(bar, findsOneWidget);
      final l10n = L10n.of(tester.element(bar));
      final action = find.descendant(of: bar, matching: find.text(l10n.viewBalanceTurnOff));
      final icon = find.descendant(of: bar, matching: find.byType(IconButton));
      expect(icon.hitTestable(), findsOneWidget);
      expect(action.hitTestable(), findsOneWidget);
      final bounds = tester.getRect(bar);
      for (final control in [icon, action]) {
        final rect = tester.getRect(control);
        expect(rect.left, greaterThanOrEqualTo(bounds.left));
        expect(rect.right, lessThanOrEqualTo(bounds.right));
      }
      await tester.tap(icon);
      await tester.pumpAndSettle();
      expect(bar, findsNothing);
      expect(c.read(balanceProvider).threshold, defaultLowBalanceThreshold);
      expect((await SharedPreferences.getInstance()).getDouble('low_balance_threshold'), isNull);
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets('Russian narrow accessible action can be used after its ordinary deadline', (tester) async {
    final c = await open(
      tester,
      locale: const Locale('ru'),
      logicalSize: const Size(320, 568),
      scale: 2,
      accessible: true,
    );
    await tester.pump(const Duration(seconds: 8));
    final l10n = L10n.of(tester.element(find.byType(SnackBar)));
    await tester.tap(find.text(l10n.viewBalanceTurnOff));
    await tester.pumpAndSettle();
    expect(c.read(balanceProvider).threshold, 0);
    expect((await SharedPreferences.getInstance()).getDouble('low_balance_threshold'), 0);
    expect(find.byType(SnackBar), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets('independent ordinary action commits threshold persistently', (tester) async {
    final c = await open(tester, locale: const Locale('en'), logicalSize: const Size(390, 844), scale: 1);
    await tester.tap(find.text('Turn off'));
    await tester.pumpAndSettle();
    expect(c.read(balanceProvider).threshold, 0);
    expect((await SharedPreferences.getInstance()).getDouble('low_balance_threshold'), 0);
    expect(find.byType(SnackBar), findsNothing);
  });
}
