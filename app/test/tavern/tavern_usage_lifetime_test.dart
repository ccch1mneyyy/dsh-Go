import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/tavern/deferred_tavern.dart';
import 'package:dsh_app/tavern/tavern_preview.dart';
import 'package:dsh_app/tavern/tavern_provider.dart';
import 'package:dsh_app/tavern/tavern_session_usage.dart';
import 'package:dsh_app/ui/tavern/tavern_usage_page.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:dsh_tavern/dsh_tavern.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';

import '../support/test_fonts.dart';

class _Queries extends PreviewTavern {
  _Queries(this.engine, {required this.holdFirst});
  final Tavern engine;
  final bool holdFirst;
  final release = Completer<void>();
  var collections = 0;
  final ids = <String>[];

  @override
  Stream<List<TavernChatSummary>> watchChats({String? characterId}) {
    collections++;
    return engine.watchChats(characterId: characterId);
  }

  @override
  Future<List<TavernPathUsage>> pathUsage(String chatId) async {
    ids.add(chatId);
    final data = await engine.pathUsage(chatId);
    if (holdFirst && ids.length == 1) await release.future;
    return data;
  }
}

void main() {
  for (final cold in [true, false]) {
    for (final shared in [false, true]) {
      testWidgets('a departed usage page releases only its own scan (cold: $cold, shared: $shared)', (tester) async {
        final dir = (await tester.runAsync(() => Directory.systemTemp.createTemp('usage-route-')))!;
        final engine = (await tester.runAsync(() => openTavern(dir.path)))!;
        final ids = (await tester.runAsync(() async {
          final card = await engine.importCard(utf8.encode('{"name":"Reader","first_mes":"Greeting"}'));
          final chats = [for (var i = 0; i < 8; i++) await engine.createChat(card.id)];
          final db = sqlite3.open('${dir.path}/tavern.sqlite3');
          try {
            db.execute('UPDATE nodes SET reported_usage = ? WHERE role = ?', [
              jsonEncode({'promptTokens': 120, 'cacheHitTokens': 20, 'completionTokens': 30, 'model': 'example'}),
              'character',
            ]);
          } finally {
            db.close();
          }
          return chats;
        }))!;
        final opening = Completer<Tavern>();
        final store = _Queries(engine, holdFirst: !cold);
        final deferred = DeferredTavern(opening.future);
        if (!cold) opening.complete(store);
        final container = ProviderContainer(overrides: [tavernProvider.overrideWith((_) => deferred)]);
        addTearDown(() async {
          if (!opening.isCompleted) opening.complete(store);
          if (!store.release.isCompleted) store.release.complete();
          container.dispose();
          await engine.close();
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });
        final navigator = GlobalKey<NavigatorState>();
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              navigatorKey: navigator,
              theme: withTestFonts(buildLightTheme()),
              locale: const Locale('en'),
              localizationsDelegates: GlobalMaterialLocalizations.delegates,
              home: const SizedBox(),
            ),
          ),
        );
        final extra = shared ? container.listen(tavernAllUsageProvider, (_, _) {}) : null;
        Future<void> routeFrames() async {
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));
          await tester.pump();
        }

        Future<void> waitFor(bool Function() ready) async {
          for (var turn = 0; turn < 100 && !ready(); turn++) {
            await tester.runAsync(() => Future<void>.delayed(Duration.zero));
            await tester.pump();
          }
          expect(ready(), isTrue);
        }

        Future<void> enter() async {
          unawaited(navigator.currentState!.push(TavernUsagePage.route()));
          await routeFrames();
        }

        Future<void> checkTotals() async {
          await waitFor(() => container.read(tavernAllUsageProvider).hasValue);
          final rows = container.read(tavernAllUsageProvider).requireValue;
          expect(rows.map((row) => row.chat.id), unorderedEquals(ids));
          expect(rows.map((row) => row.total), everyElement(150));
        }

        await enter();
        if (!cold) await waitFor(() => store.ids.isNotEmpty);
        expect(store.ids.length, cold ? 0 : 1);
        navigator.currentState!.pop();
        await routeFrames();
        if (!shared) await waitFor(() => !container.exists(tavernAllUsageProvider));
        if (cold) opening.complete(store);
        store.release.complete();
        if (extra != null) {
          await checkTotals();
          extra.close();
          await waitFor(() => !container.exists(tavernAllUsageProvider));
        }

        await enter();
        await checkTotals();
        await tester.pump();
        expect(find.byKey(const ValueKey('tavern-usage-total')), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
        // The reopened page reads all eight exactly once. Unobserved work from the first
        // visit can only contribute the warm query that was already admitted before pop.
        final otherIds = List.of(store.ids);
        for (final id in ids) {
          expect(otherIds.remove(id), isTrue);
        }
        if (shared) {
          expect(otherIds, unorderedEquals(ids));
        } else {
          expect(otherIds, cold ? isEmpty : [store.ids.first]);
        }
        expect(store.collections, cold && !shared ? 1 : 2);
      });
    }
  }
}
