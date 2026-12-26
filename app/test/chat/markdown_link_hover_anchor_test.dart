// SPDX-License-Identifier: MIT
import 'package:dsh_app/ui/chat/render/markdown_body.dart';
import 'package:dsh_app/ui/chat/render/markdown_link_hover.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

const _label = 'A synthetic link with enough room to hover';
const _target = 'notes/synthetic-hover.md#L3';
const _source = '[$_label]($_target)';
const _origin = Offset(100, 120);

Widget _surface({
  Offset origin = _origin,
  Offset paintOffset = Offset.zero,
  double scale = 1,
  double width = 480,
  TextDirection direction = TextDirection.ltr,
}) => MaterialApp(
  theme: buildLightTheme(),
  home: Scaffold(
    body: Directionality(
      textDirection: direction,
      child: Stack(
        children: [
          Positioned(
            left: origin.dx,
            top: origin.dy,
            width: width,
            child: Transform.translate(
              offset: paintOffset,
              child: Transform.scale(
                scale: scale,
                alignment: Alignment.topLeft,
                child: const MarkdownBody(text: _source),
              ),
            ),
          ),
        ],
      ),
    ),
  ),
);

RenderParagraph _paragraph(WidgetTester t) => t
    .renderObjectList<RenderParagraph>(find.byWidgetPredicate((w) => w is RichText))
    .firstWhere((p) => p.text.toPlainText().contains(_label));

List<Rect> _linkRects(WidgetTester t) {
  final paragraph = _paragraph(t);
  final start = paragraph.text.toPlainText().indexOf(_label);
  return [
    for (final box in paragraph.getBoxesForSelection(
      TextSelection(baseOffset: start, extentOffset: start + _label.length),
    ))
      Rect.fromPoints(paragraph.localToGlobal(box.toRect().topLeft), paragraph.localToGlobal(box.toRect().bottomRight)),
  ];
}

Future<TestGesture> _mouse(WidgetTester t, {Offset outside = const Offset(790, 590)}) async {
  final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: outside);
  addTearDown(mouse.removePointer);
  return mouse;
}

Future<void> _show(WidgetTester t, TestGesture mouse, Offset point) async {
  await mouse.moveTo(point);
  await t.pump();
  await t.pump(const Duration(milliseconds: 500));
  await t.pumpAndSettle();
}

Rect _tip(WidgetTester t) {
  expect(find.text(_target), findsOneWidget);
  return t.getRect(find.text(_target));
}

void _atPointer(WidgetTester t, Offset point, {double scale = 1}) {
  final rect = _tip(t);
  expect(rect.center.dx, closeTo(point.dx, 1));
  // The original layout positions the bubble 16dp below the pointer,
  // and its text is inside another 6dp of padding.
  expect(rect.top, closeTo(point.dy + 22 * scale, 1));
}

void _samePosition(Rect before, Rect after) {
  expect(after.left, closeTo(before.left, 0.5));
  expect(after.top, closeTo(before.top, 0.5));
}

void _stillOverLink(WidgetTester t, Offset point) {
  expect(_linkRects(t).any((rect) => rect.contains(point)), isTrue);
}

