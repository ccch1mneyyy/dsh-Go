import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dsh_app/companion/social/companion_social_controller.dart';
import 'package:dsh_app/companion/social/diplomatic_runner.dart';
import 'package:dsh_app/companion/social/social_card_codec.dart';
import 'package:dsh_app/companion/social/social_client.dart';
import 'package:dsh_app/companion/social/social_generation.dart' show SocialModel;
import 'package:dsh_app/companion/social/social_identity.dart';
import 'package:dsh_app/companion/social/social_invite_code.dart';
import 'package:dsh_app/companion/social/social_mail.dart';
import 'package:dsh_app/companion/social/social_models.dart';
import 'package:dsh_app/companion/social/social_store.dart';
import 'package:dsh_app/companion/social/social_visit_memory.dart';
import 'package:dsh_app/remote/secret_store.dart';
import 'package:dsh_app/secrets/secure_storage.dart';
import 'package:dsh_app/state/android_features.dart';
import 'package:dsh_app/state/credential_recovery.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _watchdog = Duration(seconds: 10);
const _secretsChannel = MethodChannel('dsh/secrets');
const _pathsChannel = MethodChannel('plugins.flutter.io/path_provider');

class _Gate {
  final entered = Completer<void>();
  final release = Completer<void>();
}

// The real OH adapter and recovery entry share the native queue. Recovery may
// report an error after unlinking; the next reader must consult the actual vault.
class _Vault {
  final values = <String, String>{};
  String? readFailure;
  String? recoveryFailure;
  String? failureAfterClear;
  int recoveries = 0, identityReads = 0, identityWrites = 0;
  _Gate? nextRecovery, activeRecovery;
  Future<void> _tail = Future<void>.value();

  Future<Object?> handle(MethodCall call) {
    final args = call.arguments as Map? ?? const {};
    if (args['key'] == socialIdentityKey) {
      if (call.method == 'read') identityReads++;
      if (call.method == 'write') identityWrites++;
    }
    final result = _tail.then((_) => _call(call));
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<Object?> _call(MethodCall call) async {
    final args = call.arguments as Map? ?? const {};
    if (call.method == 'recover') {
      expect(args, {'confirmed': true});
      recoveries++;
      if (recoveryFailure case final failure?) throw PlatformException(code: failure);
      values.clear();
      readFailure = null;
      final held = nextRecovery;
      if (held != null) {
        nextRecovery = null;
        activeRecovery = held;
        held.entered.complete();
        await held.release.future;
        activeRecovery = null;
      }
      if (failureAfterClear case final failure?) throw PlatformException(code: failure);
      return null;
    }
    if (readFailure case final failure?) throw PlatformException(code: failure);
    switch (call.method) {
      case 'read':
        return values[args['key']];
      case 'write':
        values[args['key'] as String] = args['value'] as String;
        return null;
      case 'delete':
        values.remove(args['key']);
        return null;
      case 'readAll':
        return Map<String, String>.of(values);
      default:
        throw StateError('Unexpected secret operation');
    }
  }

  Future<void> settle() => _tail;
}

class _OhSecrets implements SecretStore {
  const _OhSecrets();
  static const storage = AppSecureStorage.forPlatform('ohos');

  @override
  Future<String?> read(String key) => storage.read(key: key);
  @override
  Future<void> write(String key, String value) => storage.write(key: key, value: value);
  @override
  Future<void> delete(String key) => storage.delete(key: key);
}

// Observe completion without replacing production generation or cancellation.
class _ObservedRunner extends DiplomaticRunner {
  _ObservedRunner(SocialModel model) : super(model, () => 'zh');
  final errors = <Object>[];
  int settled = 0;
  final _waiters = <({int count, Completer<void> done})>[];

  Future<void> untilSettled(int count) {
    if (settled >= count) return Future<void>.value();
    final waiter = (count: count, done: Completer<void>());
    _waiters.add(waiter);
    return waiter.done.future.timeout(_watchdog).whenComplete(() => _waiters.remove(waiter));
  }

