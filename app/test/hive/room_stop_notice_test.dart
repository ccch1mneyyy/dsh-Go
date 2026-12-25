// SPDX-License-Identifier: MIT
import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/state/hive_state.dart';
import 'package:dsh_app/ui/hive/room_chronicle.dart';
import 'package:dsh_app/ui/hive/room_dock.dart';
import 'package:dsh_app/ui/hive/room_side.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../chat/support/harness.dart';
import 'hive_sample.dart';

class _CountingWatch extends HiveWatch {
  _CountingWatch() : super(AgentChannel(() => throw const DshClosedException('synthetic channel')));
  final stopped = <String>[];
  @override
  Future<void> stopRoom(String room) async => stopped.add(room);
}

({HiveRoom room, HiveModel model, _CountingWatch watch}) _fixture({required bool paused}) {
  final watch = _CountingWatch();
  final sources = hiveSampleAcross(watch: watch);
  if (paused) {
    final record = RoomRecord.fromJson({
      'id': '999.phone.a',
      'at': [999, 'phone'],
      'time': hiveNow,
      'by': 'you',
      'paused': true,
    })!;
    for (final source in sources) {
      for (final log in source.view.rooms.values) {
        log.know(record);
      }
    }
  }
  final model = HiveModel.of(sources);
  return (room: model.rooms.single, model: model, watch: watch);
}

Future<void> _show(WidgetTester t, Locale locale, Widget body, {bool narrow = false}) async {
  usePhoneView(t);
  if (narrow) t.view.physicalSize = const Size(640, 1600);
  await t.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        locale: locale,
        supportedLocales: L10n.supportedLocales,
        localizationsDelegates: L10n.localizationsDelegates,
        theme: testTheme(Brightness.light),
        builder: (context, child) => narrow
            ? MediaQuery(
                data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(2)),
                child: child!,
              )
            : child!,
        home: Scaffold(body: body),
      ),
    ),
  );
  await t.pumpAndSettle();
}

void main() {
  for (final e in [
    (locale: const Locale('zh'), title: '全部停下', status: '已停止，不会自动重试', hint: '未开始或被中断的回复不会自动补发。请先查看已有结果，需要时再发新消息。'),
    (
      locale: const Locale('en'),
      title: 'Stop everybody',
      status: 'Stopped. No automatic retry.',
      hint: 'Replies that didn’t start or finish aren’t retried automatically. Check what was done before sending a new request.',
    ),
  ]) {
    testWidgets('${e.locale}: the real stop control explains the effect and sends one stop only', (t) async {
      final f = _fixture(paused: false);
      await _show(
        t,
        e.locale,
        RoomDock(room: f.room, model: f.model, now: hiveNow, stuck: null, opens: true, onOpen: (_) {}),
      );
      final control = find.byTooltip('${e.title}\n${e.hint}');
      expect(control, findsOneWidget);
      await t.tap(control);
      await t.pump();
      expect(f.watch.stopped, [f.room.id]);
    });
    testWidgets('${e.locale}: the side sheet explains stop before the user acts', (t) async {
      final f = _fixture(paused: false);
      await _show(t, e.locale, RoomSide(room: f.room, model: f.model, now: hiveNow, onEnter: (_) {}, onSayTo: (_) {}));
      final stop = find.text(e.title);
      await t.scrollUntilVisible(stop, 400, scrollable: find.byType(Scrollable).first);
      await t.ensureVisible(stop);
      expect(find.text(e.hint, skipOffstage: false), findsOneWidget);
      expect(f.watch.stopped, isEmpty);
      await t.tap(stop);
      await t.pump();
      expect(f.watch.stopped, [f.room.id]);
    });
    testWidgets('${e.locale}: a stopped room shows no-retry status and the full notice in its digest', (t) async {
      final f = _fixture(paused: true);
      await _show(
        t,
        e.locale,
        Column(
          children: [
            RoomDock(room: f.room, model: f.model, now: hiveNow, stuck: null, opens: true, onOpen: (_) {}),
            Builder(builder: (c) => RoomDigest.of(f.room, f.model, c.l10n, hiveNow) ?? const SizedBox()),
          ],
        ),
      );
      expect(find.text(e.status), findsOneWidget);
      expect(find.text(e.hint), findsOneWidget);
      expect(f.watch.stopped, isEmpty);
    });
  }
  testWidgets('the last clause of the stopped-room digest is visible on a 320 dp screen at double text size', (
    t,
  ) async {
    final f = _fixture(paused: true);
    const locale = Locale('en');
    final hint = AppLocale.lookup(locale).roomStopHint;
    await _show(
      t,
      locale,
      RoomSide(room: f.room, model: f.model, now: hiveNow, onEnter: (_) {}, onSayTo: (_) {}),
      narrow: true,
    );
    final notice = find.text(hint);
    final scroll = find.byType(Scrollable).first;
    await t.scrollUntilVisible(notice, 160, scrollable: scroll);
    await t.ensureVisible(notice);
    await t.pump();
    final paragraph = t.renderObject<RenderParagraph>(find.descendant(of: notice, matching: find.byType(RichText)));
    final boxes = paragraph.getBoxesForSelection(TextSelection(baseOffset: hint.length - 1, extentOffset: hint.length));
    expect(boxes, isNotEmpty);
    final lastGlyph = paragraph.localToGlobal(boxes.last.toRect().center);
    expect(
      t.getRect(scroll).contains(lastGlyph),
      isTrue,
      reason: 'the final period must be in the visible scroll area',
    );
    expect(f.watch.stopped, isEmpty);
  });
}