void main() {
  testWidgets('visible link destination stays next to a stationary pointer through source layout translation', (t) async {
    await t.pumpWidget(_surface());
    await t.pumpAndSettle();
    final mouse = await _mouse(t);
    final point = _linkRects(t).first.center;
    await _show(t, mouse, point);
    _atPointer(t, point);
    final before = _tip(t);

    await t.pumpWidget(_surface(origin: _origin + const Offset(28, 4)));
    _stillOverLink(t, point);
    // Assert on the first translated frame, not just after a later correction.
    _samePosition(before, _tip(t));
    await t.pumpAndSettle();
    _samePosition(before, _tip(t));
    expect(t.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('pending destination uses current pointer geometry after translation before the delay ends', (t) async {
    await t.pumpWidget(_surface());
    await t.pumpAndSettle();
    final mouse = await _mouse(t);
    final point = _linkRects(t).first.center;
    await mouse.moveTo(point);
    await t.pump(const Duration(milliseconds: 200));
    expect(find.text(_target), findsNothing);
    await t.pumpWidget(_surface(origin: _origin + const Offset(25, 4)));
    _stillOverLink(t, point);
    await t.pump(const Duration(milliseconds: 250));
    await t.pumpAndSettle();
    _atPointer(t, point);
  });

  testWidgets('moving within the same link keeps the delay and tracks the latest pointer', (t) async {
    await t.pumpWidget(_surface());
    await t.pumpAndSettle();
    final mouse = await _mouse(t);
    final line = _linkRects(t).first;
    final a = line.center - const Offset(35, 0);
    final b = line.center;
    final c = line.center + const Offset(35, 0);
    for (final point in [a, b, c]) {
      expect(line.contains(point), isTrue);
    }
    await mouse.moveTo(a);
    await t.pump(const Duration(milliseconds: 250));
    await mouse.moveTo(b);
    await t.pump(const Duration(milliseconds: 200));
    await t.pumpAndSettle();
    // The existing theme's 400ms delay must not restart for the same URL.
    _atPointer(t, b);

    await mouse.moveTo(c);
    await t.pumpAndSettle();
    _atPointer(t, c);
    await mouse.moveTo(const Offset(790, 590));
    await t.pumpAndSettle();
    expect(find.text(_target), findsNothing);
  });

  testWidgets('source paint translation and scaling do not pull the tooltip away from the global pointer', (t) async {
    await t.pumpWidget(_surface());
    await t.pumpAndSettle();
    final mouse = await _mouse(t);
    final point = _linkRects(t).first.center;
    await _show(t, mouse, point);
    final before = _tip(t);
    await t.pumpWidget(_surface(paintOffset: const Offset(12, 2), scale: 1.04));
    _stillOverLink(t, point);
    _samePosition(before, _tip(t));
    await t.pumpAndSettle();
    _atPointer(t, point);
  });

  testWidgets('a constrained, transformed nearest overlay uses its own coordinates even when it moves', (t) async {
    final entry = OverlayEntry(
      builder: (_) => const Positioned(left: 65, top: 65, width: 375, child: MarkdownBody(text: _source)),
    );
    Widget app(Offset origin) => MaterialApp(
      theme: buildLightTheme(),
      home: Scaffold(
        body: Stack(
          children: [
            Positioned(
              left: origin.dx,
              top: origin.dy,
              child: Transform.scale(
                scale: 0.8,
                alignment: Alignment.topLeft,
                child: SizedBox(width: 500, height: 370, child: Overlay(initialEntries: [entry])),
              ),
            ),
          ],
        ),
      ),
    );
    await t.pumpWidget(app(const Offset(100, 80)));
    await t.pumpAndSettle();
    final mouse = await _mouse(t);
    final point = _linkRects(t).first.center;
    await _show(t, mouse, point);
    _atPointer(t, point, scale: 0.8);
    final before = _tip(t);

    await t.pumpWidget(app(const Offset(120, 84)));
    _stillOverLink(t, point);
    // A target overlay's own paint transform is observed after its frame.
    await t.pumpAndSettle();
    _samePosition(before, _tip(t));
    _atPointer(t, point, scale: 0.8);
    expect(t.binding.hasScheduledFrame, isFalse);
    entry.remove();
    await t.pumpWidget(const SizedBox());
    entry.dispose();
  });

  testWidgets('RTL narrow viewport retains clamping while the valid link moves', (t) async {
    await t.binding.setSurfaceSize(const Size(360, 600));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(_surface(origin: const Offset(180, 110), width: 170, direction: TextDirection.rtl));
    await t.pumpAndSettle();
    final mouse = await _mouse(t, outside: const Offset(350, 590));
    final point = _linkRects(t).first.center;
    await _show(t, mouse, point);
    final before = _tip(t);
    expect(before.left, greaterThanOrEqualTo(0));
    expect(before.right, lessThanOrEqualTo(360));
    expect(before.top, greaterThanOrEqualTo(0));
    expect(before.bottom, lessThanOrEqualTo(600));

    await t.pumpWidget(_surface(origin: const Offset(174, 112), width: 170, direction: TextDirection.rtl));
    _stillOverLink(t, point);
    _samePosition(before, _tip(t));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });

  testWidgets('one owner keeps the current URL across replacement render boxes and dismisses a changed URL', (t) async {
    final revision = ValueNotifier(0);
    addTearDown(revision.dispose);
    await t.pumpWidget(
      MaterialApp(
        theme: buildLightTheme(),
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.only(left: 100, top: 110),
            child: SizedBox(
              width: 480,
              child: MarkdownLinkHover(
                source: 'unchanged outer owner',
                child: ValueListenableBuilder<int>(
                  valueListenable: revision,
                  builder: (_, value, _) => MarkdownBody(
                    key: ValueKey(value),
                    text: value < 2 ? _source : '[$_label](notes/another-synthetic.md)',
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    final mouse = await _mouse(t);
    final point = _linkRects(t).first.center;
    await _show(t, mouse, point);
    final before = _tip(t);
    final oldParagraph = _paragraph(t);
    revision.value = 1;
    await t.pumpAndSettle();
    expect(_paragraph(t), isNot(same(oldParagraph)));
    _stillOverLink(t, point);
    _samePosition(before, _tip(t));
    revision.value = 2;
    await t.pumpAndSettle();
    expect(find.text(_target), findsNothing);
    expect(t.takeException(), isNull);
  });
}