  @override
  Future<VisitReply> reply({
    required SocialCard guest,
    required SocialCard host,
    required VisitSpeaker selfRole,
    required String persona,
    required List<VisitLine> prefix,
    required VisitGift gift,
    String? guestGift,
    String? hostGift,
    String? visitorNote,
    String? recentContext,
    Completer<void>? cancel,
  }) async {
    try {
      return await super.reply(
        guest: guest,
        host: host,
        selfRole: selfRole,
        persona: persona,
        prefix: prefix,
        gift: gift,
        guestGift: guestGift,
        hostGift: hostGift,
        visitorNote: visitorNote,
        recentContext: recentContext,
        cancel: cancel,
      );
    } catch (error) {
      errors.add(error);
      rethrow;
    } finally {
      settled++;
      for (final waiter in _waiters) {
        if (settled >= waiter.count && !waiter.done.isCompleted) waiter.done.complete();
      }
    }
  }
}

class _RecoveryFixture {
  _RecoveryFixture(this.binding) {
    runner = _ObservedRunner(({required system, required input, required maxTokens, cancelled}) async {
      final scene = jsonDecode(input.substring(0, input.indexOf('\n'))) as Map;
      final slot = scene['nextSlot'] as int;
      if (slot != 0 && slot != 2) throw StateError('Unexpected model turn');
      callbacks.add(slot);
      if (!modelEntered.isCompleted) modelEntered.complete();
      if (cancelled != null) unawaited(cancelled.then<void>((_) => cancellations++));
      if (slot == 0 && heldModel != null) return heldModel!.future;
      return answer(slot);
    });
  }

  final TestWidgetsFlutterBinding binding;
  final directory = Directory.systemTemp.createTempSync('social-vault-recovery-');
  final vault = _Vault();
  // Stable across this phone's containers, fresh for each independent test zone.
  final keys = _OhSecrets();
  DateTime now = DateTime.utc(2026, 12, 10, 10);
  late final SocialIdentity original, peer;
  late final SignedSocialCard ownCard, peerCard;
  late final String originalBundle;
  late final _ObservedRunner runner;
  ProviderContainer? _container;
  ProviderContainer get container => _container!;
  CompanionSocialController get actions => container.read(companionSocialProvider.notifier);
  CompanionSocialState get visible => container.read(companionSocialProvider);
  Future<SocialIdentity> get identity => container.read(socialIdentityProvider.future);
  Future<SocialStore> get store => container.read(socialStoreProvider.future);
  final callbacks = <int>[];
  final modelEntered = Completer<void>();
  Completer<String>? heldModel;
  int cancellations = 0, mailPosts = 0, oldAcks = 0;
  final _postWaiters = <({int count, Completer<void> done})>[];
  final _inbox = <Map<String, Object?>>[];
  _Gate? nextRead, activeRead;

  String get companionDir => '${directory.path}/companion';

  static String answer(int slot) =>
      jsonEncode({'text': slot == 0 ? '带了桂花茶来，想在窗边坐一会儿。' : '这块石子的颜色真像今天的海。', if (slot == 0) 'giftName': '桂花茶'});

  Future<void> initialize() async {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(_secretsChannel, vault.handle);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(_pathsChannel, (call) async {
      if (call.method == 'getApplicationSupportDirectory') return directory.path;
      throw StateError('Unexpected path operation');
    });
    Directory(companionDir).createSync();
    original = await SocialIdentity.load(keys);
    originalBundle = vault.values[socialIdentityKey]!;
    peer = await SocialIdentity.load(MemorySecretStore());
    const codec = SocialCardCodec();
    ownCard = await codec.sign(
      SocialCard(fishId: original.fishId, fishName: '小蓝', ownerAlias: '岛主'),
      original,
      updatedAtMs: now.millisecondsSinceEpoch,
    );
    peerCard = await codec.sign(
      SocialCard(fishId: peer.fishId, fishName: '小鲸', ownerAlias: '屋主'),
      peer,
      updatedAtMs: now.millisecondsSinceEpoch,
    );
    final seeded = SocialStore.openForIdentity(companionDir, original.fishId);
    try {
      seeded.savePublished(ownCard.card, ownCard.json);
      seeded.hostingApplied(seeded.pendingHosting!);
      seeded.addNeighbor(peerCard.card, peerCard.json, now);
      seeded.setPace(const SocialPace(pace: VisitPace.manual));
      seeded.setSharePulse(false);
    } finally {
      seeded.close();
    }
    _open();
    await actions.sync();
    await vault.settle();
    expect(visible.card?.fishId, original.fishId);
    expect(visible.neighbors, hasLength(1));
  }

