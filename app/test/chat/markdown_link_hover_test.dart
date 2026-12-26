// SPDX-License-Identifier: MIT
import 'package:dsh_app/ui/chat/render/markdown_body.dart';
import 'package:dsh_app/ui/chat/render/markdown_image.dart';
import 'package:dsh_app/ui/chat/render/markdown_link_hover.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _app(String text, {double width = 390}) => MaterialApp(
  theme: buildLightTheme(),
  home: Scaffold(
    body: Align(
      alignment: Alignment.topLeft,
      child: SizedBox(
        width: width,
        child: MarkdownBody(text: text),
      ),
    ),
  ),
);

(RenderParagraph, List<Rect>) _range(WidgetTester tester, String text) {
  final paragraph = tester
      .renderObjectList<RenderParagraph>(find.byWidgetPredicate((w) => w is RichText))
      .firstWhere((p) => p.text.toPlainText().contains(text));
  final start = paragraph.text.toPlainText().indexOf(text);
  final rects = paragraph.getBoxesForSelection(TextSelection(baseOffset: start, extentOffset: start + text.length));
  return (paragraph, [for (final box in rects) box.toRect().shift(paragraph.localToGlobal(Offset.zero))]);
}

Future<void> _hover(WidgetTester t, TestGesture mouse, Offset where) async {
  await mouse.moveTo(where);
  await t.pump();
  await t.pump(const Duration(seconds: 1));
  await t.pump();
}

const file = r'd:\demo\docs\report\doc-a.md';
const url = 'https://example.test/a?mode=view#p2';

