import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/companion/companion_pack.dart' show companionBundledCharacterKey;
import 'package:dsh_app/companion/companion_state.dart';
import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/phone/phone_channel.dart';
import 'package:dsh_app/runtime/runtime_state.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/phone_state.dart' show phoneChannelProvider;
import 'package:dsh_app/state/sessions_state.dart';
import 'package:dsh_app/state/workspaces_state.dart';
import 'package:dsh_app/ui/companion/companion_session_bind_sheet.dart';
import 'package:dsh_app/ui/theme/app_theme.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

import '../support/companion_notes_peer.dart' show NotesPeer;
import '../support/test_fonts.dart' show withTestFonts;

class _BindingPreferences extends InMemorySharedPreferencesStore {
  _BindingPreferences() : super.empty();

  bool refuseNextBinding = false;

  @override
  Future<bool> setValue(String type, String key, Object value) async {
    if (key == 'flutter.companion_sessions' && refuseNextBinding) {
      refuseNextBinding = false;
      return false;
    }
    return super.setValue(type, key, value);
  }
}

_BindingPreferences _bindingPreferences() {
  final previous = SharedPreferencesStorePlatform.instance;
  final platform = _BindingPreferences();
  SharedPreferences.resetStatic();
  SharedPreferencesStorePlatform.instance = platform;
  addTearDown(() {
    SharedPreferences.resetStatic();
    SharedPreferencesStorePlatform.instance = previous;
  });
  return platform;
}

class _ActiveHost extends ActiveHostController {
  @override
  HostRef build() => HostRef.local;
}

class _FixedSessions extends SessionsController {
  _FixedSessions(this._archived);
  final List<SessionSummary> _archived;

  @override
  Future<List<SessionSummary>> build() async => const [];

  @override
  List<SessionSummary> get archivedSessions => _archived;

  @override
  Future<void> refresh() async {}
}

class _Workspaces extends WorkspacesController {
  @override
  WorkspacesState build() => const WorkspacesState();
}

class _Selection extends WorkspacePrefsController {
  @override
  WorkspacePrefs build() => const WorkspacePrefs(loaded: true);
}

class _Runtime extends LocalRuntimeController {
  @override
  LocalRuntimeState build() => const LocalRuntimeState(loaded: true);
}

class _Phone extends PhoneChannel {
  @override
  Future<bool> setCompanionSessions(Set<String> ids) async => true;
}

