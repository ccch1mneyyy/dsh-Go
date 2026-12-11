// The chart kinds model cards gained in batch 4 (gantt, funnel, waterfall,
// box plot, candlestick): lenient reading, plugin views kept as they were,
// what each reads as, touch readouts, sizes, a gantt's today line and rows
// that scroll, live glides; full screen, a wide chart's key and value axis
// kept in view while it scrolls and a pinch that holds the category under
// the fingers. Also the review fixes that came with it: the heatmap legend's
// middle, a full-screen page that grew late, a scatter readout in a glide,
// and numbers at the ends of what a double holds.

import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:dsh_app/ui/chat/dsh_ui/dsh_ui.dart';
import 'package:dsh_app/ui/chat/dsh_ui/dsh_ui_chart.dart';
import 'package:dsh_app/ui/chat/dsh_ui/dsh_ui_fullscreen.dart' show dshUiOpenFullscreen;
import 'package:dsh_app/ui/chat/dsh_ui/dsh_ui_fullscreen_fill.dart';
import 'package:dsh_app/ui/chat/dsh_ui/dsh_ui_plot.dart';
import 'package:dsh_app/ui/theme/glass.dart' show GlassSurface;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/harness.dart';

DshUiView ok(Object? json) {
  final parsed = parseDshUiUncached(jsonEncode(json));
  if (parsed is DshUiInvalid) fail('expected a view, got ${parsed.error}');
  return (parsed as DshUiParsed).view;
}

DshUiChart chartOf(Object? json) => ok(json).nodes.whereType<DshUiChart>().single;

String summary(Object json) => dshUiSummaryOf(jsonEncode(json));

Widget host(Widget child, {double width = 360, bool reduced = false}) => testApp(
  Scaffold(
    body: MediaQuery(
      data: MediaQueryData(disableAnimations: reduced, size: const Size(390, 844)),
      child: Center(
        child: SizedBox(
          width: width,
          child: SingleChildScrollView(child: child),
        ),
      ),
    ),
  ),
);

Finder painter(String name) =>
    find.byWidgetPredicate((w) => w is CustomPaint && w.painter.runtimeType.toString() == name);

/// Every call a painter makes, as (method, arguments).
List<(Symbol, List<dynamic>)> calls(WidgetTester tester, Finder finder) {
  final out = <(Symbol, List<dynamic>)>[];
  expect(
    finder,
    paints..everything((method, args) {
      out.add((method, args));
      return true;
    }),
  );
  return out;
}

final plan = {
  'type': 'chart',
  'kind': 'gantt',
  'tasks': [
    {'name': '设计', 'start': '2026-12-01', 'end': '2026-12-05', 'progress': 0.6, 'group': '一期'},
    {'name': '开发', 'start': '2026-12-06', 'days': 10, 'progress': '40%', 'group': '一期'},
    {'name': '评审', 'start': '2026-12-16', 'milestone': true, 'group': '二期'},
    {'name': '上线', 'start': '2026-12-18', 'end': '2026-12-20', 'group': '二期'},
  ],
};

final funnel = {
  'type': 'chart',
  'kind': 'funnel',
  'unit': '人',
  'stages': [
    {'label': '访问', 'value': 1000},
    {'label': '注册', 'value': 400},
    {'label': '下单', 'value': 120},
  ],
};

final waterfall = {
  'type': 'chart',
  'kind': 'waterfall',
  'unit': '万',
  'steps': [
    {'label': '收入', 'value': 100},
    {'label': '补贴', 'value': 30},
    {'label': '成本', 'value': -40},
    {'label': '利润', 'total': true},
  ],
};

final boxes = {
  'type': 'chart',
  'kind': 'boxplot',
  'unit': '分',
  'boxes': [
    {
      'label': '一班',
      'values': [1, 2, 3, 4, 5, 6, 7, 8, 9, 30],
    },
    {'label': '二班', 'min': 2, 'q1': 4, 'median': 6, 'q3': 7, 'max': 9},
  ],
};