  void _open() {
    _container = ProviderContainer(
      retry: (_, _) => null,
      overrides: [
        operatingSystemProvider.overrideWithValue('ohos'),
        credentialStorageProvider.overrideWithValue(_OhSecrets.storage),
        socialIdentityStoreProvider.overrideWithValue(keys),
        socialNowProvider.overrideWithValue(() => now),
        socialVisitMemoryProvider.overrideWithValue(null),
        visitRunnerProvider.overrideWithValue(runner),
        socialClientProvider.overrideWith((ref) {
          final client = MockClient(_handle);
          ref.onDispose(client.close);
          return SocialClient(origin: Uri.parse('https://worker.invalid'), httpClient: client, now: () => now);
        }),
      ],
    );
  }

  Future<http.Response> _handle(http.Request request) async {
    final parts = request.url.pathSegments;
    expect(parts.take(3), ['api', 'fish', 'v1']);
    final fish = parts[3];
    final route = parts.skip(4).join('/');
    var oldSigner = false;
    if (!(request.method == 'GET' && route == 'card') && !(request.method == 'POST' && route == 'mail')) {
      final key = request.headers['X-Fish-Key']!;
      final time = request.headers['X-Fish-Time']!;
      expect(fishIdForKey(decodeSocialBase64(key, 32)), fish);
      expect(
        await SocialIdentity.verify(
          utf8.encode(
            'dsh.fish.req.v1\n${request.method}\n${request.url.path}\n$time\n${sha256.convert(request.bodyBytes)}',
          ),
          signature: request.headers['X-Fish-Sig']!,
          signingKey: key,
        ),
        isTrue,
      );
      oldSigner = key == original.signingKey;
    }
    if (request.method == 'GET' && route == 'card') {
      return fish == peer.fishId ? http.Response.bytes(utf8.encode(peerCard.canonical), 200) : http.Response('', 404);
    }
    if (request.method == 'GET' && route == 'mail') {
      final response = http.Response(jsonEncode({'frames': fish == original.fishId ? List.of(_inbox) : []}), 200);
      final held = nextRead;
      if (held != null && fish == original.fishId) {
        nextRead = null;
        activeRead = held;
        held.entered.complete();
        await held.release.future;
        activeRead = null;
      }
      return response;
    }
    if (request.method == 'POST' && route == 'mail/ack') {
      final ids = (jsonDecode(request.body) as Map)['ids'] as List;
      if (oldSigner) oldAcks++;
      if (fish == original.fishId) _inbox.removeWhere((frame) => ids.contains(frame['id']));
      return http.Response('', 204);
    }
    if (request.method == 'POST' && route == 'mail') {
      expect(fish, peer.fishId);
      final mail = await openSocialMail(peer, request.bodyBytes);
      expect(mail.from.card.fishId, original.fishId);
      expect(mail.kind, anyOf('visit_open', 'visit_reply'));
      mailPosts++;
      for (final waiter in _postWaiters) {
        if (mailPosts >= waiter.count && !waiter.done.isCompleted) waiter.done.complete();
      }
      return http.Response('', 204);
    }
    if (route == 'card' && (request.method == 'PUT' || request.method == 'DELETE')) {
      return http.Response('', 204);
    }
    throw StateError('Unexpected social request');
  }

  Future<void> untilPosts(int count) {
    if (mailPosts >= count) return Future<void>.value();
    final waiter = (count: count, done: Completer<void>());
    _postWaiters.add(waiter);
    return waiter.done.future.timeout(_watchdog).whenComplete(() => _postWaiters.remove(waiter));
  }

  Future<void> recover({bool confirmUnreadable = true}) async {
    if (confirmUnreadable) {
      vault.readFailure = 'secrets_key_missing';
      expect(await container.read(credentialsUnreadableProvider.future), isTrue);
    }
    await container.read(credentialRecoveryProvider).recover();
    await container.pump();
  }

