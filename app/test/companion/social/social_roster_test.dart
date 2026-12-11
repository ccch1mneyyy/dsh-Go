import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/companion/companion_float.dart' show companionPackNameProvider;
import 'package:dsh_app/companion/companion_roster.dart';
import 'package:dsh_app/companion/companion_state.dart';
import 'package:dsh_app/companion/social/companion_social_controller.dart';
import 'package:dsh_app/companion/social/companion_social_roster.dart';
import 'package:dsh_app/companion/social/social_card_drafter.dart';
import 'package:dsh_app/companion/social/social_client.dart';
import 'package:dsh_app/companion/social/social_identity.dart';
import 'package:dsh_app/companion/social/social_models.dart';
import 'package:dsh_app/companion/social/social_store.dart';
import 'package:dsh_app/remote/secret_store.dart';
import 'package:dsh_app/state/workshop_account_state.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:sqlite3/sqlite3.dart';

class _Drafter implements SocialCardDrafter {
  final variants = <int>[];
  Completer<void>? wait;
  final started = Completer<void>();

  @override
  Future<SocialCard> draft({required SocialCard base, required String persona, required int variant}) async {
    variants.add(variant);
    final gate = wait;
    if (gate != null) {
      wait = null;
      started.complete();
      await gate.future;
    }
    return base.copyWith(publicPersona: '在雨中散步');
  }
}

class _HandoffDisk extends InMemorySharedPreferencesStore {
  _HandoffDisk() : super.empty();

  bool rejectNameRemoval = false;

  @override
  Future<bool> remove(String key) {
    if (key == 'flutter.companion_name' && rejectNameRemoval) {
      rejectNameRemoval = false;
      return Future.value(false);
    }
    return super.remove(key);
  }
}

class _CommitDisk extends InMemorySharedPreferencesStore {
  _CommitDisk(Map<String, Object> data, {required this.throwOnFailure}) : super.withData(data);

  final bool throwOnFailure;
  String? failNext;
  final writes = <({String operation, Object? value})>[];

  Future<bool> _write(String operation, Object? value, Future<bool> Function() save) {
    writes.add((operation: operation, value: value));
    if (failNext == operation) {
      failNext = null;
      if (throwOnFailure) throw StateError('fixture commit failure');
      return Future.value(false);
    }
    return save();
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) =>
      _write('set $key', value, () => super.setValue(valueType, key, value));

  @override
  Future<bool> remove(String key) => _write('remove $key', null, () => super.remove(key));
}

class _DraftReplies {
  bool malformed = false;
  String publicPersona = '会在雨后沿着窗边慢慢散步。';
  Object? failure;
  final calls = <({String name, bool correction, int maxTokens})>[];

  Future<String> call({
    required String system,
    required String input,
    required int maxTokens,
    Future<void>? cancelled,
  }) async {
    calls.add((
      name: (jsonDecode(input) as Map)['fishName'] as String,
      correction: system.contains('Return the complete JSON object with the specified field types.'),
      maxTokens: maxTokens,
    ));
    if (failure case final error?) throw error;
    if (malformed) return '{';
    return jsonEncode({
      'ownerAlias': '岛主',
      'publicPersona': publicPersona,
      'tags': ['散步'],
      'greetingLine': '来窗边坐一会吧。',
    });
  }
}

class _AutomaticDraftPhone {
  _AutomaticDraftPhone() : root = Directory.systemTemp.createTempSync('social-auto-draft-') {
    _start();
  }

  final Directory root;
  final secrets = MemorySecretStore();
  final replies = _DraftReplies();
  String name = '阿蓝';
  int handoff = 0;
  int inboxGets = 0;
  late ProviderContainer container;
  late SocialStore store;

  void _start() {
    container = ProviderContainer(
      overrides: [
        socialStoreProvider.overrideWith((ref) async {
          final current = store = SocialStore.open(root.path);
          ref.onDispose(current.close);
          return current;
        }),
        socialIdentityStoreProvider.overrideWithValue(secrets),
        workshopAccountStoreProvider.overrideWithValue(MemorySecretStore()),
        companionPackNameProvider.overrideWith((_) async => name),
        socialCardDrafterProvider.overrideWithValue(ModelSocialCardDrafter(replies.call, () => 'zh')),
        socialClientProvider.overrideWith((ref) {
          final client = MockClient((request) async {
            expect(request.method, 'GET');
            expect(request.url.path, endsWith('/mail'));
            inboxGets++;
            return http.Response('{"frames":[]}', 200);
          });
          ref.onDispose(client.close);
          return SocialClient(origin: Uri.parse('https://relay.invalid'), httpClient: client);
        }),
      ],
    );
  }

