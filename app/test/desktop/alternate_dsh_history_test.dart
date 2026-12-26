import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dsh_app/desktop/platform.dart';
import 'package:dsh_app/desktop/ui/desktop_sidebar.dart';
import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/state/agent_backend_state.dart';
import 'package:dsh_app/state/agent_known_state.dart';
import 'package:dsh_app/state/agent_live_state.dart';
import 'package:dsh_app/state/agent_transcript_cache.dart';
import 'package:dsh_app/state/connection_state.dart';
import 'package:dsh_app/state/hive_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/state/model_channels_state.dart';
import 'package:dsh_app/state/workspaces_state.dart';
import 'package:dsh_app/ui/chat/agent/agent_mark.dart';
import 'package:dsh_app/ui/common/list_page_row.dart';
import 'package:dsh_app/ui/remote/agent_engine_bar.dart';
import 'package:dsh_app/ui/remote/agent_settings_page.dart';
import 'package:dsh_app/ui/remote/agents_page.dart';
import 'package:dsh_app/ui/shell/drawer/agent_session_list.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../chat/support/harness.dart' show testTheme;
import 'support.dart' show loadDesktopFonts, useDesktop;

const _raw = AgentBackendInfo(
  id: 'dsh',
  label: 'DSH',
  acp: false,
  installed: true,
  auth: 'ok',
);
const _acp = AgentBackendInfo(
  id: 'acp:dsh',
  label: 'DSH',
  acp: true,
  installed: true,
  auth: 'ok',
);
const _codex = AgentBackendInfo(
  id: 'codex',
  label: 'Codex',
  acp: false,
  installed: true,
  auth: 'ok',
);

class _Host extends ActiveHostController {
  _Host(this.host);
  final HostRef host;
  @override
  HostRef build() => host;
}

class _Known extends KnownAgents {
  _Known(this.backends);
  final List<AgentBackendInfo> backends;
  @override
  List<KnownAgent> build() => knownAgentsFromBackends(backends);
}

// One distinct history for every exact backend, deliberately with the same
// session ID. Only the HTTP/WebSocket boundary is fake; the app's real
// choice, preferences, list/cache, chat controller and SDK serialize requests.
class _HistoryConnection extends DshConnection {
  _HistoryConnection() : super(Uri.parse('http://127.0.0.1:9'));

  final lists = <String>[];
  final requests = <Map<String, Object?>>[];

  @override
  Future<DshHttpResponse> get(
    String path, {
    Map<String, String>? query,
    Map<String, String>? headers,
    Duration? timeout,
    bool followRedirects = true,
    int? maxResponseBytes,
  }) async {
    if (path != '$agentBackendsPath/sessions') {
      return DshHttpResponse(
        404,
        'application/json',
        Uint8List.fromList(utf8.encode('{}')),
      );
    }
    final backend = query!['backend']!;
    lists.add(backend);
    return DshHttpResponse(
      200,
      'application/json',
      Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'sessions': [
              {
                'id': 'same-id',
                'title': 'Saved $backend',
                'cwd': '/work/$backend',
              },
            ],
          }),
        ),
      ),
    );
  }

  @override
  Future<WebSocket> connectWebSocket(String path, {Duration? timeout}) async =>
      _HistorySocket(requests);
}

class _HistorySocket extends StreamView<dynamic> implements WebSocket {
  _HistorySocket(List<Map<String, Object?>> requests)
    : this._(requests, StreamController<dynamic>());
  _HistorySocket._(this.requests, this.incoming) : super(incoming.stream);

  final List<Map<String, Object?>> requests;
  final StreamController<dynamic> incoming;

  @override
  void add(dynamic data) {
    final req = (jsonDecode(data as String) as Map).cast<String, Object?>();
    requests.add(req);
    void reply(Object? result) => incoming.add(
      jsonEncode({'id': req['id'], 'ok': true, 'result': result}),
    );
    void fail(String code) => incoming.add(
      jsonEncode({
        'id': req['id'],
        'ok': false,
        'error': {'code': code, 'message': code},
      }),
    );

    switch (req['op']) {
      case 'link':
        fail('unknown-op');
      case 'attach':
        fail('not-live');
      case 'preview':
        reply(null);
      case 'open':
        final target = req['target'] as Map;
        final backend = req['backend'] as String;
        reply({
          'key': '$backend/${target['sessionId']}',
          'backendId': backend,
          'sessionId': target['sessionId'],
          'cwd': target['cwd'],
          'status': 'idle',
          'capabilities': <String, Object?>{},
          'events': <Object?>[],
        });
      default:
        reply(<String, Object?>{});
    }
  }

