import 'dart:async';

import 'package:dsh_app/state/session_search.dart';
import 'package:dsh_app/state/sessions_state.dart';
import 'package:dsh_app/ui/shell/session_search_page.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../shell/golden_harness.dart';
import 'support.dart';

final _firstIds = ['s1', for (var i = 1; i < 20; i++) 'missing-$i'];

class _Client extends DshClient {
  _Client() : super(DshConnection(Uri.parse('http://127.0.0.1:9')));

  final requests = <(String, List<String>)>[];
  bool fail = false;
  Completer<void>? gate;

  @override
  Future<SessionSearchWindow> searchSessionsWindow(String query, {List<String>? seen}) async {
    seen ??= const [];
    requests.add((query, seen));
    final ids = query == 'next'
        ? ['s2']
        : seen.isEmpty
        ? _firstIds
        : seen.contains('s3')
        ? ['a1']
        : ['s3'];
    final more = ids.last != 'a1' && query != 'next';
    if (seen.isNotEmpty) {
      await gate?.future;
      if (fail) throw const DshTransportException('disconnected');
    }
    return (
      page: (items: [for (final id in ids) (sessionId: id, snippet: 'found $query')], hasMore: more),
      canLoadMore: more,
    );
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  final more = find.byKey(const ValueKey('session-search-more'));

  Future<void> type(WidgetTester tester, String query) async {
    await tester.enterText(find.byType(TextField), query);
    await tester.pump(SessionSearchController.debounce);
    await tester.pumpAndSettle();
  }

  Future<_Client> open(WidgetTester tester, {bool archivedOnly = false}) async {
    usePhoneSurface(tester);
    final client = _Client();
    addTearDown(client.close);
    await tester.pumpWidget(
      goldenApp(
        home: SessionSearchPage(now: searchNow, archivedOnly: archivedOnly),
        brightness: Brightness.light,
        overrides: [
          sessionsProvider.overrideWith(() => SearchSessions(sampleSearchSessions(), sampleArchivedSessions())),
          sessionContentSearchProvider.overrideWithValue(HostContentSearch(client)),
          currentSessionProvider.overrideWith(() => FakeCurrentSession(null)),
        ],
      ),
    );
    await tester.pump();
    await type(tester, 'needle');
    return client;
  }

  for (final archivedOnly in [false, true]) {
    testWidgets('each tap reveals one more ranked window beyond 20 hits (archived only: $archivedOnly)', (
      tester,
    ) async {
      final client = await open(tester, archivedOnly: archivedOnly);
      expect(client.requests, hasLength(1));
      expect(find.text('修复登录按钮重复提交'), archivedOnly ? findsNothing : findsOneWidget);
      expect(find.text('给设置页加深色模式'), findsNothing);
      await tester.tap(more);
      await tester.pumpAndSettle();
      expect(client.requests, hasLength(2));
      expect(client.requests.last.$2, _firstIds);
      expect(find.text('给设置页加深色模式'), archivedOnly ? findsNothing : findsOneWidget);
      await tester.tap(more);
      await tester.pumpAndSettle();
      expect(client.requests, hasLength(3));
      expect(client.requests.last.$2, [..._firstIds, 's3']);
      expect(find.text('旧版登录接口迁移笔记'), findsOneWidget);
      expect(find.byType(SearchResultTile), findsNWidgets(archivedOnly ? 1 : 3));
      expect(more, findsNothing);
    });
  }

  testWidgets('a failed continuation retains results and retries the same page', (tester) async {
    final client = await open(tester);
    client.fail = true;
    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(find.text('修复登录按钮重复提交'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    client.fail = false;
    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(client.requests, hasLength(3));
    expect(client.requests.last.$2, _firstIds);
    expect(find.text('给设置页加深色模式'), findsOneWidget);
  });

  testWidgets('double tap cannot duplicate a pending page and changing the query retires the late answer', (
    tester,
  ) async {
    final client = await open(tester);
    final gate = client.gate = Completer<void>();
    await tester.tap(more);
    await tester.tap(more);
    await tester.pump();
    expect(client.requests, hasLength(2));
    expect(find.text('修复登录按钮重复提交'), findsOneWidget);
    await type(tester, 'next');
    gate.complete();
    await tester.pumpAndSettle();
    expect(client.requests, hasLength(3));
    expect(find.text('登录页加上记住密码'), findsOneWidget);
    expect(find.text('给设置页加深色模式'), findsNothing);
    expect(more, findsNothing);
  });
}