  CompanionSocialController get actions => container.read(companionSocialProvider.notifier);
  CompanionSocialState get state => container.read(companionSocialProvider);

  Future<void> prepare() async {
    await actions.sync();
    await actions.draftCard();
    expect(state.draft?.fishName, '阿蓝');
    expect(replies.calls, hasLength(1));
  }

  // Let sync reconcile the durable owner change without testing handoff itself.
  Future<void> select(String key, String nextName) async {
    name = nextName;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('companion_identity_handoff_v1', jsonEncode([++handoff, key]));
    await prefs.setString('companion_identity_owner', key);
    container.invalidate(companionPackNameProvider);
  }

  void restart() {
    container.dispose();
    _start();
  }

  void dispose() {
    container.dispose();
    root.deleteSync(recursive: true);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final recovery in ['manual retry', 'restart', 'another companion']) {
    test('an unusable automatic roster draft waits for $recovery', () async {
      SharedPreferences.setMockInitialValues({'companion_identity_owner': 'A'});
      final phone = _AutomaticDraftPhone();
      addTearDown(phone.dispose);
      await phone.prepare();
      phone.replies.malformed = true;
      await phone.select('B', '阿白');
      await expectLater(
        phone.actions.sync(),
        throwsA(isA<SocialException>().having((error) => error.failure, 'failure', SocialFailure.noModel)),
      );
      expect(phone.replies.calls, hasLength(3));
      expect(phone.replies.calls.skip(1).map((call) => call.name), ['阿白', '阿白']);
      expect(phone.replies.calls.skip(1).map((call) => call.correction), [false, true]);
      expect(phone.replies.calls.skip(1).map((call) => call.maxTokens), [384, 384]);
      expect(phone.store.needsRosterDraft, isTrue);
      expect(phone.state.draft, isNull);
      expect(phone.state.drafting, isFalse);

      final totals = [phone.replies.calls.length];
      final pollErrors = <Object?>[];
      for (var poll = 0; poll < 2; poll++) {
        final gets = phone.inboxGets;
        pollErrors.add(await phone.actions.sync().then<Object?>((_) => null, onError: (Object error) => error));
        totals.add(phone.replies.calls.length);
        expect(phone.inboxGets, gets + 1);
      }
      expect(
        totals,
        [3, 3, 3],
        reason:
            'Later sync failures: ${pollErrors.map((error) => error is SocialException ? error.failure.name : error?.runtimeType).toList()}',
      );
      expect(pollErrors, everyElement(isNull));

      phone.replies.malformed = false;
      switch (recovery) {
        case 'manual retry':
          await phone.actions.draftCard();
        case 'restart':
          phone.restart();
          await phone.actions.sync();
        case 'another companion':
          await phone.select('C', '阿橙');
          await phone.actions.sync();
      }
      final expectedName = recovery == 'another companion' ? '阿橙' : '阿白';
      expect(phone.replies.calls, hasLength(4));
      expect(phone.replies.calls.last.name, expectedName);
      expect(phone.state.draft?.fishName, expectedName);
      expect(phone.state.card, isNull);
      expect(phone.state.drafting, isFalse);
      expect(phone.store.needsRosterDraft, isFalse);
      await phone.actions.sync();
      expect(phone.replies.calls, hasLength(4));
    });
  }

