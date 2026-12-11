// Full-screen dsh-ui pieces (dsh_ui_fullscreen*.dart): which pieces offer it,
// the key's touch target and how it shares a drag with the plot under it,
// opening and closing (close key, system back, reduced motion), a plot
// zoomed, panned and reset with its curves sampled again for the window,
// and a table whose header row and first column stay put.

import 'dart:convert';

import 'package:dsh_app/ui/chat/dsh_ui/dsh_ui.dart';
import 'package:dsh_app/ui/chat/dsh_ui/dsh_ui_fullscreen.dart';
import 'package:dsh_app/ui/chat/dsh_ui/dsh_ui_plot.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/harness.dart';

T only<T extends DshUiNode>(Map<String, Object?> json) {
  final parsed = parseDshUiUncached(jsonEncode(json)) as DshUiParsed;
  return parsed.view.nodes.whereType<T>().single;
}

final parabola = only<DshUiPlot>({
  'v': 2,
  'type': 'plot',
  'data': {'k': 2},
  'x': [-4, 4],
  'fn': [
    'k*x^2',
    {
      'fn': 'x',
      'x': [0, 2],
    },
  ],
});

/// One curve: no key above the plot, so the plot starts right under the
/// expand key's band.
final single = only<DshUiPlot>({
  'v': 2,
  'type': 'plot',
  'x': [-2, 2],
  'fn': 'x^3',
});

DshUiTable table(int columns, int rows) => only<DshUiTable>({
  'type': 'table',
  'columns': [for (var c = 0; c < columns; c++) c == 0 ? '名称' : '列$c'],
  'rows': [
    for (var r = 0; r < rows; r++) [for (var c = 0; c < columns; c++) c == 0 ? '行$r' : '${r * 100 + c}'],
  ],
});

/// The page under test: [child] in a card-like column, or a key that opens [node].
Future<void> pumpPage(WidgetTester tester, Widget child) async {
  usePhoneView(tester);
  await tester.pumpWidget(
    testApp(
      Scaffold(
        body: Padding(padding: const EdgeInsets.fromLTRB(16, 80, 16, 0), child: child),
      ),
    ),
  );
  await tester.pump(const Duration(milliseconds: 600));
}

