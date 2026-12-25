import 'dart:async';

import 'package:dsh_app/state/balance_state.dart';
import 'package:dsh_app/ui/chat/balance_widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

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

List<MethodCall> _launchResult(WidgetTester tester, Future<bool> Function() result) {
  const channel = MethodChannel('plugins.flutter.io/url_launcher');
  final calls = <MethodCall>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) {
    calls.add(call);
    return result();
  });
  addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null));
  return calls;
}

Future<void> _openEntry(WidgetTester tester, {required bool settings}) async {
  usePhoneView(tester);
  await tester.pumpWidget(
    testApp(
      Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: settings ? const BalanceSettingsLine() : const LowBalanceBanner(),
        ),
      ),
      overrides: [balanceProvider.overrideWith(_Balance.new)],
    ),
  );
  await tester.pumpAndSettle();
  if (settings) {
    await tester.tap(find.byType(BalanceSettingsLine));
    await tester.pumpAndSettle();
    expect(find.byType(BalanceCard), findsOneWidget);
  }
}

void main() {
  setUpAll(loadTestFonts);

  const phones = TargetPlatformVariant({TargetPlatform.android, TargetPlatform.iOS});
  testWidgets('closing the low-balance banner confirms briefly without turning reminders off', (tester) async {
    await _openEntry(tester, settings: false);
    final container = ProviderScope.containerOf(tester.element(find.byType(LowBalanceBanner)), listen: false);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('去充值'), findsNothing);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('本次打开不再提醒余额'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);
    expect(container.read(balanceProvider).dismissed, isTrue);
    expect(container.read(balanceProvider).threshold, defaultLowBalanceThreshold);
  }, variant: phones);

  for (final turnOff in [false, true]) {
    testWidgets('accessible low-balance notice waits for ${turnOff ? 'turn off' : 'close'}', (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
        accessibleNavigation: true,
      );
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      await _openEntry(tester, settings: false);
      final container = ProviderScope.containerOf(tester.element(find.byType(LowBalanceBanner)), listen: false);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5));
      final choice = turnOff ? find.text('不再提醒') : find.byTooltip('关闭');
      expect(choice.hitTestable(), findsOneWidget);
      await tester.tap(choice);
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing);
      expect(container.read(balanceProvider).threshold, turnOff ? 0 : defaultLowBalanceThreshold);
    }, variant: phones);
  }

  for (final initiallyAccessible in [false, true]) {
    testWidgets('queued low-balance notice uses current accessibility (initial: $initiallyAccessible)', (tester) async {
      void accessibility(bool value) {
        tester.platformDispatcher.accessibilityFeaturesTestValue = FakeAccessibilityFeatures(accessibleNavigation: value);
      }

      accessibility(initiallyAccessible);
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
      await _openEntry(tester, settings: false);
      final context = tester.element(find.byType(LowBalanceBanner));
      final messenger = ScaffoldMessenger.of(context);
      final balance = ProviderScope.containerOf(context, listen: false);
      messenger.showSnackBar(const SnackBar(content: Text('queued first'), persist: true));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expect(find.text('queued first'), findsOneWidget);
      expect(find.text('本次打开不再提醒余额'), findsNothing);
      accessibility(!initiallyAccessible);
      await tester.pump();
      messenger.removeCurrentSnackBar();
      await tester.pumpAndSettle();
      expect(find.text('本次打开不再提醒余额'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
      if (initiallyAccessible) {
        expect(find.byType(SnackBar), findsNothing);
        expect(balance.read(balanceProvider).threshold, defaultLowBalanceThreshold);
      } else {
        expect(find.byTooltip('关闭').hitTestable(), findsOneWidget);
        await tester.tap(find.text('不再提醒'));
        await tester.pumpAndSettle();
        expect(balance.read(balanceProvider).threshold, 0);
        expect(find.byType(SnackBar), findsNothing);
      }
    }, variant: phones);
  }

  testWidgets('visible notice changes policy without closing its queued successor', (tester) async {
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await _openEntry(tester, settings: false);
    final messenger = ScaffoldMessenger.of(tester.element(find.byType(LowBalanceBanner)));
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    messenger.showSnackBar(const SnackBar(content: Text('next notice'), persist: true));
    await tester.pump(const Duration(milliseconds: 800));
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(accessibleNavigation: true);
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));
    expect(find.byTooltip('关闭').hitTestable(), findsOneWidget);
    expect(find.text('next notice'), findsNothing);
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(accessibleNavigation: false);
    await tester.pump();
    expect(find.byTooltip('关闭'), findsNothing);
    await tester.pump(const Duration(milliseconds: 1250));
    expect(find.text('本次打开不再提醒余额'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.text('next notice'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    expect(find.text('next notice'), findsOneWidget);
  }, variant: phones);

  for (final settings in [true, false]) {
    final entry = settings ? 'balance sheet' : 'low-balance banner';
    for (final outcome in ['false', 'exception', 'success']) {
      testWidgets('$entry reports browser $outcome without losing the entry', (tester) async {
        final calls = _launchResult(tester, () async {
          if (outcome == 'exception') throw PlatformException(code: 'SYNTHETIC_NO_BROWSER');
          return outcome == 'success';
        });
        await _openEntry(tester, settings: settings);
        await tester.tap(find.text('去充值'));
        await tester.pumpAndSettle();

        expect(calls, hasLength(1));
        expect(calls.single.method, 'launch');
        expect((calls.single.arguments as Map)['url'], deepSeekTopUpUrl);
        expect((calls.single.arguments as Map)['useWebView'], isFalse);
        expect((calls.single.arguments as Map)['headers'], isEmpty);
        if (outcome == 'success') {
          expect(find.text('没能打开浏览器'), findsNothing);
        } else {
          // A notice behind the modal balance sheet does not reach the user.
          expect(find.text('没能打开浏览器').hitTestable(), findsOneWidget);
          await tester.tap(find.text('关闭'));
          await tester.pumpAndSettle();
        }
        expect(find.text('去充值').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final throws in [false, true]) {
    testWidgets('dismissed balance sheet ignores late browser ${throws ? 'exception' : 'false'}', (tester) async {
      final pending = Completer<bool>();
      final calls = _launchResult(tester, () => pending.future);
      await _openEntry(tester, settings: true);
      await tester.tap(find.text('去充值'));
      await tester.pump();
      expect(calls, hasLength(1));

      Navigator.of(tester.element(find.byType(BalanceCard))).pop();
      await tester.pumpAndSettle();
      expect(find.byType(BalanceCard), findsNothing);
      if (throws) {
        pending.completeError(PlatformException(code: 'SYNTHETIC_NO_BROWSER'));
      } else {
        pending.complete(false);
      }
      await tester.pumpAndSettle();

      expect(find.text('没能打开浏览器'), findsNothing);
      expect(find.byType(BalanceSettingsLine), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