  test('a private automatic roster draft waits for a manual retry', () async {
    SharedPreferences.setMockInitialValues({'companion_identity_owner': 'A'});
    final phone = _AutomaticDraftPhone();
    addTearDown(phone.dispose);
    await phone.prepare();
    // The existing card-visible tests use this synthetic credential-only field.
    phone.replies.publicPersona = 'sk-${'s' * 20}7';
    await phone.select('B', '阿白');
    await expectLater(
      phone.actions.sync(),
      throwsA(isA<SocialException>().having((error) => error.failure, 'failure', SocialFailure.privateText)),
    );
    expect(phone.replies.calls, hasLength(2));
    expect(phone.replies.calls.last.name, '阿白');
    expect(phone.replies.calls.last.correction, isFalse);
    expect(phone.store.needsRosterDraft, isTrue);
    expect(phone.state.draft, isNull);
    expect(phone.state.drafting, isFalse);
    final totals = [phone.replies.calls.length];
    final pollErrors = <Object?>[];
    for (var poll = 0; poll < 2; poll++) {
      final gets = phone.inboxGets;
      pollErrors.add(await phone.actions.sync().then<Object?>((_) => null, onError: (Object error) => error));
      totals.add(phone.replies.calls.length);
      expect(phone.inboxGets, gets + 1);
    }
    expect(
      totals,
      [2, 2, 2],
      reason:
          'Later sync failures: ${pollErrors.map((error) => error is SocialException ? error.failure.name : error?.runtimeType).toList()}',
    );
    expect(pollErrors, everyElement(isNull));
    phone.replies.publicPersona = '会在雨后沿着窗边慢慢散步。';
    await phone.actions.draftCard();
    expect(phone.replies.calls, hasLength(3));
    expect(phone.state.draft?.fishName, '阿白');
    expect(phone.state.draft?.publicPersona, phone.replies.publicPersona);
    expect(phone.state.card, isNull);
    expect(phone.state.drafting, isFalse);
    expect(phone.store.needsRosterDraft, isFalse);
    await phone.actions.sync();
    expect(phone.replies.calls, hasLength(3));
  });

  test('an offline automatic roster draft still retries on the next sync', () async {
    SharedPreferences.setMockInitialValues({'companion_identity_owner': 'A'});
    final phone = _AutomaticDraftPhone();
    addTearDown(phone.dispose);
    await phone.prepare();
    phone.replies.failure = const SocketException('fixture disconnected');
    await phone.select('B', '阿白');
    await expectLater(
      phone.actions.sync(),
      throwsA(isA<SocialException>().having((error) => error.failure, 'failure', SocialFailure.offline)),
    );
    expect(phone.replies.calls, hasLength(2));
    expect(phone.store.needsRosterDraft, isTrue);
    expect(phone.state.drafting, isFalse);
    phone.replies.failure = null;
    await phone.actions.sync();
    expect(phone.replies.calls, hasLength(3));
    expect(phone.state.draft?.fishName, '阿白');
    expect(phone.store.needsRosterDraft, isFalse);
  });

  test('a failed automatic roster draft save still retries on the next sync', () async {
    SharedPreferences.setMockInitialValues({'companion_identity_owner': 'A'});
    final phone = _AutomaticDraftPhone();
    addTearDown(phone.dispose);
    await phone.prepare();
    final writer = sqlite3.open('${phone.root.path}/social.sqlite');
    addTearDown(writer.close);
    writer.execute('''
      CREATE TRIGGER fail_automatic_draft_save BEFORE UPDATE OF draft ON settings
      WHEN NEW.draft IS NOT NULL
      BEGIN SELECT RAISE(ABORT,'automatic_draft_save_unavailable'); END;
    ''');
    await phone.select('B', '阿白');
    await expectLater(
      phone.actions.sync(),
      throwsA(
        isA<SqliteException>().having(
          (error) => error.toString(),
          'cause',
          contains('automatic_draft_save_unavailable'),
        ),
      ),
    );
    expect(phone.replies.calls, hasLength(2));
    expect(phone.store.needsRosterDraft, isTrue);
    expect(phone.state.draft, isNull);
    expect(phone.state.drafting, isFalse);
    writer.execute('DROP TRIGGER fail_automatic_draft_save');
    await phone.actions.sync();
    expect(phone.replies.calls, hasLength(3));
    expect(phone.state.draft?.fishName, '阿白');
    expect(phone.store.needsRosterDraft, isFalse);
  });