  @override
  Future<void> close([int? code, String? reason]) async {
    if (!incoming.isClosed) unawaited(incoming.close());
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 25; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

// Native DSH also has id 'dsh' for its mark, but its mark has no external
// backend label. Identify the exact advertised row, not a display-name match
// or the native quick-use key. This finder works on the merge base as well.
Finder _externalRow(String id) => find.byWidgetPredicate(
  (widget) =>
      widget is ListPageRow &&
      widget.leading is AgentMark &&
      (widget.leading as AgentMark).id == id &&
      (widget.leading as AgentMark).label != null,
);

void main() {
  setUpAll(loadDesktopFonts);
  setUp(() {
    AppLocale.use(AppLocale.en);
    AgentBackendChoiceController.resetPreload();
  });
  tearDown(AgentBackendChoiceController.resetPreload);

  for (final desktop in [false, true]) {
    for (final native in [false, true]) {
      for (final targetBackend in ['dsh', if (native) 'acp:dsh']) {
        testWidgets(
          'exact history re-entry ($targetBackend, desktop=$desktop, native=$native)',
          (tester) async {
            if (desktop) {
              useDesktop(tester, const Size(1000, 740));
            } else {
              debugDesktop = false;
              tester.view.devicePixelRatio = 1;
              tester.view.physicalSize = const Size(320, 740);
              addTearDown(() {
                debugDesktop = null;
                tester.view.reset();
              });
            }
            final host = HostRef.computer(
              'alternate-history-$desktop-$native-$targetBackend',
            );
            final pref = AgentBackendChoiceController.keyFor(host);
            SharedPreferences.setMockInitialValues({pref: targetBackend});
            final wire = _HistoryConnection();
            final client = DshClient(wire);
            addTearDown(client.close);
            final connection = HostConnection(
              client: client,
              isLocal: false,
              kind: HostKind.computer,
              hostId: host.id,
              hasDsh: native,
            );
            const backends = [_raw, _acp, _codex];
            final manage = ValueNotifier(false);
            addTearDown(manage.dispose);
            var closed = 0;

            Widget app() => ProviderScope(
              overrides: [
                activeHostProvider.overrideWith(() => _Host(host)),
                activeConnectionProvider.overrideWithValue(
                  AsyncData<HostConnection?>(connection),
                ),
                knownAgentsProvider.overrideWith(() => _Known(backends)),
                agentBackendsProvider.overrideWith(
                  (ref) async =>
                      const AgentBackendsSnapshot(backends: backends, live: []),
                ),
                agentLiveProvider.overrideWith((ref) async => const []),
                agentHostSettingsProvider.overrideWith((ref) async => null),
                modelChannelsProvider.overrideWith((ref) async => null),
                hiveProvider.overrideWithValue(HiveModel.of(const [])),
                selectedWorkspaceProvider.overrideWithValue(null),
                agentTranscriptCacheProvider.overrideWithValue(
                  AgentTranscriptCache(root: () => Future.error('memory only')),
                ),
              ],
              child: MaterialApp(
                theme: testTheme(Brightness.light),
                locale: AppLocale.en,
                supportedLocales: AppLocale.supported,
                localizationsDelegates: const [
                  L10n.delegate,
                  ...GlobalMaterialLocalizations.delegates,
                ],
                home: ValueListenableBuilder<bool>(
                  valueListenable: manage,
                  builder: (_, managing, _) => managing
                      ? AgentsPage(onSelected: () => manage.value = false)
                      : Scaffold(
                          body: Consumer(
                            builder: (context, ref, _) {
                              final active = ref.watch(
                                activeAgentBackendProvider,
                              );
                              return Column(
                                children: [
                                  if (desktop)
                                    DesktopAgentSwitcher(onChatShown: () {})
                                  else
                                    AgentEngineBar(onLeave: () {}),
                                  if (active != null)
                                    Expanded(
                                      child: AgentSessionDrawerList(
                                        onClose: () => closed++,
                                      ),
                                    ),
                                ],
                              );
                            },
                          ),
                        ),
                ),
              ),
            );

            await tester.pumpWidget(app());
            await _settle(tester);
            ProviderContainer container() => ProviderScope.containerOf(
              tester.element(find.byType(Scaffold).first),
            );
            expect(container().read(activeAgentBackendProvider), targetBackend);
            expect(find.text('Saved $targetBackend'), findsOneWidget);
            expect(wire.lists, [targetBackend]);

            // The ordinary quick picker changes the last-used route. This is
            // where the deduplicated old PR permanently lost raw re-entry.
            final switcher = find.byType(
              desktop ? DesktopAgentSwitcher : AgentEngineBar,
            );
            final codex = find.descendant(
              of: switcher,
              matching: find.text('Codex'),
            );
            await tester.tap(codex);
            await _settle(tester);
            expect(container().read(activeAgentBackendProvider), 'codex');
            expect(
              (await SharedPreferences.getInstance()).getString(pref),
              'codex',
            );
            expect(find.text('Saved codex'), findsOneWidget);
            expect(find.text('Saved $targetBackend'), findsNothing);

            // A new provider container after restart must not rely on an old
            // selected raw backend or a transient in-memory alternate entry.
            await tester.pumpWidget(const SizedBox.shrink());
            await _settle(tester);
            await tester.pumpWidget(app());
            await _settle(tester);
            expect(container().read(activeAgentBackendProvider), 'codex');

            final before = wire.lists.length;
            manage.value = true;
            await _settle(tester);
            final rawRow = _externalRow(targetBackend);
            // The raw row may live below the fold under More in the candidate.
            for (var i = 0; rawRow.evaluate().isEmpty && i < 6; i++) {
              await tester.drag(
                find.byType(Scrollable).first,
                const Offset(0, -350),
              );
              await _settle(tester);
            }
            expect(
              rawRow,
              findsOneWidget,
              reason: 'exact alternate history re-entry must remain reachable after switching away',
            );
            await tester.ensureVisible(rawRow);
            expect(
              wire.lists.length,
              before,
              reason: 'management must not prefetch alternate histories',
            );
            final use = find.descendant(
              of: rawRow,
              matching: find.byWidgetPredicate(
                (w) =>
                    w.key is ValueKey<String> &&
                    (w.key! as ValueKey<String>).value.startsWith('agent-use-'),
              ),
            );
            expect(use, findsOneWidget);
            await tester.tap(use);
            await _settle(tester);
            expect(container().read(activeAgentBackendProvider), targetBackend);
            expect(
              (await SharedPreferences.getInstance()).getString(pref),
              targetBackend,
            );
            expect(find.text('Saved $targetBackend'), findsOneWidget);
            expect(find.text('Saved codex'), findsNothing);

            await tester.tap(find.text('Saved $targetBackend'));
            await _settle(tester);
            expect(closed, 1);
            expect(
              wire.requests.where((r) => r['op'] == 'attach').last['key'],
              '$targetBackend/same-id',
            );
            expect(
              wire.requests.where((r) => r['op'] == 'preview').last['backend'],
              targetBackend,
            );
            final opened = wire.requests.where((r) => r['op'] == 'open').single;
            expect(opened['backend'], targetBackend);
            expect(opened['target'], {
              'kind': 'resume',
              'sessionId': 'same-id',
              'cwd': '/work/$targetBackend',
            });
            expect(
              container().read(agentChatProvider).session?.key,
              '$targetBackend/same-id',
            );
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  }

  testWidgets(
    'alternate management is explicit and keeps readiness and host-advertisement boundaries',
    (tester) async {
      useDesktop(tester, const Size(1000, 740));
      const host = HostRef.computer('alternate-dsh-controls');
      final pref = AgentBackendChoiceController.keyFor(host);
      SharedPreferences.setMockInitialValues({pref: 'codex'});
      final wire = _HistoryConnection();
      final client = DshClient(wire);
      addTearDown(client.close);
      final connection = HostConnection(
        client: client,
        isLocal: false,
        kind: HostKind.computer,
        hostId: host.id,
        hasDsh: true,
      );
      var backends = const [
        AgentBackendInfo(
          id: 'dsh',
          label: 'DSH',
          acp: false,
          installed: true,
          auth: 'missing',
        ),
        AgentBackendInfo(
          id: 'acp:dsh',
          label: 'DSH',
          acp: true,
          installed: false,
          installVersion: '1.0',
        ),
        AgentBackendInfo(
          id: 'custom:other',
          label: 'DSH',
          acp: true,
          installed: true,
          auth: 'ok',
        ),
        _codex,
      ];
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            activeHostProvider.overrideWith(() => _Host(host)),
            activeConnectionProvider.overrideWithValue(
              AsyncData<HostConnection?>(connection),
            ),
            knownAgentsProvider.overrideWith(() => _Known(backends)),
            agentBackendsProvider.overrideWith(
              (ref) async =>
                  AgentBackendsSnapshot(backends: backends, live: const []),
            ),
            agentLiveProvider.overrideWith((ref) async => const []),
            agentHostSettingsProvider.overrideWith((ref) async => null),
            modelChannelsProvider.overrideWith((ref) async => null),
          ],
          child: MaterialApp(
            theme: testTheme(Brightness.light),
            locale: AppLocale.en,
            supportedLocales: AppLocale.supported,
            localizationsDelegates: const [
              L10n.delegate,
              ...GlobalMaterialLocalizations.delegates,
            ],
            home: const AgentsPage(),
          ),
        ),
      );
      await _settle(tester);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(AgentsPage)),
      );
      final raw = _externalRow('dsh');
      await tester.scrollUntilVisible(
        raw,
        180,
        scrollable: find.byType(Scrollable).first,
      );
      expect(tester.widget<ListPageRow>(raw).title, 'DSH (dsh)');
      expect(
        find.ancestor(
          of: raw,
          matching: find.byWidgetPredicate(
            (w) => w is ListPageCard && w.title == appL10n.agentBackendMore,
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: raw, matching: find.text(appL10n.agentsUse)),
        findsNothing,
        reason: 'a sign-in-missing alternate is not a ready quick-use entry',
      );
      final acp = _externalRow('acp:dsh');
      await tester.ensureVisible(acp);
      expect(tester.widget<ListPageRow>(acp).title, 'DSH (acp:dsh)');
      expect(
        find.descendant(
          of: acp,
          matching: find.text(appL10n.agentSettingsInstall),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: acp, matching: find.text(appL10n.agentsUse)),
        findsNothing,
      );
      expect(wire.lists, isEmpty);
      expect(container.read(agentBackendChoiceProvider), 'codex');

      await tester.ensureVisible(raw);
      await tester.tap(raw);
      await _settle(tester);
      expect(
        tester
            .widget<AgentSettingsPage>(find.byType(AgentSettingsPage))
            .backendId,
        'dsh',
      );
      expect(
        container.read(agentBackendChoiceProvider),
        'codex',
        reason: 'opening exact settings does not choose it',
      );
      Navigator.of(tester.element(find.byType(AgentSettingsPage))).pop();
      await _settle(tester);

      // A same-label unrelated agent never becomes part of the alias group.
      final custom = _externalRow('custom:other');
      await tester.scrollUntilVisible(
        custom,
        -180,
        scrollable: find.byType(Scrollable).first,
      );
      expect(tester.widget<ListPageRow>(custom).title, 'DSH');

      // A fresh catalog may no longer advertise these backends. Stale known
      // entries or their names must not fabricate alternate management rows.
      backends = const [_codex];
      container.invalidate(agentBackendsProvider);
      await _settle(tester);
      expect(_externalRow('dsh'), findsNothing);
      expect(_externalRow('acp:dsh'), findsNothing);
      expect(wire.lists, isEmpty);
      expect(container.read(agentBackendChoiceProvider), 'codex');
      expect(tester.takeException(), isNull);
    },
  );
}