Future<void> _rpcReply(HttpRequest request, Map<String, Object?>? body, Object? value) => NotesPeer.json(request, {
  'type': 'server-response',
  'rpcId': body!['rpcId'],
  'result': {'ok': true, 'value': value},
});

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('CompanionSessions.bindExistingForCharacter', () {
    test('binds an archived companion session, persists ownership, unarchives it, archives old room, and updates filter', () async {
      _bindingPreferences();
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'companion_sessions',
        jsonEncode({
          'local:local': const CompanionBinding(
            'new-empty-room',
            memoryArchiveId: 'arc-1',
            memoryControlRevision: 2,
          ).toJson(),
        }),
      );

      final peer = await NotesPeer.open();
      addTearDown(peer.close);
      final steps = <String>[];
      final rebindBodies = <Map<String, Object?>>[];
      peer.respond = (request, body) async {
        final path = request.uri.path;
        if (path == '$dshGoCompanionPath/phone-memory/rebind') {
          steps.add('rebind');
          rebindBodies.add(body!);
          await NotesPeer.json(request, body);
          return;
        }
        final args = (body?['payload'] as Map?)?['args'] as Map?;
        final req = args?['request'] as Map?;
        final id = req?['sessionId'] as String?;
        if (path == '/api/session/projections') {
          steps.add('projections:$id');
          await _rpcReply(request, body, {
            'sessionId': id,
            'asOfSeq': 4,
            'values': {
              'agentPreset': companionPresetId,
              'title': '之前的聊天',
              'modelSelection': {'next': {'provider': 'deepseek', 'model': 'deepseek-chat'}},
            },
          });
          return;
        }
        if (path == '/api/workspace/unarchiveSession') {
          steps.add('unarchive:$id');
          await _rpcReply(request, body, {'archivedSessionIds': <String>[]});
          return;
        }
        if (path == '/api/workspace/archiveSession') {
          steps.add('archive:$id');
          await _rpcReply(request, body, {'archivedSessionIds': [id]});
          return;
        }
        fail('Unexpected path $path');
      };

      final container = ProviderContainer(
        overrides: [
          activeHostProvider.overrideWith(_ActiveHost.new),
          activeConnectionProvider.overrideWithValue(AsyncData(HostConnection(client: peer.client, isLocal: true))),
          sessionsProvider.overrideWith(() => _FixedSessions(const [])),
          workspacesProvider.overrideWith(_Workspaces.new),
          workspacePrefsProvider.overrideWith(_Selection.new),
          localRuntimeProvider.overrideWith(_Runtime.new),
          phoneChannelProvider.overrideWithValue(_Phone()),
        ],
      );
      addTearDown(container.dispose);

      final notifier = container.read(companionSessionsProvider.notifier);
      await notifier.ready;
      expect(container.read(companionSessionFilterProvider)(HostRef.local, 'new-empty-room'), isTrue);
      expect(container.read(companionSessionFilterProvider)(HostRef.local, 'old-companion-room'), isFalse);

      final bound = await notifier.bindExistingForCharacter(
        companionBundledCharacterKey,
        sessionId: 'old-companion-room',
        memoryArchiveId: 'arc-1',
        memoryControlRevision: 2,
        memoryHistoryAfterSeq: 7,
        unarchive: true,
        phoneScreenAfterSeq: 19,
      );

      expect(bound.sessionId, 'old-companion-room');
      expect(bound.full, isTrue);
      expect(bound.inlinePersona, isFalse);
      expect(bound.model?.model, 'deepseek-chat');
      expect(bound.memoryArchiveId, 'arc-1');
      expect(bound.memoryControlRevision, 2);
      expect(bound.phoneScreenAfterSeq, 19);
      expect(steps, [
        'projections:old-companion-room',
        'rebind',
        'unarchive:old-companion-room',
        'archive:new-empty-room',
      ]);
      expect(rebindBodies, [
        {
          'sessionId': 'old-companion-room',
          'archiveId': 'arc-1',
          'controlRevision': 2,
          'historyAfterSeq': 7,
        },
      ]);
      expect(container.read(companionSessionFilterProvider)(HostRef.local, 'old-companion-room'), isTrue);
      expect(container.read(companionSessionFilterProvider)(HostRef.local, 'new-empty-room'), isFalse);

      final persisted = jsonDecode(prefs.getString('companion_sessions')!) as Map<String, Object?>;
      expect((persisted['local:local']! as Map)['id'], 'old-companion-room');
    });

    test('rejects wrong preset, other-character conflict, unsupported bridge, bridge refusal, and failed save without losing current binding', () async {
      final platform = _bindingPreferences();
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'companion_sessions',
        jsonEncode({
          'local:local': const CompanionBinding('current-room', memoryArchiveId: 'arc', memoryControlRevision: 1).toJson(),
          'character:"local:local":"local:other00000000000000000000"':
              const CompanionBinding('other-character-room', memoryArchiveId: 'arc', memoryControlRevision: 1).toJson(),
        }),
      );

      final peer = await NotesPeer.open();
      addTearDown(peer.close);
      var targetPreset = 'standard';
      var rebindStatus = 200;
      var rebindCode = 'companion/not-found';
      peer.respond = (request, body) async {
        final path = request.uri.path;
        if (path == '$dshGoCompanionPath/phone-memory/rebind') {
          if (rebindStatus == 200) {
            await NotesPeer.json(request, body!);
          } else {
            await NotesPeer.json(request, {'error': {'code': rebindCode}}, status: rebindStatus);
          }
          return;
        }
        if (path == '$dshGoCompanionPath/prompt-context') {
          await NotesPeer.json(request, {
            'v': 1,
            'supported': true,
            'instanceId': 'old-bridge',
            'sessionId': request.uri.queryParameters['sessionId'],
            'profileRevision': 0,
            'phoneMemory': true,
            'phoneMemoryVersion': 3,
            'memoryMode': 'query',
          });
          return;
        }
        if (path == '/api/session/projections') {
          final id = ((body?['payload'] as Map?)?['args'] as Map?)?['request']?['sessionId'];
          await _rpcReply(request, body, {
            'sessionId': id,
            'asOfSeq': 2,
            'values': {'agentPreset': targetPreset},
          });
          return;
        }
        fail('Unexpected path $path');
      };

      final container = ProviderContainer(
        overrides: [
          activeHostProvider.overrideWith(_ActiveHost.new),
          activeConnectionProvider.overrideWithValue(AsyncData(HostConnection(client: peer.client, isLocal: true))),
          sessionsProvider.overrideWith(() => _FixedSessions(const [])),
          workspacesProvider.overrideWith(_Workspaces.new),
          workspacePrefsProvider.overrideWith(_Selection.new),
          localRuntimeProvider.overrideWith(_Runtime.new),
          phoneChannelProvider.overrideWithValue(_Phone()),
        ],
      );
      addTearDown(container.dispose);

      final notifier = container.read(companionSessionsProvider.notifier);
      await notifier.ready;

      Future<CompanionBinding> attempt(String id) => notifier.bindExistingForCharacter(
        companionBundledCharacterKey,
        sessionId: id,
        memoryArchiveId: 'arc',
        memoryControlRevision: 1,
        memoryHistoryAfterSeq: 0,
      );

      // 1. Session bound to another companion on the same host.
      await expectLater(
        attempt('other-character-room'),
        throwsA(isA<DshRemoteException>().having((e) => e.code, 'code', 'companion/session-in-use')),
      );

      // 2. Ordinary non-companion preset session.
      await expectLater(
        attempt('ordinary-chat'),
        throwsA(isA<DshRemoteException>().having((e) => e.code, 'code', 'companion/wrong-session')),
      );

      // 3. Old HTTP bridge with phoneMemory enabled but no /rebind route.
      targetPreset = companionPresetId;
      rebindStatus = 404;
      await expectLater(
        attempt('legacy-room'),
        throwsA(isA<DshRemoteException>().having((e) => e.code, 'code', 'companion/rebind-unsupported')),
      );

      // 4. Bridge explicitly refuses rebind (e.g. forked session).
      rebindStatus = 409;
      rebindCode = 'companion/memory-context-stale';
      await expectLater(
        attempt('forked-room'),
        throwsA(isA<DshRemoteException>().having((e) => e.code, 'code', 'companion/memory-context-stale')),
      );

      // 5. Local SharedPreferences write refused -> rolls back in-memory state.
      rebindStatus = 200;
      platform.refuseNextBinding = true;
      await expectLater(attempt('legacy-room'), throwsA(isA<StateError>()));
      expect(notifier.ofCharacter(HostRef.local, companionBundledCharacterKey)?.sessionId, 'current-room');
    });
  });

  group('loadCompanionBindCandidates', () {
    test('discovers active and archived companion sessions, probes unknown presets, filters invalid rows, and sorts current first', () async {
      SharedPreferences.setMockInitialValues({
        'companion_sessions': jsonEncode({
          'local:local': const CompanionBinding('cur-room').toJson(),
          'character:"local:local":"local:other00000000000000000000"': const CompanionBinding('other-char').toJson(),
        }),
      });
      final peer = await NotesPeer.open();
      addTearDown(peer.close);
      final probed = <String>[];
      peer.respond = (request, body) async {
        if (request.uri.path == '/api/session/list') {
          await _rpcReply(request, body, {
            'items': [
              {
                'sessionId': 'cur-room',
                'updatedAt': DateTime.utc(2026, 12, 7, 8).millisecondsSinceEpoch,
                'blank': false,
                'projections': {'values': {'agentPreset': companionPresetId, 'title': '现在的对话'}},
              },
              {
                'sessionId': 'old-archived',
                'updatedAt': DateTime.utc(2026, 12, 6, 20).millisecondsSinceEpoch,
                'blank': false,
                'projections': {'values': <String, Object?>{}},
              },
              {
                'sessionId': 'old-active',
                'updatedAt': DateTime.utc(2026, 12, 7, 10).millisecondsSinceEpoch,
                'blank': false,
                'projections': {'values': {'agentPreset': companionPresetId}},
              },
              {
                'sessionId': 'ordinary-cached',
                'updatedAt': DateTime.utc(2026, 12, 7, 11).millisecondsSinceEpoch,
                'blank': false,
                'projections': {'values': {'agentPreset': 'standard', 'title': '工作对话'}},
              },
              {
                'sessionId': 'ordinary-unloaded',
                'updatedAt': DateTime.utc(2026, 12, 7, 9).millisecondsSinceEpoch,
                'blank': false,
                'projections': {'values': <String, Object?>{}},
              },
              {
                'sessionId': 'blank-room',
                'updatedAt': DateTime.utc(2026, 12, 7, 12).millisecondsSinceEpoch,
                'blank': true,
                'projections': {'values': {'agentPreset': companionPresetId}},
              },
              {
                'sessionId': 'forked-room',
                'updatedAt': DateTime.utc(2026, 12, 7, 12).millisecondsSinceEpoch,
                'blank': false,
                'parentSessionId': 'old-archived',
                'projections': {'values': {'agentPreset': companionPresetId, 'title': '分支'}},
              },
              {
                'sessionId': 'subagent-room',
                'updatedAt': DateTime.utc(2026, 12, 7, 12).millisecondsSinceEpoch,
                'blank': false,
                'origin': 'subagent',
                'projections': {'values': {'agentPreset': companionPresetId}},
              },
              {
                'sessionId': 'other-char',
                'updatedAt': DateTime.utc(2026, 12, 7, 12).millisecondsSinceEpoch,
                'blank': false,
                'projections': {'values': {'agentPreset': companionPresetId, 'title': '别人的小屋'}},
              },
            ],
          });
          return;
        }
        if (request.uri.path == '/api/session/projections') {
          final id = ((body?['payload'] as Map?)?['args'] as Map?)?['request']?['sessionId'] as String;
          probed.add(id);
          await _rpcReply(request, body, switch (id) {
            'old-archived' => {
              'sessionId': id,
              'asOfSeq': 10,
              'values': {'agentPreset': companionPresetId, 'title': '昨天聊过的旧小屋'},
            },
            'old-active' => {
              'sessionId': id,
              'asOfSeq': 8,
              'values': {'agentPreset': companionPresetId, 'title': '刚才脱离的旧小屋'},
            },
            'ordinary-unloaded' => {
              'sessionId': id,
              'asOfSeq': 4,
              'values': {'agentPreset': 'standard', 'title': '普通未加载对话'},
            },
            _ => null,
          });
          return;
        }
        fail('Unexpected path ${request.uri.path}');
      };

      final container = ProviderContainer(
        overrides: [
          activeHostProvider.overrideWith(_ActiveHost.new),
          activeConnectionProvider.overrideWithValue(AsyncData(HostConnection(client: peer.client, isLocal: true))),
        ],
      );
      addTearDown(container.dispose);

      final items = await loadCompanionBindCandidates(
        client: peer.client,
        host: HostRef.local,
        sourceKey: companionBundledCharacterKey,
        bindings: container.read(companionSessionsProvider.notifier),
        archivedIds: const {'old-archived'},
        isCurrent: () => true,
      );

      // Cached non-companion and already-titled companion rows are never probed.
      expect(probed, unorderedEquals(['old-archived', 'old-active', 'ordinary-unloaded']));
      expect(items.map((c) => c.sessionId), ['cur-room', 'old-active', 'old-archived']);
      expect(items.map((c) => c.title), ['现在的对话', '刚才脱离的旧小屋', '昨天聊过的旧小屋']);
      expect(items.map((c) => c.current), [true, false, false]);
      expect(items.map((c) => c.archived), [false, false, true]);
    });
  });

  group('CompanionSessionBindSheet widget', () {
    testWidgets('shows current and archived companion chats and returns picked candidate on tap', (tester) async {
      SharedPreferences.setMockInitialValues({
        'companion_sessions': jsonEncode({
          'local:local': const CompanionBinding('cur-room').toJson(),
        }),
      });
      final peer = (await tester.runAsync(NotesPeer.open))!;
      addTearDown(() => tester.runAsync(peer.close));
      final archivedRow = SessionSummary(
        sessionId: 'old-archived',
        updatedAt: DateTime(2026, 12, 6, 20, 30),
        running: false,
        blank: false,
        agentAvailable: false,
        projections: SessionProjections(10, const {'agentPreset': companionPresetId, 'title': '升级前的伙伴小屋'}),
      );
      peer.respond = (request, body) async {
        if (request.uri.path == '/api/session/list') {
          await _rpcReply(request, body, {
            'items': [
              {
                'sessionId': 'cur-room',
                'updatedAt': DateTime(2026, 12, 7, 12, 10).millisecondsSinceEpoch,
                'blank': false,
                'projections': {'values': {'agentPreset': companionPresetId, 'title': '今天新建的会话'}},
              },
              {
                'sessionId': 'old-archived',
                'updatedAt': DateTime(2026, 12, 6, 20, 30).millisecondsSinceEpoch,
                'blank': false,
                'projections': {'values': {'agentPreset': companionPresetId, 'title': '升级前的伙伴小屋'}},
              },
            ],
          });
          return;
        }
        fail('Unexpected path ${request.uri.path}');
      };

      CompanionBindCandidate? picked;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            activeHostProvider.overrideWith(_ActiveHost.new),
            activeConnectionProvider.overrideWithValue(AsyncData(HostConnection(client: peer.client, isLocal: true))),
            sessionsProvider.overrideWith(() => _FixedSessions([archivedRow])),
          ],
          child: MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            theme: withTestFonts(buildLightTheme()),
            home: Builder(
              builder: (context) => Scaffold(
                body: Center(
                  child: FilledButton(
                    onPressed: () async {
                      picked = await showCompanionSessionBindSheet(context, sourceKey: companionBundledCharacterKey);
                    },
                    child: const Text('open'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open'));
      final watch = Stopwatch()..start();
      while (find.text('今天新建的会话').evaluate().isEmpty && watch.elapsed < const Duration(seconds: 5)) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await tester.pumpAndSettle();

      expect(find.text('绑定已有会话'), findsOneWidget);
      expect(find.text('今天新建的会话'), findsOneWidget);
      expect(find.text('升级前的伙伴小屋'), findsOneWidget);
      expect(find.textContaining('· 当前绑定'), findsOneWidget);
      expect(find.textContaining('· 已归档'), findsOneWidget);

      // Tapping current item does not pop.
      await tester.tap(find.byKey(const ValueKey('companion-bind-candidate-cur-room')));
      await tester.pumpAndSettle();
      expect(picked, isNull);
      expect(find.text('绑定已有会话'), findsOneWidget);

      // Tapping the archived earlier companion session returns it.
      await tester.tap(find.byKey(const ValueKey('companion-bind-candidate-old-archived')));
      await tester.pumpAndSettle();
      expect(picked?.sessionId, 'old-archived');
      expect(picked?.archived, isTrue);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 20));
    });

    testWidgets('shows disconnected message when no host is connected', (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            activeHostProvider.overrideWith(_ActiveHost.new),
            activeConnectionProvider.overrideWithValue(const AsyncData(null)),
          ],
          child: MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            theme: withTestFonts(buildLightTheme()),
            home: const Scaffold(
              body: CompanionSessionBindSheet(sourceKey: companionBundledCharacterKey),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('现在连不上主机，连上以后再选吧。'), findsOneWidget);
    });

    testWidgets('shows empty state when host has no other companion chats', (tester) async {
      final peer = (await tester.runAsync(NotesPeer.open))!;
      addTearDown(() => tester.runAsync(peer.close));
      peer.respond = (request, body) async {
        if (request.uri.path == '/api/session/list') {
          await _rpcReply(request, body, {
            'items': [
              {
                'sessionId': 'ordinary-1',
                'updatedAt': DateTime(2026, 12, 7, 10).millisecondsSinceEpoch,
                'blank': false,
                'projections': {'values': {'agentPreset': 'standard', 'title': '工作对话'}},
              },
            ],
          });
          return;
        }
        fail('Unexpected path ${request.uri.path}');
      };
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            activeHostProvider.overrideWith(_ActiveHost.new),
            activeConnectionProvider.overrideWithValue(AsyncData(HostConnection(client: peer.client, isLocal: true))),
            sessionsProvider.overrideWith(() => _FixedSessions(const [])),
          ],
          child: MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            theme: withTestFonts(buildLightTheme()),
            home: const Scaffold(
              body: CompanionSessionBindSheet(sourceKey: companionBundledCharacterKey),
            ),
          ),
        ),
      );
      final watch = Stopwatch()..start();
      while (find.text('这台主机上没有其他可绑定的伙伴小屋会话。').evaluate().isEmpty &&
          watch.elapsed < const Duration(seconds: 5)) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(find.text('这台主机上没有其他可绑定的伙伴小屋会话。'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 20));
    });
  });
}