Future<void> openDirect(WidgetTester tester, DshUiNode node) async {
  await pumpPage(
    tester,
    Builder(
      builder: (context) => TextButton(onPressed: () => dshUiOpenFullscreen(context, node), child: const Text('open')),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

DshUiPlotZoomController zoomOf(WidgetTester tester) =>
    tester.widget<DshUiPlotZoom>(find.byType(DshUiPlotZoom)).controller!;

void main() {
  setUpAll(loadTestFonts);

  test('full screen is offered where it adds something', () {
    expect(dshUiExpands(parabola), isTrue);
    expect(dshUiExpands(table(3, 6)), isFalse);
    expect(dshUiExpands(table(4, 2)), isTrue);
    expect(dshUiExpands(table(2, 7)), isTrue);
    DshUiChart chart(String kind) => only<DshUiChart>({
      'type': 'chart',
      'kind': kind,
      'categories': ['a', 'b', 'c'],
      'series': [
        {
          'values': [1, 2, 3],
        },
      ],
    });
    expect(dshUiExpands(chart('bar')), isTrue);
    expect(dshUiExpands(chart('donut')), isFalse);
  });

  test('a plot reads its curves exactly, past its range, within their own domain', () {
    // k is the card's data when the plot was made.
    expect(parabola.yOf(0, 10), 200);
    expect(parabola.yOf(0, -0.5), 0.5);
    expect(parabola.yOf(1, 1.5), 1.5);
    expect(parabola.yOf(1, 3), isNull);
    expect(parabola.yOf(1, -1), isNull);
  });

  testWidgets('the key is a 44 point target; a drag from it reads the plot, a tap opens it', (tester) async {
    await pumpPage(
      tester,
      DshUiExpandable(
        node: single,
        child: DshUiPlotView(node: single),
      ),
    );
    final key = find.bySemanticsLabel('全屏查看');
    expect(key, findsOneWidget);
    final size = tester.getSize(key);
    expect(size.width, greaterThanOrEqualTo(44));
    expect(size.height, greaterThanOrEqualTo(44));

    // From the part of the key's square that lies over the plot, sideways.
    final start = tester.getRect(key).bottomCenter - const Offset(0, 6);
    final drag = await tester.startGesture(start);
    for (var i = 0; i < 6; i++) {
      await drag.moveBy(const Offset(-10, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(find.textContaining('x = '), findsOneWidget);
    await drag.up();
    await tester.pumpAndSettle();
    expect(find.byType(DshUiPlotZoom), findsNothing);

    await tester.tap(key);
    await tester.pumpAndSettle();
    expect(find.byType(DshUiPlotZoom), findsOneWidget);
  });

  testWidgets('small content gets no key', (tester) async {
    final small = table(3, 4);
    await pumpPage(tester, DshUiExpandable(node: small, child: const SizedBox(height: 100)));
    expect(find.bySemanticsLabel('全屏查看'), findsNothing);
  });

  testWidgets('the page closes with its close key and with system back', (tester) async {
    await openDirect(tester, parabola);
    expect(find.byType(DshUiPlotZoom), findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(find.byType(DshUiPlotZoom), findsNothing);

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(DshUiPlotZoom), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(DshUiPlotZoom), findsNothing);
  });

  testWidgets('with reduced motion the page is there at once', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await pumpPage(
      tester,
      Builder(
        builder: (context) =>
            TextButton(onPressed: () => dshUiOpenFullscreen(context, parabola), child: const Text('open')),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump();
    expect(find.byType(DshUiPlotZoom), findsOneWidget);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('a pinch zooms the plot and its curves are sampled again for the window', (tester) async {
    await openDirect(tester, parabola);
    final zoom = zoomOf(tester);
    final home = zoom.window!;
    expect(zoom.moved, isFalse);

    // Fingers side by side, spreading: x zooms in, y stays.
    final center = tester.getCenter(find.byType(DshUiPlotZoom));
    final a = await tester.startGesture(center - const Offset(40, 0), pointer: 1);
    final b = await tester.startGesture(center + const Offset(40, 0), pointer: 2);
    for (var i = 0; i < 10; i++) {
      await a.moveBy(const Offset(-8, 0));
      await b.moveBy(const Offset(8, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await a.up();
    await b.up();
    await tester.pumpAndSettle();

    final zoomed = zoom.window!;
    expect(zoom.moved, isTrue);
    // The spread before the pinch is claimed does not count.
    expect(zoomed.x1 - zoomed.x0, lessThan((home.x1 - home.x0) * 0.6));
    expect(zoomed.y0, closeTo(home.y0, 1e-9));
    expect(zoomed.y1, closeTo(home.y1, 1e-9));
    // Sampled anew around the window, not over the plot's own range.
    final (from, to) = zoom.sampled!;
    expect(from, lessThanOrEqualTo(zoomed.x0));
    expect(to, greaterThanOrEqualTo(zoomed.x1));
    expect(to - from, closeTo(2 * (zoomed.x1 - zoomed.x0), 1e-9));

    // A one-finger drag pans: content follows the finger.
    await tester.dragFrom(center, const Offset(120, 0));
    await tester.pumpAndSettle();
    final panned = zoom.window!;
    expect(panned.x0, lessThan(zoomed.x0));
    expect(panned.x1 - panned.x0, closeTo(zoomed.x1 - zoomed.x0, 1e-9));
    final (pannedFrom, _) = zoom.sampled!;
    expect(pannedFrom, lessThanOrEqualTo(panned.x0));

    // A tap reads the curves there, exactly.
    await tester.tapAt(center);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('x = '), findsOneWidget);

    // Double-tap: back home.
    await tester.tapAt(center);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(center);
    await tester.pumpAndSettle();
    expect(zoom.moved, isFalse);
    expect(zoom.window, home);
  });

  testWidgets('a table keeps its header row and first column in place while it scrolls', (tester) async {
    await openDirect(tester, table(8, 40));
    double topOf(String text) => tester.getTopLeft(find.text(text).first).dy;
    Iterable<Offset> at(String text) =>
        find.text(text).evaluate().map((e) => (e.renderObject! as RenderBox).localToGlobal(Offset.zero));
    Set<double> tops(String text) => {for (final o in at(text)) o.dy};
    Set<double> lefts(String text) => {for (final o in at(text)) o.dx};

    final headerTop = topOf('列3');
    final firstLeft = tester.getTopLeft(find.text('行1').first).dx;

    await tester.dragFrom(const Offset(250, 500), const Offset(0, -300));
    await tester.pumpAndSettle();
    // The scrolling copy went up; the pinned one did not.
    expect(tops('列3'), contains(headerTop));
    expect(tops('列3').any((t) => t < headerTop), isTrue);

    await tester.dragFrom(const Offset(250, 500), const Offset(-200, 0));
    await tester.pumpAndSettle();
    expect(lefts('行20'), contains(firstLeft));
    expect(lefts('行20').any((l) => l < firstLeft), isTrue);
    expect(tops('列3'), contains(headerTop));
  });
}