final candles = {
  'type': 'chart',
  'kind': 'candlestick',
  'unit': '元',
  'candles': [
    {'t': '2026-12-01', 'o': 10, 'h': 12, 'l': 9, 'c': 11, 'v': 1200},
    ['2026-12-02', 11, 11.5, 10, 10.5, 900],
    {'t': '2026-12-03', 'open': 10.5, 'high': 13, 'low': 10.2, 'close': 12.6, 'volume': 2100},
  ],
};

void main() {
  setUpAll(loadTestFonts);

  group('reading', () {
    test('a gantt reads dates, whole days, milestones, progress and groups', () {
      final chart = chartOf({
        ...plan,
        'tasks': [
          ...plan['tasks']! as List,
          {'name': '复盘', 'start': '2026年12月21日 14:30'},
        ],
      });
      final g = chart.gantt!;
      expect(chart.categories, ['设计', '开发', '评审', '上线', '复盘']);
      // A date alone runs to the end of its day.
      expect((g.tasks[0].start, g.tasks[0].end), (DateTime.utc(2026, 12, 1), DateTime.utc(2026, 12, 6)));
      expect(g.tasks[0].progress, 0.6);
      expect((g.tasks[1].end, g.tasks[1].progress), (DateTime.utc(2026, 12, 16), 0.4));
      expect((g.tasks[2].milestone, g.tasks[2].end), (true, DateTime.utc(2026, 12, 16)));
      // No end and no days: a point in time.
      expect((g.tasks[4].milestone, g.tasks[4].start), (true, DateTime.utc(2026, 12, 21, 14, 30)));
      expect(g.timed, isTrue);
      expect(g.groups, ['一期', '二期']);
      expect(dshUiGanttSpan(chartOf(plan).gantt!), (DateTime.utc(2026, 12, 1), DateTime.utc(2026, 12, 20)));
    });

    test('a gantt skips what it cannot read, puts ends after starts and keeps 40', () {
      final view = ok({
        'type': 'chart',
        'kind': 'gantt',
        'today': 'soon',
        'tasks': [
          {'name': 'a', 'start': '12/1'},
          {'name': 'b', 'start': '2026-02-30'},
          {'name': 'c', 'start': '2026-12-05', 'end': '2026-12-01'},
        ],
      });
      final g = (view.root as DshUiChart).gantt!;
      expect((g.tasks.single.start, g.tasks.single.end), (DateTime.utc(2026, 12, 1), DateTime.utc(2026, 12, 6)));
      expect(view.issues.map((i) => i.path), ['view.tasks', 'view.tasks', 'view.today']);
      final many = chartOf({
        'type': 'chart',
        'kind': 'gantt',
        'today': false,
        'tasks': [
          for (var i = 0; i < 45; i++) {'name': '$i', 'start': '2026-12-01', 'days': 1},
        ],
      });
      expect(many.gantt!.tasks, hasLength(DshUiChartLimits.ganttTasks));
      expect(many.truncation, isNotNull);
      expect(many.gantt!.showToday, isFalse);
    });

    test('a funnel and a waterfall read stages and steps every way they come', () {
      final f = chartOf(funnel);
      expect(f.categories, ['访问', '注册', '下单']);
      expect(f.series.single.values, [1000.0, 400.0, 120.0]);
      final pairs = ok({
        'type': 'chart',
        'kind': 'funnel',
        'stages': [
          ['a', 10],
          ['b', -2],
        ],
      });
      expect((pairs.root as DshUiChart).series.single.values, [10.0, 0.0]);
      expect(pairs.issues.single.path, 'view.stages');

      final w = chartOf(waterfall);
      expect(w.totals, [false, false, false, true]);
      expect(dshUiWaterfallBars(w), [(0.0, 100.0), (100.0, 130.0), (130.0, 90.0), (0.0, 90.0)]);
      // A total with a number sets the running total.
      final set = chartOf({
        'type': 'chart',
        'kind': 'waterfall',
        'categories': ['a', 'b', 'c'],
        'values': [5, 5, 20],
      });
      expect(dshUiWaterfallBars(set), [(0.0, 5.0), (5.0, 10.0), (10.0, 30.0)]);
      final reset = chartOf({
        ...waterfall,
        'steps': [
          {'label': 'a', 'value': 5},
          {'label': 'b', 'value': 50, 'total': true},
          {'label': 'c', 'value': -10},
        ],
      });
      expect(dshUiWaterfallBars(reset), [(0.0, 5.0), (0.0, 50.0), (50.0, 40.0)]);
    });

    test('a box plot works out quartiles, whiskers and outliers, or takes five numbers', () {
      final chart = chartOf(boxes);
      final [a, b] = chart.boxplot!.boxes;
      expect((a.min, a.q1, a.median, a.q3, a.max), (1.0, 3.25, 5.5, 7.75, 9.0));
      expect(a.outliers, [30.0]);
      expect(a.count, 10);
      expect((b.min, b.median, b.max, b.count), (2.0, 6.0, 9.0, null));
      expect(chart.boxplot!.horizontal, isFalse);
      final odd = ok({
        'type': 'chart',
        'kind': 'box',
        'horizontal': true,
        'boxes': [
          {'name': 'x', 'min': 9, 'q1': 4, 'median': 6, 'q3': 7, 'max': 2},
          {'name': 'y', 'values': []},
        ],
      });
      final box = (odd.root as DshUiChart).boxplot!;
      expect((box.boxes.single.min, box.boxes.single.max, box.horizontal), (2.0, 9.0, true));
      expect(odd.issues, hasLength(2));
    });

    test('candles come as objects or arrays; the latest 250 are kept', () {
      final chart = chartOf(candles);
      final c = chart.candles!;
      expect(chart.categories, ['2026-12-01', '2026-12-02', '2026-12-03']);
      expect((c.candles[1].open, c.candles[1].high, c.candles[1].low, c.candles[1].close), (11.0, 11.5, 10.0, 10.5));
      expect((c.candles[2].volume, c.riseRed, c.volume), (2100.0, true, true));
      // A high under its close is widened, and said so.
      final odd = ok({
        'type': 'chart',
        'kind': 'kline',
        'rise': 'green',
        'candles': [
          [1, 2, 0.5, 3],
          ['x', 'y'],
        ],
      });
      final kept = (odd.root as DshUiChart).candles!;
      expect((kept.candles.single.high, kept.riseRed), (3.0, false));
      expect(odd.issues, hasLength(2));
      final long = chartOf({
        'type': 'chart',
        'kind': 'candlestick',
        'candles': [
          for (var i = 0; i < 260; i++) ['d$i', i, i + 1, i - 1, i + 0.5],
        ],
      });
      expect((long.categories.first, long.categories.length), ('d10', DshUiChartLimits.candles));
      expect(long.truncation, isNotNull);
    });

    test('plugin views keep the kinds their SDK knows', () {
      final parsed = parseDshUiPluginUncached({
        'type': 'chart',
        'kind': 'gantt',
        'categories': ['a', 'b'],
        'series': [
          {
            'values': [1, 2],
          },
        ],
      }, profile: DshUiProfile.toolCard);
      final chart = (parsed as DshUiParsed).view.root as DshUiChart;
      expect((chart.kind, chart.gantt), (DshUiChartKind.bar, null));
    });

    test('each reads as one line', () {
      expect(summary(plan), '[视图] 图表：甘特图，4 项，12/1 到 12/20');
      expect(summary(funnel), '[视图] 图表：访问=1,000 人, 注册=400 人, 下单=120 人');
      // (Clipped where every summary is.)
      expect(summary(waterfall), startsWith('[视图] 图表：收入=+100 万, 补贴=+30 万, 成本=−40 万, 利润=90'));
      expect(summary(boxes), '[视图] 图表：一班 中位数 5.5 分, 二班 中位数 6 分');
      expect(summary(candles), '[视图] 图表：K 线 3 根，最后收盘 12.6 元（+20%）');
    });
  });

  group('drawing', () {
    testWidgets('each kind fills a set height at any width', (tester) async {
      for (final json in [funnel, waterfall, boxes, candles]) {
        for (final width in [160.0, 360.0, 900.0]) {
          await tester.pumpWidget(host(DshUiChartView(chart: chartOf(json), height: 300, header: false), width: width));
          expect(tester.getSize(find.byType(DshUiChartView)).height, moreOrLessEquals(300), reason: '${json['kind']}');
        }
      }
      // A gantt takes what its rows need, up to the height.
      await tester.pumpWidget(host(DshUiChartView(chart: chartOf(plan), height: 300)));
      expect(tester.getSize(find.byType(DshUiChartView)).height, lessThanOrEqualTo(300));
      expect(tester.takeException(), isNull);
    });

    testWidgets('a touch reads a task, a stage, a step, a box and a candle', (tester) async {
      Future<void> tapAt(Map<String, Object?> json, String name, Offset Function(Rect) at) async {
        await tester.pumpWidget(host(DshUiChartView(chart: chartOf(json))));
        await tester.tapAt(at(tester.getRect(painter(name))));
        await tester.pump();
        expect(tester.takeException(), isNull, reason: name);
      }

      await tapAt(plan, '_GanttPainter', (r) => Offset(r.center.dx, r.top + 14));
      expect(find.text('12/1 – 12/5'), findsOneWidget);
      expect(find.text('5 天'), findsOneWidget);
      expect(find.text('进度'), findsOneWidget);

      await tapAt(funnel, '_FunnelPainter', (r) => Offset(r.center.dx, r.top + 60));
      expect(find.text('转化率'), findsOneWidget);
      expect(find.textContaining('40%', findRichText: true), findsWidgets);

      await tapAt(waterfall, '_WaterfallPainter', (r) => Offset(r.left + r.width * 0.62, r.center.dy));
      expect(find.text('累计'), findsOneWidget);

      await tapAt(boxes, '_BoxPainter', (r) => Offset(r.left + r.width * 0.4, r.center.dy));
      expect(find.text('中位数'), findsOneWidget);
      expect(find.text('异常值'), findsOneWidget);

      await tapAt(candles, '_CandlePainter', (r) => Offset(r.right - 20, r.center.dy));
      expect(find.text('收盘'), findsOneWidget);
      expect(find.textContaining('+20%', findRichText: true), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a gantt marks today: as given, now while the plan runs, or not at all', (tester) async {
      int todayLines() => calls(
        tester,
        painter('_GanttPainter'),
      ).where((c) => c.$1 == #drawLine && (c.$2[2] as Paint).strokeWidth == 1.25).length;
      await tester.pumpWidget(host(DshUiChartView(chart: chartOf({...plan, 'today': '2026-12-10'}))));
      expect(todayLines(), 1);
      await tester.pumpWidget(host(DshUiChartView(chart: chartOf({...plan, 'today': false}))));
      expect(todayLines(), 0);
      await withClock(Clock.fixed(DateTime(2026, 12, 8, 9)), () async {
        await tester.pumpWidget(host(DshUiChartView(chart: chartOf(plan))));
        expect(todayLines(), 1);
      });
      await withClock(Clock.fixed(DateTime(2027, 3, 1)), () async {
        await tester.pumpWidget(host(DshUiChartView(key: const ValueKey('later'), chart: chartOf(plan))));
        expect(todayLines(), 0);
      });
    });

    testWidgets('many tasks scroll under the time axis', (tester) async {
      Map<String, Object?> tasks(int n) => {
        'type': 'chart',
        'kind': 'gantt',
        'tasks': [
          for (var i = 0; i < n; i++) {'name': '任务$i', 'start': '2026-12-${i % 20 + 1}', 'days': 3},
        ],
      };
      final rows = find.descendant(of: find.byType(DshUiChartView), matching: find.byType(SingleChildScrollView));
      await tester.pumpWidget(host(DshUiChartView(chart: chartOf(tasks(6)))));
      expect(rows, findsNothing);
      await tester.pumpWidget(host(DshUiChartView(chart: chartOf(tasks(16)))));
      expect(rows, findsOneWidget);
      final axis = tester.getRect(painter('_GanttAxisPainter'));
      await tester.drag(rows, const Offset(0, -120));
      await tester.pump();
      expect(tester.getRect(painter('_GanttAxisPainter')), axis);
    });

    testWidgets('each kind says what it is', (tester) async {
      final handle = tester.ensureSemantics();
      for (final (json, label) in [
        (plan, RegExp('^甘特图。设计：12/1 到 12/5，进度 60%')),
        (funnel, RegExp('^漏斗图。访问 1,000 人，注册 400 人，转化 40%')),
        (waterfall, RegExp('^瀑布图。收入 \\+100 万，累计 100 万.*利润：合计 90 万')),
        (boxes, RegExp('^箱线图。一班：最小 1 分，下四分位 3.25 分，中位数 5.5 分.*1 个异常值')),
        (candles, RegExp('^K 线图。3 根，2026-12-01 到 2026-12-03：最高 13 元，最低 9 元')),
      ]) {
        await tester.pumpWidget(host(DshUiChartView(chart: chartOf(json))));
        expect(find.bySemanticsLabel(label), findsOneWidget, reason: '${json['kind']}');
      }
      handle.dispose();
    });

    testWidgets('a live plan glides as it moves on; the same plan again does not', (tester) async {
      DshUiChart at(double progress) => chartOf({
        ...plan,
        'tasks': [
          {'name': '设计', 'start': '2026-12-01', 'end': '2026-12-05', 'progress': progress},
        ],
      });
      final shown = ValueNotifier(at(0.2));
      addTearDown(shown.dispose);
      await tester.pumpWidget(
        host(
          ValueListenableBuilder(
            valueListenable: shown,
            builder: (_, chart, _) => DshUiChartView(chart: chart),
          ),
        ),
      );
      await tester.pumpAndSettle();
      shown.value = at(0.2);
      await tester.pump();
      expect(tester.binding.transientCallbackCount, 0);
      shown.value = at(0.8);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(tester.binding.transientCallbackCount, greaterThan(0));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  group('full screen', () {
    Future<void> open(WidgetTester tester, DshUiNode node) async {
      usePhoneView(tester);
      await tester.pumpWidget(
        testApp(
          Scaffold(
            body: Builder(
              builder: (context) =>
                  TextButton(onPressed: () => dshUiOpenFullscreen(context, node), child: const Text('open')),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    DshUiChart long(int n, {String kind = 'line'}) => chartOf({
      'type': 'chart',
      'kind': kind,
      'unit': '件',
      'categories': [for (var i = 0; i < n; i++) 'c$i'],
      'series': [
        {
          'name': '销量',
          'values': [for (var i = 0; i < n; i++) 1000 + i * 37 % 400],
        },
        {
          'name': '退货',
          'values': [for (var i = 0; i < n; i++) 100 + i * 13 % 90],
        },
      ],
    });

    ScrollPosition sideways(WidgetTester tester) => tester
        .state<ScrollableState>(
          find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.right),
        )
        .position;

    testWidgets('a wide chart keeps its key and value axis in view while it scrolls', (tester) async {
      await open(tester, long(40));
      final key = tester.getRect(find.text('销量'));
      final scroll = sideways(tester);
      expect(scroll.maxScrollExtent, greaterThan(0));
      await tester.dragFrom(Offset(300, tester.getCenter(find.byType(DshUiChartView)).dy), const Offset(-300, 0));
      await tester.pumpAndSettle();
      expect(scroll.pixels, greaterThan(100));
      expect(tester.getRect(find.text('销量')), key);
      // The numbers sit just inside the page's left edge, however far it went.
      final labels = calls(tester, painter('_PinnedTicks')).where((c) => c.$1 == #drawParagraph);
      expect(labels, isNotEmpty);
      for (final (_, args) in labels) {
        expect((args[1] as Offset).dx, inInclusiveRange(scroll.pixels, scroll.pixels + 60));
      }
    });

    testWidgets('a pinch keeps the category under the fingers', (tester) async {
      await open(tester, long(16));
      final chart = tester.getRect(find.byType(DshUiChartView));
      final at = Offset(chart.left + chart.width * 0.55, chart.center.dy);
      String? read() {
        final titles = find.descendant(of: find.byType(GlassSurface), matching: find.textContaining(RegExp(r'^c\d+$')));
        return titles.evaluate().isEmpty ? null : (titles.evaluate().first.widget as Text).data;
      }

      await tester.tapAt(at);
      await tester.pump();
      final before = read();
      expect(before, isNotNull);
      await tester.tapAt(at);
      await tester.pump();
      final a = await tester.startGesture(at - const Offset(20, 0), pointer: 7);
      final b = await tester.startGesture(at + const Offset(20, 0), pointer: 8);
      for (var i = 0; i < 10; i++) {
        await a.moveBy(const Offset(-4, 0));
        await b.moveBy(const Offset(4, 0));
        await tester.pump();
      }
      await a.up();
      await b.up();
      await tester.pumpAndSettle();
      await tester.tapAt(at);
      await tester.pump();
      expect(read(), before);
    });

    testWidgets('a finger lifted and another put down carries the pinch on', (tester) async {
      await open(tester, long(16));
      final view = find.byType(DshUiChartView);
      final at = tester.getCenter(view);
      final start = tester.getSize(view).width;
      final a = await tester.startGesture(at - const Offset(20, 0), pointer: 1);
      final b = await tester.startGesture(at + const Offset(20, 0), pointer: 2);
      for (var i = 0; i < 5; i++) {
        await a.moveBy(const Offset(-4, 0));
        await b.moveBy(const Offset(4, 0));
        await tester.pump();
      }
      await b.up();
      await tester.pump();
      final first = tester.getSize(view).width;
      expect(first, greaterThan(start));
      final c = await tester.startGesture(at + const Offset(20, 0), pointer: 3);
      for (var i = 0; i < 5; i++) {
        await a.moveBy(const Offset(-4, 0));
        await c.moveBy(const Offset(4, 0));
        await tester.pump();
      }
      await a.up();
      await c.up();
      await tester.pumpAndSettle();
      expect(tester.getSize(view).width, greaterThan(first + 1));
    });

    testWidgets('a long plan scrolls sideways under its names', (tester) async {
      await open(
        tester,
        chartOf({
          'type': 'chart',
          'kind': 'gantt',
          'tasks': [
            {'name': '备考', 'start': '2026-01-05', 'end': '2026-06-20', 'progress': 0.5},
            {'name': '冲刺', 'start': '2026-06-01', 'end': '2026-07-10'},
          ],
        }),
      );
      final scroll = sideways(tester);
      expect(scroll.maxScrollExtent, greaterThan(0));
      await tester.dragFrom(Offset(300, tester.getCenter(find.byType(DshUiChartView)).dy), const Offset(-400, 0));
      await tester.pumpAndSettle();
      final names = calls(tester, painter('_GanttPainter')).where((c) => c.$1 == #drawParagraph).toList();
      // 备考, 冲刺 (and a progress label): the names at the page's left edge.
      expect((names.last.$2[1] as Offset).dx, moreOrLessEquals(scroll.pixels));
      expect(tester.takeException(), isNull);
    });
  });

  group('review fixes', () {
    test('the heatmap scale bar has its neutral middle where the cells have it', () {
      final ramp = [for (var i = 0; i < 65; i++) Color(0xFF000000 | i)];
      for (final zero in [0.5, 0.25, 0.8]) {
        final (colors, stops) = dshUiHeatLegend(ramp, zero);
        expect(colors.length, stops.length);
        expect(colors.toSet(), hasLength(colors.length), reason: 'no colour twice');
        expect(stops[colors.indexOf(ramp[32])], moreOrLessEquals(zero));
        expect((stops.first, stops.last), (0.0, 1.0));
      }
    });

    testWidgets('a full-screen page that grows after it was fitted scrolls', (tester) async {
      final extra = ValueNotifier(0.0);
      addTearDown(extra.dispose);
      await tester.pumpWidget(
        testApp(
          Scaffold(
            body: DshUiFullscreenFill(
              builder: (height) => Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(height: height),
                  ValueListenableBuilder(
                    valueListenable: extra,
                    builder: (_, h, _) => SizedBox(height: h),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      ScrollPhysics? physics() => tester.widget<SingleChildScrollView>(find.byType(SingleChildScrollView)).physics;
      for (final h in [10.0, 20.0]) {
        extra.value = h;
        await tester.pumpAndSettle();
      }
      expect(physics(), isA<NeverScrollableScrollPhysics>());
      // Past the corrections: too tall for the page now.
      extra.value = 400;
      await tester.pumpAndSettle();
      expect(physics(), isNull);
    });

    testWidgets('a point touched in a glide has its readout where it is drawn, and on with it', (tester) async {
      DshUiChart at(double x) => chartOf({
        'type': 'chart',
        'kind': 'scatter',
        'points': [
          [0, 0],
          [10, 10],
          [x, 5],
        ],
      });
      final shown = ValueNotifier(at(4));
      addTearDown(shown.dispose);
      await tester.pumpWidget(
        host(
          ValueListenableBuilder(
            valueListenable: shown,
            builder: (_, chart, _) => DshUiChartView(chart: chart),
          ),
        ),
      );
      final plot = tester.getRect(painter('_ScatterPainter'));
      // Where the moving point is drawn now: of the dots, the one in the middle.
      Offset dot() {
        final centres = [
          for (final (method, args) in calls(tester, painter('_ScatterPainter')))
            if (method == #drawCircle) args[0] as Offset,
        ];
        centres.sort((a, b) => a.dx.compareTo(b.dx));
        return plot.topLeft + centres[centres.length ~/ 2];
      }

      double tip() => tester.getCenter(find.byType(GlassSurface)).dx;
      await tester.tapAt(dot());
      await tester.pump();
      final still = tip();
      // Same axes, the point sets off right; touched where it is drawn.
      shown.value = at(7);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      await tester.tapAt(dot());
      await tester.pump();
      final early = tip();
      await tester.pump(const Duration(milliseconds: 24));
      final mid = tip();
      await tester.pumpAndSettle();
      final end = tip();
      expect(early, lessThan(still + 30));
      expect(mid, inExclusiveRange(early + 2, end - 2));
    });

    testWidgets('numbers at the ends of what a double holds still draw', (tester) async {
      final gauge = chartOf({'type': 'chart', 'kind': 'gauge', 'value': 1e308, 'min': 1e308}).gauge!;
      expect((gauge.max.isFinite, gauge.max > gauge.min), (true, true));
      final top = chartOf({'type': 'chart', 'kind': 'gauge', 'value': 1.7e308}).gauge!;
      expect(top.max.isFinite, isTrue);
      expect(chartOf({'type': 'chart', 'kind': 'gauge', 'value': 120, 'min': 150}).gauge!.max, 300);

      void finitePaths(String name) {
        for (final (method, args) in calls(tester, painter(name))) {
          if (method != #drawPath) continue;
          final bounds = (args[0] as Path).getBounds();
          expect(
            [bounds.left, bounds.top, bounds.right, bounds.bottom].every((v) => v.isFinite),
            isTrue,
            reason: '$name: $bounds',
          );
        }
      }

      await tester.pumpWidget(
        host(
          DshUiChartView(
            chart: chartOf({
              'type': 'chart',
              'kind': 'radar',
              'min': 1e308,
              'categories': ['a', 'b', 'c'],
              'series': [
                {
                  'values': [1, 2, 3],
                },
              ],
            }),
          ),
        ),
      );
      finitePaths('_RadarPainter');
      await tester.pumpWidget(
        host(
          DshUiChartView(
            chart: chartOf({
              'type': 'chart',
              'kind': 'area',
              'stacked': true,
              'categories': ['a', 'b'],
              'series': [
                {
                  'values': [1e308, -1e308],
                },
                {
                  'values': [1, 1],
                },
              ],
            }),
          ),
        ),
      );
      finitePaths('_XYPainter');
      // A range down at the last digits of a double has no ticks, not NaN ones.
      final plot = ok({
        'v': 2,
        'type': 'plot',
        'x': [0, 3e-323],
        'fn': 'x',
      }).nodes.whereType<DshUiPlot>().single;
      await tester.pumpWidget(host(DshUiPlotView(node: plot)));
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });
}