  testWidgets('adoption restores the right settings and changes the durable binding on A → B → A', (tester) async {
    SharedPreferences.setMockInitialValues({'companion_name': '阿蓝'});
    late WidgetRef ref;
    await tester.pumpWidget(
      ProviderScope(
        child: Consumer(
          builder: (context, r, _) {
            ref = r;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    expect(await companionAdoptIdentity(ref, 'A'), isFalse);
    final first = await currentSocialRosterOwner();
    expect(first, isNotNull);
    expect(await companionAdoptIdentity(ref, 'B'), isTrue);
    await ref.read(companionNameProvider.notifier).set('阿白');
    expect(await companionAdoptIdentity(ref, 'A'), isTrue);
    expect(ref.read(companionNameProvider), '阿蓝');
    expect(await currentSocialRosterOwner(), isNot(first));
    final version = ref.read(socialRosterChangeProvider);
    expect(await companionAdoptIdentity(ref, 'A'), isFalse);
    expect(ref.read(socialRosterChangeProvider), version);
    await companionForgetIdentity(ref, 'B');
    expect(ref.read(socialRosterChangeProvider), version);
    await companionForgetIdentity(ref, 'A');
    expect(await currentSocialRosterOwner(), isNull);
  });

  for (final scenario in ['first owner', 'new owner', 'restored marker', 'forgotten owner']) {
    for (final throwOnFailure in [false, true]) {
      testWidgets('$scenario retries a final ${throwOnFailure ? 'throw' : 'false'} write', (tester) async {
        const ownerKey = 'flutter.companion_identity_owner';
        const markerKey = 'flutter.companion_identity_handoff_v1';
        final first = scenario == 'first owner';
        final restoring = scenario == 'restored marker';
        final forgetting = scenario == 'forgotten owner';
        final target = scenario == 'new owner' ? 'B' : 'A';
        final previous = SharedPreferencesStorePlatform.instance;
        final disk = _CommitDisk(
          {
            if (!first) ownerKey: 'A',
            if (!first) markerKey: restoring ? '[7,"B"]' : '[1,"A"]',
            if (!first) 'flutter.companion_identity_v1:A': '{"name":"阿蓝","custom":"散步"}',
            if (!first) 'flutter.companion_identity_v1:B': '{"name":"阿白","custom":"唱歌"}',
            'flutter.companion_name': restoring ? '阿白' : '阿蓝',
            'flutter.companion_persona_v1': '{"custom":"散步","callMe":"屋主"}',
          },
          throwOnFailure: throwOnFailure,
        );
        SharedPreferencesStorePlatform.instance = disk;
        SharedPreferences.resetStatic();
        addTearDown(() {
          SharedPreferences.resetStatic();
          SharedPreferencesStorePlatform.instance = previous;
        });
        late WidgetRef room;
        Future<void> mount() async {
          await tester.pumpWidget(
            ProviderScope(
              child: Consumer(
                builder: (context, ref, _) {
                  room = ref;
                  return const SizedBox.shrink();
                },
              ),
            ),
          );
          await room.read(companionNameProvider.notifier).ready;
          await room.read(companionPersonaProvider.notifier).ready;
        }

        Future<void> arrive() async {
          if (forgetting) {
            await companionForgetIdentity(room, target);
          } else {
            await companionAdoptIdentity(room, target);
          }
        }

        await mount();
        final epoch = room.read(socialRosterChangeProvider);
        disk.failNext = restoring ? 'set $markerKey' : '${forgetting ? 'remove' : 'set'} $ownerKey';
        await arrive();
        expect(disk.failNext, isNull);
        expect(room.read(socialRosterChangeProvider), epoch);
        final pendingWrite = disk.writes.last;
        final failed = await disk.getAll();
        expect(failed[ownerKey], first ? isNull : 'A');
        if (restoring) expect(failed[markerKey], '[7,"B"]');
        final prefs = await SharedPreferences.getInstance();
        // The real dependency has already changed its cache, unlike the disk.
        expect(prefs.getString('companion_identity_owner'), forgetting ? isNull : target);
        final marker = prefs.getString('companion_identity_handoff_v1');
        expect(await currentSocialRosterOwner(), isNull);

        if (!forgetting) {
          await room.read(companionNameProvider.notifier).set('后来改的新名字');
          await room.read(companionPersonaProvider.notifier).set(
            const CompanionPersonaSettings(custom: '后来写的新设定', callMe: '屋主'),
          );
        }
        final beforeRetry = disk.writes.length;
        await arrive();
        expect(
          disk.writes
              .skip(beforeRetry)
              .where((write) => write.operation.endsWith(ownerKey) || write.operation.endsWith(markerKey)),
          [pendingWrite],
          reason: 'Retry the exact final write, without generating a new handoff or replaying the saved profile.',
        );
        expect(room.read(socialRosterChangeProvider), epoch + 1);
        final committed = await disk.getAll();
        expect(committed[ownerKey], forgetting ? isNull : target);
        expect(committed[markerKey], marker);
        expect(await currentSocialRosterOwner(), forgetting ? isNull : marker);
        if (!forgetting) {
          expect(room.read(companionNameProvider), '后来改的新名字');
          expect(room.read(companionPersonaProvider).custom, '后来写的新设定');
        }
        final settledWrites = disk.writes.length;
        await arrive();
        expect(room.read(socialRosterChangeProvider), epoch + 1);
        if (!forgetting) expect(disk.writes.length, settledWrites, reason: 'An unchanged adoption writes nothing.');

        await tester.pumpWidget(const SizedBox.shrink());
        SharedPreferences.resetStatic();
        await mount();
        await arrive();
        expect(await currentSocialRosterOwner(), forgetting ? isNull : marker);
        if (!forgetting) {
          expect(room.read(companionNameProvider), '后来改的新名字');
          expect(room.read(companionPersonaProvider).custom, '后来写的新设定');
          expect(disk.writes.length, settledWrites, reason: 'A cold unchanged adoption also writes nothing.');
        }
      });
    }
  }

  testWidgets('an interrupted handoff restores the original snapshot on cancellation', (tester) async {
    SharedPreferences.setMockInitialValues({
      'companion_identity_owner': 'A',
      'companion_identity_handoff_v1': '[7,"B"]',
      'companion_identity_v1:A': '{"name":"阿蓝","custom":"散步"}',
      'companion_name': '上一次切换留下的名字',
    });
    expect(await currentSocialRosterOwner(), isNull);
    late WidgetRef ref;
    await tester.pumpWidget(
      ProviderScope(
        child: Consumer(
          builder: (context, r, _) {
            ref = r;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    await companionAdoptIdentity(ref, 'A');
    expect(ref.read(companionNameProvider), '阿蓝');
    expect(ref.read(companionPersonaProvider).custom, '散步');
    expect(await currentSocialRosterOwner(), isNotNull);
  });

  testWidgets('a damaged handoff marker can be replaced without losing the current profile', (tester) async {
    SharedPreferences.setMockInitialValues({
      'companion_identity_owner': 'A',
      'companion_identity_handoff_v1': 'broken',
      'companion_name': '阿蓝',
    });
    expect(await currentSocialRosterOwner(), isNull);
    late WidgetRef ref;
    await tester.pumpWidget(
      ProviderScope(
        child: Consumer(
          builder: (context, r, _) {
            ref = r;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    await companionAdoptIdentity(ref, 'A');
    expect(await currentSocialRosterOwner(), isNotNull);
    expect(ref.read(companionNameProvider), '阿蓝');
  });

  for (final waitForName in [true, false]) {
    for (final interrupted in [true, false]) {
      final waitingFor = waitForName ? 'its pack name' : 'its model result';
      final outcome = interrupted ? 'stops after an unreconciled handoff' : 'survives a sharing preference change';
      testWidgets('a draft waiting for $waitingFor $outcome', (tester) async {
        final previous = SharedPreferencesStorePlatform.instance;
        final disk = _HandoffDisk();
        SharedPreferencesStorePlatform.instance = disk;
        SharedPreferences.resetStatic();
        addTearDown(() {
          SharedPreferences.resetStatic();
          SharedPreferencesStorePlatform.instance = previous;
        });

        final root = Directory.systemTemp.createTempSync('social-draft-resumption-');
        final store = SocialStore.open(root.path);
        final db = sqlite3.open('${root.path}/social.sqlite', mode: OpenMode.readOnly);
        addTearDown(() {
          db.close();
          store.close();
          root.deleteSync(recursive: true);
        });
        int variant() => db.select('SELECT draft_variant FROM settings').single['draft_variant'] as int;
        final client = MockClient((request) async {
          expect(request.method, 'GET');
          expect(request.url.path, endsWith('/mail'));
          return http.Response('{"frames":[]}', 200);
        });
        addTearDown(client.close);
        late final _Drafter drafter;
        late final Completer<void> readingName;
        late final Completer<String?> name;
        final container = ProviderContainer(
          overrides: [
            socialStoreProvider.overrideWith((_) async => store),
            socialIdentityStoreProvider.overrideWithValue(MemorySecretStore()),
            workshopAccountStoreProvider.overrideWithValue(MemorySecretStore()),
            companionPackNameProvider.overrideWith((_) {
              if (!readingName.isCompleted) readingName.complete();
              return name.future;
            }),
            socialCardDrafterProvider.overrideWith((_) => drafter),
            socialClientProvider.overrideWithValue(
              SocialClient(origin: Uri.parse('https://relay.invalid'), httpClient: client),
            ),
          ],
        );
        addTearDown(container.dispose);
        late WidgetRef room;
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: Consumer(
              builder: (context, ref, _) {
                room = ref;
                return const SizedBox.shrink();
              },
            ),
          ),
        );

        await tester.runAsync(() async {
          const watchdog = Duration(seconds: 5);
          drafter = _Drafter();
          readingName = Completer<void>();
          name = Completer<String?>();
          final releaseModel = Completer<void>();
          expect(await companionAdoptIdentity(room, 'A').timeout(watchdog), isFalse);
          expect(await currentSocialRosterOwner(), isNotNull);
          if (!waitForName) {
            await room.read(companionNameProvider.notifier).set('阿蓝');
            drafter.wait = releaseModel;
          }
          final actions = room.read(companionSocialProvider.notifier);
          await actions.sync().timeout(watchdog);
          expect(room.read(companionSocialProvider).draft, isNull);
          expect(room.read(companionSocialProvider).sharePulse, isTrue);
          expect((drafter.variants.length, variant()), (0, 0));
          final generation = store.rosterGeneration;
          final epoch = room.read(socialRosterChangeProvider);
          final pending = actions.draftCard().then<Object?>((_) => null, onError: (Object error) => error);
          try {
            await (waitForName ? readingName.future : drafter.started.future).timeout(watchdog);
            expect(room.read(companionSocialProvider).drafting, isTrue);
            final alreadyStarted = waitForName ? 0 : 1;
            expect((drafter.variants.length, variant()), (alreadyStarted, alreadyStarted));
            if (interrupted) {
              disk.rejectNameRemoval = true;
              expect(await companionAdoptIdentity(room, 'B').timeout(watchdog), isFalse);
              expect(disk.rejectNameRemoval, isFalse);
              expect(await currentSocialRosterOwner(), isNull);
              expect(room.read(socialRosterChangeProvider), epoch);
              // No controller action observes this durable handoff before resumption.
              expect(store.rosterGeneration, generation);
            } else {
              await actions.setSharePulse(false).timeout(watchdog);
              expect(room.read(companionSocialProvider).sharePulse, isFalse);
              expect(store.rosterGeneration, generation);
            }
            if (waitForName) {
              name.complete('阿蓝');
            } else {
              releaseModel.complete();
            }
            expect(await pending.timeout(watchdog), isNull);
            final saved = store.snapshot(DateTime(2026, 12, 9));
            final current = room.read(companionSocialProvider);
            expect(current.drafting, isFalse);
            if (interrupted) {
              expect((drafter.variants.length, variant()), (alreadyStarted, alreadyStarted));
              expect(saved.draft, isNull);
              expect(current.draft, isNull);
            } else {
              expect((drafter.variants.length, variant()), (1, 1));
              expect(saved.draft?.fishName, '阿蓝');
              expect(current.draft?.fishName, '阿蓝');
              expect(saved.sharePulse, isFalse);
              expect(store.rosterGeneration, generation);
            }
          } finally {
            if (!name.isCompleted) name.complete('阿蓝');
            if (!releaseModel.isCompleted) releaseModel.complete();
            await pending.timeout(watchdog);
          }
        });
      });
    }
  }

  testWidgets('a late draft stays withdrawn after the room reconciles an incomplete handoff', (tester) async {
    final previous = SharedPreferencesStorePlatform.instance;
    final disk = _HandoffDisk();
    SharedPreferencesStorePlatform.instance = disk;
    SharedPreferences.resetStatic();
    addTearDown(() {
      SharedPreferences.resetStatic();
      SharedPreferencesStorePlatform.instance = previous;
    });

    final root = Directory.systemTemp.createTempSync('social-draft-handoff-');
    final store = SocialStore.open(root.path);
    addTearDown(() {
      store.close();
      root.deleteSync(recursive: true);
    });
    final client = MockClient((request) async {
      expect(request.method, 'GET');
      expect(request.url.path, endsWith('/mail'));
      return http.Response('{"frames":[]}', 200);
    });
    addTearDown(client.close);
    late final _Drafter drafter;
    final container = ProviderContainer(
      overrides: [
        socialStoreProvider.overrideWith((_) async => store),
        socialIdentityStoreProvider.overrideWithValue(MemorySecretStore()),
        workshopAccountStoreProvider.overrideWithValue(MemorySecretStore()),
        socialCardDrafterProvider.overrideWith((_) => drafter),
        socialClientProvider.overrideWithValue(
          SocialClient(origin: Uri.parse('https://relay.invalid'), httpClient: client),
        ),
      ],
    );
    addTearDown(container.dispose);
    late WidgetRef room;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: Consumer(
          builder: (context, ref, _) {
            room = ref;
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    await tester.runAsync(() async {
      // Both model gates must deliver their completions in this real async zone.
      drafter = _Drafter();
      await companionAdoptIdentity(room, 'A');
      await room.read(companionNameProvider.notifier).set('阿蓝');
      final actions = room.read(companionSocialProvider.notifier);
      await actions.sync();
      await actions.draftCard();
      expect(room.read(companionSocialProvider).draft?.fishName, '阿蓝');
      final generation = store.rosterGeneration;
      final epoch = room.read(socialRosterChangeProvider);
      final release = drafter.wait = Completer<void>();
      final oldDraft = actions.draftCard();
      const watchdog = Duration(seconds: 5);
      try {
        await drafter.started.future.timeout(watchdog);
        disk.rejectNameRemoval = true;
        expect(await companionAdoptIdentity(room, 'B').timeout(watchdog), isFalse);
        expect(disk.rejectNameRemoval, isFalse);
        expect(await currentSocialRosterOwner(), isNull);
        expect(room.read(socialRosterChangeProvider), epoch);
        await actions.sync().timeout(watchdog);
        expect(store.rosterGeneration, generation + 1);
        expect(room.read(companionSocialProvider).draft, isNull);
      } finally {
        release.complete();
        await oldDraft.timeout(watchdog);
      }

      expect(store.snapshot(DateTime(2026, 12, 9)).draft, isNull);
      expect(room.read(companionSocialProvider).draft, isNull);
    });
  });

  testWidgets('a reconciled handoff skips a draft still waiting for its pack name', (tester) async {
    final previous = SharedPreferencesStorePlatform.instance;
    final disk = _HandoffDisk();
    SharedPreferencesStorePlatform.instance = disk;
    SharedPreferences.resetStatic();
    addTearDown(() {
      SharedPreferences.resetStatic();
      SharedPreferencesStorePlatform.instance = previous;
    });

    final root = Directory.systemTemp.createTempSync('social-draft-pack-name-');
    final store = SocialStore.open(root.path);
    final db = sqlite3.open('${root.path}/social.sqlite', mode: OpenMode.readOnly);
    addTearDown(() {
      db.close();
      store.close();
      root.deleteSync(recursive: true);
    });
    int variant() => db.select('SELECT draft_variant FROM settings').single['draft_variant'] as int;
    final client = MockClient((request) async {
      expect(request.method, 'GET');
      expect(request.url.path, endsWith('/mail'));
      return http.Response('{"frames":[]}', 200);
    });
    addTearDown(client.close);
    final drafter = _Drafter();
    late final Completer<void> readingName;
    late final Completer<String?> name;
    late WidgetRef room;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          socialStoreProvider.overrideWith((_) async => store),
          socialIdentityStoreProvider.overrideWithValue(MemorySecretStore()),
          workshopAccountStoreProvider.overrideWithValue(MemorySecretStore()),
          companionPackNameProvider.overrideWith((_) {
            if (!readingName.isCompleted) readingName.complete();
            return name.future;
          }),
          socialCardDrafterProvider.overrideWithValue(drafter),
          socialClientProvider.overrideWithValue(
            SocialClient(origin: Uri.parse('https://relay.invalid'), httpClient: client),
          ),
        ],
        child: Consumer(
          builder: (context, ref, _) {
            room = ref;
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    await tester.runAsync(() async {
      const watchdog = Duration(seconds: 5);
      readingName = Completer<void>();
      name = Completer<String?>();
      await companionAdoptIdentity(room, 'A').timeout(watchdog);
      expect(await currentSocialRosterOwner(), isNotNull);
      expect(room.read(companionNameProvider), isNull);
      final actions = room.read(companionSocialProvider.notifier);
      await actions.sync().timeout(watchdog);
      final generation = store.rosterGeneration;
      final epoch = room.read(socialRosterChangeProvider);

      final oldDraft = actions.draftCard();
      try {
        await readingName.future.timeout(watchdog);
        expect(room.read(companionSocialProvider).drafting, isTrue);
        expect((drafter.variants.length, variant()), (0, 0));
        disk.rejectNameRemoval = true;
        expect(await companionAdoptIdentity(room, 'B').timeout(watchdog), isFalse);
        expect(disk.rejectNameRemoval, isFalse);
        expect(await currentSocialRosterOwner(), isNull);
        expect(room.read(socialRosterChangeProvider), epoch);
        await actions.sync().timeout(watchdog);
        expect(store.rosterGeneration, generation + 1);
        expect(room.read(companionSocialProvider).drafting, isFalse);
        expect((drafter.variants.length, variant()), (0, 0));
      } finally {
        name.complete('阿蓝');
        await oldDraft.timeout(watchdog);
      }
      expect(store.snapshot(DateTime(2026, 12, 9)).draft, isNull);
      expect(room.read(companionSocialProvider).draft, isNull);
      expect((drafter.variants.length, variant()), (0, 0));
    });
  });

  test('late draft cannot cross a switch; offline withdrawal is retried before a fresh confirmation', () async {
    SharedPreferences.setMockInitialValues({'companion_identity_owner': 'A'});
    final prefs = await SharedPreferences.getInstance();
    final secrets = MemorySecretStore();
    final root = Directory.systemTemp.createTempSync('social-roster-');
    final drafter = _Drafter();
    String currentName = '阿蓝';
    String? hosted;
    var denyDelete = false;
    final deleted = Completer<void>();
    ProviderContainer phone() => ProviderContainer(
      overrides: [
        socialStoreProvider.overrideWith((ref) async {
          final db = SocialStore.open(root.path);
          ref.onDispose(db.close);
          return db;
        }),
        socialIdentityStoreProvider.overrideWithValue(secrets),
        workshopAccountStoreProvider.overrideWithValue(MemorySecretStore()),
        companionPackNameProvider.overrideWith((_) async => currentName),
        socialCardDrafterProvider.overrideWithValue(drafter),
        socialClientProvider.overrideWith((ref) {
          final client = MockClient((request) async {
            if (request.method == 'PUT') {
              hosted = utf8.decode(request.bodyBytes);
            } else if (request.method == 'DELETE') {
              if (!deleted.isCompleted) deleted.complete();
              if (denyDelete) throw http.ClientException('offline');
              hosted = null;
            } else if (request.url.path.endsWith('/mail')) {
              return http.Response('{"frames":[]}', 200);
            }
            return http.Response('{}', 200);
          });
          ref.onDispose(client.close);
          return SocialClient(origin: Uri.parse('https://worker.invalid'), httpClient: client);
        }),
      ],
    );
    var container = phone();
    addTearDown(() {
      container.dispose();
      root.deleteSync(recursive: true);
    });
    CompanionSocialController actions() => container.read(companionSocialProvider.notifier);
    CompanionSocialState state() => container.read(companionSocialProvider);
    await actions().sync();
    await actions().draftCard();
    final old = state().draft!;
    await actions().publishCard(old);
    expect((jsonDecode(hosted!) as Map)['fishName'], '阿蓝');
    final previouslyHosted = hosted;

    final wait = drafter.wait = Completer<void>();
    final staleAttempt = actions().draftCard();
    final finished = expectLater(staleAttempt, completes);
    await drafter.started.future;
    currentName = '阿白';
    denyDelete = true;
    await prefs.setString('companion_identity_owner', 'B');
    container.invalidate(companionPackNameProvider);
    container.read(socialRosterChangeProvider.notifier).changed();
    await deleted.future.timeout(const Duration(seconds: 10));
    wait.complete();
    await finished;
    expect(state().card, isNull);
    await actions().publishCard(old.copyWith(ownerAlias: '旧窗口'));
    expect(state().card, isNull);
    expect(state().visitFailure, isNull);
    expect(state().hostingPending, isTrue);
    expect(hosted, previouslyHosted);

    container.dispose();
    denyDelete = false;
    container = phone();
    await actions().sync();
    expect(hosted, isNull);
    expect(state().draft?.fishName, '阿白');
    final confirmed = state().draft!.copyWith(ownerAlias: '岛主');
    await actions().publishCard(confirmed);
    final wire = jsonDecode(hosted!) as Map;
    expect(wire['fishName'], '阿白');
    expect(wire['ownerAlias'], '岛主');
    expect(wire.containsKey('localDraftGeneration'), isFalse);
  });
}