  Future<void> enqueueHostReply() async {
    final visit = (await store).pendingVisits().single;
    expect(visit.prefix, hasLength(1));
    final frame = sealSocialMail(
      self: peer,
      from: peerCard,
      to: ownCard,
      kind: 'visit_reply',
      at: now.millisecondsSinceEpoch,
      body: {'id': visit.id, 'turn': 1, 'text': '谢谢桂花茶，我把海边拾来的石子放在窗边。', 'giftName': '海边石子'},
    );
    _inbox.add({'id': 'held-host-reply', 'at': now.millisecondsSinceEpoch, 'body': encodeSocialBase64(frame)});
  }

  ({bool hasOwnCard, int neighbors, int? prefix}) originalDatabase({String? visitId}) {
    final db = SocialStore.openForIdentity(companionDir, original.fishId);
    try {
      return (
        hasOwnCard: db.ownWire?['fishId'] == original.fishId,
        neighbors: db.snapshot(now).neighbors.length,
        prefix: visitId == null ? null : db.visit(visitId)?.prefix.length,
      );
    } finally {
      db.close();
    }
  }

  Future<SocialIdentity> coldReopen() async {
    _container?.dispose();
    now = now.add(const Duration(seconds: 1));
    _open();
    await actions.sync();
    return identity;
  }

  Future<void> dispose() async {
    _container?.dispose();
    for (final held in [activeRead, vault.activeRecovery]) {
      if (held != null && !held.release.isCompleted) held.release.complete();
    }
    if (heldModel case final held?) {
      if (!held.isCompleted) held.complete(answer(0));
    }
    await vault.settle();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(_secretsChannel, null);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(_pathsChannel, null);
    directory.deleteSync(recursive: true);
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late _RecoveryFixture phone;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    phone = _RecoveryFixture(binding);
    addTearDown(phone.dispose);
    await phone.initialize();
  });

  test('successful vault clear retires the cached identity without erasing its journal', () async {
    final oldActions = phone.actions;
    await phone.recover();
    await oldActions.sync();
    await phone.actions.sync();
    final warm = await phone.identity;
    expect(warm.fishId, isNot(phone.original.fishId));
    expect(phone.vault.values[socialIdentityKey], isNotNull);
    expect(await oldActions.createInvite(), isNull);
    await expectLater(phone.actions.createInvite(), throwsStateError);
    expect(phone.visible.card, isNull);
    expect(phone.visible.neighbors, isEmpty);
    final original = phone.originalDatabase();
    expect(original.hasOwnCard, isTrue);
    expect(original.neighbors, 1);
    expect((await phone.coldReopen()).fishId, warm.fishId);
    expect(phone.vault.recoveries, 1);
  });

  test('a pre-unlink failure rereads the original durable identity', () async {
    phone.vault.recoveryFailure = 'secrets_io';
    final writes = phone.vault.identityWrites;
    await expectLater(
      phone.recover(confirmUnreadable: false),
      throwsA(isA<PlatformException>().having((error) => error.code, 'code', 'secrets_io')),
    );
    expect((await phone.identity).fishId, phone.original.fishId);
    expect((await SocialIdentity.load(phone.keys)).fishId, phone.original.fishId);
    await phone.actions.sync();
    final invite = (await phone.actions.createInvite())!;
    expect(SocialInviteCode.fromText(invite.link.toString())!.fishId, phone.original.fishId);
    expect(phone.vault.values[socialIdentityKey], phone.originalBundle);
    expect(phone.vault.identityWrites, writes);
  });

  test('a model answer captured before vault recovery cannot advance the old visit', () async {
    phone.heldModel = Completer<String>();
    final oldActions = phone.actions;
    await oldActions.sendVisit(phone.peer.fishId, gift: VisitGift.tea);
    await phone.modelEntered.future.timeout(_watchdog);
    final originalVisit = (await phone.store).pendingVisits().single.id;
    await phone.recover();
    final cancelled = phone.cancellations > 0;
    phone.heldModel!.complete(_RecoveryFixture.answer(0));
    await phone.runner.untilSettled(1);
    // A regression completes its real POST; the cancelled path completes its
    // production runner. Neither path uses silence as a completion barrier.
    if (!cancelled) await phone.untilPosts(1);
    await oldActions.sync();
    await phone.actions.sync();
    expect(cancelled, isTrue);
    expect(phone.runner.errors, contains(isA<VisitCancelled>()));
    expect(phone.mailPosts, 0);
    expect((await phone.identity).fishId, isNot(phone.original.fishId));
    expect((await phone.store).pendingVisits(), isEmpty);
    expect(phone.originalDatabase(visitId: originalVisit).prefix, 0);
  });