void main() {
  testWidgets('hover shows the file or URL actually under the mouse; leaving clears it', (t) async {
    await t.pumpWidget(_app('[Document](/d:/demo/docs/report/doc-a.md) · [Website](' + url + ')'));
    await t.pumpAndSettle();
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(700, 500));
    addTearDown(mouse.removePointer);
    await _hover(t, mouse, _range(t, 'Document').$2.first.center);
    expect(find.text(file), findsOneWidget);
    await _hover(t, mouse, _range(t, 'Website').$2.first.center);
    expect(find.text(file), findsNothing);
    expect(find.text(url), findsOneWidget);
    await _hover(t, mouse, const Offset(700, 500));
    expect(find.text(url), findsNothing);
  });

  testWidgets('a wrapped styled label stays selectable and each line shares one target', (t) async {
    const label = 'an example with several words wrapping across lines';
    const original = 'notes/outline.md#L9';
    await t.pumpWidget(_app('[**$label**]($original)', width: 145));
    await t.pumpAndSettle();
    final (paragraph, rects) = _range(t, label);
    expect(rects.length, greaterThan(1));
    expect(paragraph.registrar, isNotNull);
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(700, 500));
    addTearDown(mouse.removePointer);
    for (final line in [rects.first, rects.last]) {
      await _hover(t, mouse, line.center);
      expect(find.text(original), findsOneWidget);
    }
    await _hover(t, mouse, const Offset(700, 500));
    expect(find.text(original), findsNothing);
    // Drag across the physical line break, not just a selectable-looking widget.
    await mouse.down(Offset(rects.first.left + 1, rects.first.center.dy));
    await mouse.moveTo(rects.first.center);
    await t.pump();
    await mouse.moveTo(Offset(rects.last.right - 1, rects.last.center.dy));
    await t.pump();
    await mouse.up();
    await t.pump();
    expect(
      _range(t, label).$1.selections.any((s) => (s.extentOffset - s.baseOffset).abs() > label.length ~/ 2),
      isTrue,
    );
  });

  testWidgets('replacing a hovered reply removes its stale path; removing a pending link leaves no popup', (t) async {
    await t.pumpWidget(_app('[one](/first/only.md)'));
    await t.pumpAndSettle();
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(700, 500));
    addTearDown(mouse.removePointer);
    await _hover(t, mouse, _range(t, 'one').$2.first.center);
    expect(find.text('/first/only.md'), findsOneWidget);
    await t.pumpWidget(_app('[one](/first/only.md) and additional text'));
    await t.pumpAndSettle();
    expect(find.text('/first/only.md'), findsOneWidget);
    await t.pumpWidget(_app('plain replacement'));
    await t.pumpAndSettle();
    expect(find.text('/first/only.md'), findsNothing);
    await t.pumpWidget(_app('[other](/pending.md)'));
    await mouse.moveTo(const Offset(700, 500));
    await mouse.moveTo(_range(t, 'other').$2.first.center);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 1));
    expect(find.text('/pending.md'), findsNothing);
    expect(t.takeException(), isNull);
  });

  for (final pending in [false, true]) {
    testWidgets('stationary pointer is revalidated after width reflow (pending=$pending)', (t) async {
      const source = 'A fairly long prefix before the [Link](/relayout.md).\n\nAdditional content\n\nMore content';
      await t.pumpWidget(_app(source, width: 185));
      await t.pumpAndSettle();
      final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(700, 500));
      addTearDown(mouse.removePointer);
      final point = _range(t, 'Link').$2.first.center;
      await mouse.moveTo(point);
      await t.pump();
      if (!pending) {
        await t.pump(const Duration(seconds: 1));
        await t.pump();
        expect(find.text('/relayout.md'), findsOneWidget);
      }
      await t.pumpWidget(_app(source, width: 390));
      await t.pump();
      expect(_range(t, 'Link').$2.every((rect) => !rect.contains(point)), isTrue);
      await t.pump(const Duration(seconds: 1));
      await t.pump();
      expect(find.text('/relayout.md'), findsNothing);
    });
  }

  testWidgets('stationary pointer keeps a valid destination on benign layout and drops a removed nested link', (
    t,
  ) async {
    final text = ValueNotifier('[Inner](/child-link.md)');
    addTearDown(text.dispose);
    await t.pumpWidget(
      MaterialApp(
        theme: buildLightTheme(),
        home: Scaffold(
          body: MarkdownLinkHover(
            source: 'unchanged outer source',
            child: ValueListenableBuilder(
              valueListenable: text,
              builder: (context, value, child) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  MarkdownBody(text: value),
                  const SizedBox(height: 120),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(700, 500));
    addTearDown(mouse.removePointer);
    await _hover(t, mouse, _range(t, 'Inner').$2.first.center);
    expect(find.text('/child-link.md'), findsOneWidget);
    text.value = '[Inner](/child-link.md) and some more';
    await t.pumpAndSettle();
    expect(find.text('/child-link.md'), findsOneWidget);
    text.value = 'Plain text';
    await t.pumpAndSettle();
    expect(find.text('/child-link.md'), findsNothing);
  });

  testWidgets('scrolling cannot strand a tooltip above a different line', (t) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await t.pumpWidget(
      MaterialApp(
        theme: buildLightTheme(),
        home: Scaffold(
          body: ListView(
            controller: scroll,
            children: const [
              MarkdownBody(text: '[Scroll link](/visible.md)'),
              SizedBox(height: 1200),
            ],
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(700, 500));
    addTearDown(mouse.removePointer);
    await _hover(t, mouse, _range(t, 'Scroll link').$2.first.center);
    expect(find.text('/visible.md'), findsOneWidget);
    scroll.jumpTo(80);
    await t.pumpAndSettle();
    expect(find.text('/visible.md'), findsNothing);
  });

  testWidgets('a markdown text view inside a native card has exactly one hover owner', (t) async {
    const fence = '```';
    await t.pumpWidget(_app('${fence}dsh-ui\n{"type":"text","text":"[Inner link](child.md)"}\n$fence'));
    await t.pumpAndSettle();
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(700, 500));
    addTearDown(mouse.removePointer);
    await _hover(t, mouse, _range(t, 'Inner link').$2.first.center);
    expect(find.text('child.md'), findsOneWidget);
  });

  testWidgets('a local absolute file URI decodes its own path but relative links do not disclose the session cwd', (
    t,
  ) async {
    await t.pumpWidget(
      MaterialApp(
        theme: buildLightTheme(),
        home: const Scaffold(
          body: MarkdownImageScope(
            sessionId: 'synthetic-session',
            baseDir: '/private-fixture-only',
            child: MarkdownBody(text: '[Absolute](file:///D:/my%20folder/report.md#L7) [Relative](./doc.md#L3)'),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(700, 500));
    addTearDown(mouse.removePointer);
    await _hover(t, mouse, _range(t, 'Absolute').$2.first.center);
    expect(find.text(r'D:\my folder\report.md#L7'), findsOneWidget);
    await _hover(t, mouse, _range(t, 'Relative').$2.first.center);
    expect(find.text('./doc.md#L3'), findsOneWidget);
    expect(find.textContaining('/private-fixture-only'), findsNothing);
  });

  testWidgets('a long path fits the narrow desktop pane without replacing its selectable label', (t) async {
    final target = '/docs/${List.filled(17, 'release-notes/').join()}read-me.md';
    await t.binding.setSurfaceSize(const Size(360, 600));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(
      MaterialApp(
        theme: buildLightTheme(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(2)),
          child: child!,
        ),
        home: Scaffold(body: MarkdownBody(text: '[Release notes]($target)')),
      ),
    );
    await t.pumpAndSettle();
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(350, 550));
    addTearDown(mouse.removePointer);
    await _hover(t, mouse, _range(t, 'Release notes').$2.first.center);
    expect(find.text(target), findsOneWidget);
    final tooltip = _range(t, target).$2;
    expect(tooltip.every((rect) => rect.left >= 0 && rect.right <= 360 && rect.top >= 0 && rect.bottom <= 600), isTrue);
    expect(_range(t, 'Release notes').$1.registrar, isNotNull);
  });

  testWidgets('touch, inline code and paragraph whitespace never show a destination', (t) async {
    const raw = '[fake](https://example.invalid/)';
    await t.pumpWidget(_app('`$raw`\n\n[Link](notes.md)'));
    await t.pumpAndSettle();
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(700, 500));
    addTearDown(mouse.removePointer);
    await _hover(t, mouse, _range(t, raw).$2.first.center);
    expect(find.text('https://example.invalid/'), findsNothing);
    final (_, rects) = _range(t, 'Link');
    await _hover(t, mouse, Offset(325, rects.first.center.dy));
    expect(find.text('notes.md'), findsNothing);
    final finger = await t.startGesture(rects.first.center);
    await t.pump(const Duration(milliseconds: 1000));
    expect(find.text('notes.md'), findsNothing);
    await finger.cancel();
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });
}
