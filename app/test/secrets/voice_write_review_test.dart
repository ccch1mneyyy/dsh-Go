import 'package:dsh_app/companion/companion_voice_source.dart';
import 'package:dsh_app/speech/speech_settings.dart';
import 'package:dsh_app/ui/companion/companion_voice_page.dart';
import 'package:dsh_app/l10n/gen/app_localizations.dart';
import 'package:dsh_app/ui/theme/app_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/test_fonts.dart';

const _channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Map<String, String> values;
  late bool refuse;
  late int attempts;
  setUpAll(loadTestFonts);
  setUp(() {
    values = {};
    refuse = false;
    attempts = 0;
    SharedPreferences.setMockInitialValues({});
    messenger.setMockMethodCallHandler(_channel, (call) async {
      final args = call.arguments as Map;
      final k = args['key'] as String?;
      if (call.method == 'read') return values[k];
      if (call.method == 'write') {
        attempts++;
        if (refuse) throw PlatformException(code: 'fixture failure', message: 'synthetic refusal');
        values[k!] = args['value'] as String;
        return null;
      }
      return null;
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(_channel, null);
  });
  for (final shared in [false, true]) {
    test(
      'failed voice-key persistence returns failure and same-value retry attempts storage (shared=$shared)',
      () async {
        final c = ProviderContainer();
        addTearDown(c.dispose);
        final VoiceOutputSettingsController voice = shared
            ? c.read(speechVoiceSettingsProvider.notifier)
            : c.read(companionVoiceSettingsProvider.notifier);
        final initial = await voice.ready();
        final next = initial.copyWith(openaiKey: 'fixture-only-key');
        refuse = true;
        final Object? failed = await (voice.update(next) as Future<dynamic>);
        expect(failed, isFalse);
        expect(values.values, isNot(contains('fixture-only-key')));
        expect((await voice.ready()).openaiKey, 'fixture-only-key');
        final before = attempts;
        refuse = false;
        final Object? succeeded = await (voice.update(next) as Future<dynamic>);
        expect(succeeded, isTrue);
        expect(attempts, greaterThan(before));
        expect(values.values, contains('fixture-only-key'));
      },
    );
  }
  test('a later unrelated edit retries an unsaved key and preserves the newest settings', () async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final voice = c.read(speechVoiceSettingsProvider.notifier);
    final initial = await voice.ready();
    final next = initial.copyWith(openaiKey: 'fixture-only-key');
    refuse = true;
    expect(await voice.update(next), isFalse);
    refuse = false;
    expect(await voice.update(next.copyWith(on: !next.on)), isTrue);
    expect(values.values, contains('fixture-only-key'));
    expect((await voice.ready()).on, !next.on);
  });
  testWidgets('voice settings reports failure from the real auto-save field', (tester) async {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    final voice = c.read(speechVoiceSettingsProvider.notifier);
    await tester.runAsync(() async {
      final initial = await voice.ready();
      await voice.update(initial.copyWith(source: CompanionVoiceSource.openai));
    });
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          theme: buildDarkTheme(),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          locale: const Locale('zh'),
          home: const CompanionVoicePage(shared: true),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final field = find.byWidgetPredicate((w) => w is TextField && w.obscureText);
    expect(field, findsOneWidget);
    await tester.ensureVisible(field);
    refuse = true;
    await tester.enterText(field, 'fixture-only-key');
    await tester.pump(const Duration(milliseconds: 450));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pumpAndSettle();
    expect(values.values, isNot(contains('fixture-only-key')));
    expect(find.text('没能保存'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          theme: buildDarkTheme(),
          localizationsDelegates: L10n.localizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          locale: const Locale('zh'),
          home: const CompanionVoicePage(shared: true),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('没能保存'), findsOneWidget);
    refuse = false;
    await tester.tap(find.text('没能保存'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pumpAndSettle();
    expect(find.text('没能保存'), findsNothing);
    expect(values.values, contains('fixture-only-key'));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });
}