  test('a late authenticated inbox cannot ACK or answer for the retired identity', () async {
    final oldActions = phone.actions;
    await oldActions.sendVisit(phone.peer.fishId, gift: VisitGift.tea);
    await phone.untilPosts(1);
    await oldActions.sync();
    await phone.enqueueHostReply();
    final originalVisit = (await phone.store).pendingVisits().single.id;
    final gate = phone.nextRead = _Gate();
    final reading = oldActions.sync();
    try {
      await gate.entered.future.timeout(_watchdog);
      final callbacks = phone.callbacks.length;
      final acks = phone.oldAcks;
      await phone.recover();
      final afterRecovery = await phone.identity;
      gate.release.complete();
      await reading.timeout(_watchdog);
      if (afterRecovery.fishId == phone.original.fishId) await phone.untilPosts(2);
      await phone.actions.sync();
      expect(afterRecovery.fishId, isNot(phone.original.fishId));
      expect(phone.callbacks.length, callbacks);
      expect(phone.oldAcks, acks);
      expect(phone.mailPosts, 1);
      expect((await phone.store).pendingVisits(), isEmpty);
      expect(phone.originalDatabase(visitId: originalVisit).prefix, 1);
    } finally {
      if (!gate.release.isCompleted) gate.release.complete();
    }
  });

  for (final failure in <String?>[null, 'secrets_recovery_failed', 'cancelled']) {
    test('an active room waits for native recovery and rereads the vault after ${failure ?? 'success'}', () async {
      final room = phone.container.listen(companionSocialProvider, (_, _) {});
      final oldActions = phone.actions;
      await oldActions.sync();
      final reads = phone.vault.identityReads;
      final writes = phone.vault.identityWrites;
      final gate = phone.vault.nextRecovery = _Gate();
      phone.vault.failureAfterClear = failure;
      final recovery = phone.recover(confirmUnreadable: false);
      final completion = failure == null
          ? recovery
          : expectLater(recovery, throwsA(isA<PlatformException>().having((error) => error.code, 'code', failure)));
      Future<SocialIdentity>? waiting;
      Future<void>? opening;
      try {
        await gate.entered.future.timeout(_watchdog);
        var loaded = false;
        waiting = phone.identity.then((identity) {
          loaded = true;
          return identity;
        });
        opening = phone.actions.sync();
        await phone.container.pump();
        expect(phone.vault.values[socialIdentityKey], isNull, reason: 'native unlink has already completed');
        expect(loaded, isFalse);
        // Count requests at channel entry, before the native queue can hide a
        // premature read/write behind the held recover operation.
        expect(phone.vault.identityReads, reads);
        expect(phone.vault.identityWrites, writes);
        gate.release.complete();
        await completion.timeout(_watchdog);
        final next = await waiting.timeout(_watchdog);
        await opening.timeout(_watchdog);
        await phone.actions.sync();
        expect(next.fishId, isNot(phone.original.fishId));
        expect((await phone.identity).fishId, next.fishId);
        expect((await SocialIdentity.load(phone.keys)).fishId, next.fishId);
        expect(phone.vault.identityWrites, writes + 1);
        expect(await oldActions.createInvite(), isNull);
        expect(phone.visible.card, isNull);
        expect(phone.visible.neighbors, isEmpty);
        expect(phone.originalDatabase().hasOwnCard, isTrue);
      } finally {
        if (!gate.release.isCompleted) gate.release.complete();
        try {
          await completion.timeout(_watchdog);
          await waiting?.timeout(_watchdog);
          await opening?.timeout(_watchdog);
        } finally {
          room.close();
        }
      }
    });
  }
}
