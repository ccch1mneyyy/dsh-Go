// ```dsh-app mini apps: routing from Markdown, the streaming card, the
// fallbacks (interrupted, too large, no WebView), the sandboxed document and
// navigation policy, console signals, the live-app budget, and a running card
// on a fake WebView (reveal, height, errors and "ask AI to fix").

// The platform interface is what webview_flutter itself builds on; the app
// only depends on webview_flutter.
// ignore_for_file: depend_on_referenced_packages

import 'package:dsh_app/ui/chat/dsh_ui/dsh_ui_app_block.dart';
import 'package:dsh_app/ui/chat/dsh_ui/dsh_ui_app_budget.dart';
import 'package:dsh_app/ui/chat/dsh_ui/dsh_ui_app_document.dart';
import 'package:dsh_app/ui/chat/dsh_ui/dsh_ui_app_frame.dart';
import 'package:dsh_app/ui/chat/dsh_ui/dsh_ui_app_page.dart';
import 'package:dsh_app/ui/chat/dsh_ui/dsh_ui_app_session.dart';
import 'package:dsh_app/ui/chat/dsh_ui/dsh_ui_reply.dart';
import 'package:dsh_app/ui/chat/dsh_ui/dsh_ui_scope.dart';
import 'package:dsh_app/ui/chat/render/code_block.dart';
import 'package:dsh_app/ui/chat/render/markdown_body.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import '../../plugins/islands/support/fakes.dart';
import '../support/harness.dart';

const snake = '''<!doctype html>
<html lang="zh"><head><title>贪吃蛇</title>
<style>canvas{display:block;margin:0 auto}</style></head>
<body><h1>不是标题</h1><canvas id="c" width="300" height="300"></canvas>
<script>const c = document.getElementById("c");</script></body></html>''';

/// A WebView platform whose controllers take HTML and report console lines.
class AppWebPlatform extends FakeWebViewPlatform {
  final apps = <AppWebController>[];

  @override
  PlatformWebViewController createPlatformWebViewController(PlatformWebViewControllerCreationParams params) {
    final controller = AppWebController(params);
    apps.add(controller);
    controllers.add(controller);
    return controller;
  }
}

class AppWebController extends FakeWebViewController {
  AppWebController(super.params);

  final html = <String>[];
  String? baseUrl;
  void Function(JavaScriptConsoleMessage message)? console;

  @override
  Future<void> loadHtmlString(String html, {String? baseUrl}) async {
    this.html.add(html);
    this.baseUrl = baseUrl;
  }

  @override
  Future<void> setOnConsoleMessage(void Function(JavaScriptConsoleMessage consoleMessage) onConsoleMessage) async =>
      console = onConsoleMessage;

  @override
  Future<void> enableZoom(bool enabled) async {}

  @override
  Future<void> setOverScrollMode(WebViewOverScrollMode mode) async {}

  String get nonce => RegExp('⁣dshapp:([a-z0-9]+):').firstMatch(html.last)!.group(1)!;

  /// The reporter in the page says [kind] [value].
  void say(String kind, Object value) =>
      console!(JavaScriptConsoleMessage(level: JavaScriptLogLevel.debug, message: '⁣dshapp:$nonce:$kind:$value'));

  void error(String message) => console!(JavaScriptConsoleMessage(level: JavaScriptLogLevel.error, message: message));
}

Widget page(Widget child, {Brightness brightness = Brightness.light}) => testApp(
  Scaffold(
    body: SingleChildScrollView(padding: const EdgeInsets.fromLTRB(16, 56, 16, 40), child: child),
  ),
  brightness: brightness,
);

/// A frame to start what changed, then time for it to finish.
Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Widget scoped(Widget child, {List<String>? sent, DshUiState state = DshUiState.live}) => DshUiScope(
  sessionId: 's1',
  messageId: 'a1',
  state: state,
  onAskResend: (text) async {
    sent?.add(text);
    return true;
  },
  child: child,
);

void main() {
  setUpAll(loadTestFonts);
  tearDown(() => debugDshAppWebView = null);

  group('source', () {
    test('title: <title>, else the first heading outside scripts, as plain text', () {
      expect(dshAppTitle(snake), '贪吃蛇');
      expect(dshAppTitle('<script>x.innerHTML="<h1>no</h1>"</script><h2>Tip &amp; <b>split</b></h2>'), 'Tip & split');
      expect(dshAppTitle('<div>nothing</div>'), isNull);
      // Streaming: a title not closed yet is no title.
      expect(dshAppTitle('<!doctype html><title>贪吃'), isNull);
      expect(dshAppTitle('<title>${'长' * 80}</title>')!.length, 48);
    });

    test('lines and size cap', () {
      expect(dshAppLines(''), 0);
      expect(dshAppLines('a\nb\nc\n'), 3);
      final limit = DshAppLimits.maxBytes;
      expect(dshAppTooLarge('a' * limit), isFalse);
      expect(dshAppTooLarge('a' * (limit + 1)), isTrue);
      // UTF-8 bytes, not characters.
      expect(dshAppTooLarge('汉' * (limit ~/ 3 + 1)), isTrue);
      expect(dshAppKilobytes('a' * (130 * 1024)), 130);
    });

    test('the document: policy and reporter before anything the app wrote', () {
      const look = DshAppLook(dark: true, vars: {'--dsh-accent': '#123456'});
      final doc = dshAppDocument(snake, look: look, nonce: 'n0nce');
      expect(doc, startsWith('<!doctype html><meta charset="utf-8">'));
      final policy = doc.indexOf('Content-Security-Policy');
      expect(policy, greaterThan(0));
      expect(policy, lessThan(doc.indexOf('<html lang="zh">')));
      expect(doc.indexOf('⁣dshapp:n0nce:'), lessThan(doc.indexOf('<script>const c')));
      expect(doc, contains('color-scheme:dark'));
      expect(doc, contains('--dsh-accent:#123456;'));
      expect(doc, contains('name="viewport"'));
      expect('<!doctype html>'.allMatches(doc.toLowerCase()), hasLength(1));
      // Plain http (the on-device engine, SSH forwards) is out; forms post nowhere.
      expect(dshAppContentPolicy, isNot(contains('http:')));
      expect(dshAppContentPolicy, contains("form-action 'none'"));
      // A fragment gets a doctype; an app's own viewport is kept as the only one.
      final fragment = dshAppDocument(
        '<meta name="viewport" content="width=device-width"><p>hi</p>',
        look: look,
        nonce: 'x',
      );
      expect(fragment, startsWith('<!doctype html>'));
      expect('name="viewport"'.allMatches(fragment), hasLength(1));
    });

    test('console signals: only this load counts', () {
      expect(dshAppSignal('hello', 'abc'), isNull);
      expect((dshAppSignal('⁣dshapp:abc:h:312', 'abc')! as DshAppHeight).height, 312);
      expect(dshAppSignal('⁣dshapp:abc:p:1', 'abc'), isA<DshAppPainted>());
      expect((dshAppSignal('⁣dshapp:abc:e:boom (line 3)', 'abc')! as DshAppError).message, 'boom (line 3)');
      expect(dshAppSignal('⁣dshapp:old:p:1', 'abc'), isA<DshAppStale>());
      expect(dshAppSignal('⁣dshapp:abc:h:NaN', 'abc'), isA<DshAppStale>());
      expect(dshAppIgnoredConsole('Failed to load resource: net::ERR_NAME_NOT_RESOLVED'), isTrue);
    });

    test('navigation: the app stays put, the web opens outside, the rest is blocked', () {
      final origin = dshAppOrigin(snake);
      expect(origin.host, endsWith('.app.dsh-go.invalid'));
      expect(dshAppOrigin(snake), origin);
      expect(dshAppOrigin('$snake '), isNot(origin));
      String at(String path) => origin.replace(path: path).toString();
      expect(dshAppNavigation(origin, origin.toString()), DshAppNavigation.stay);
      expect(dshAppNavigation(origin, '$origin#top'), DshAppNavigation.stay);
      expect(dshAppNavigation(origin, 'about:blank'), DshAppNavigation.stay);
      expect(dshAppNavigation(origin, at('/page2.html')), DshAppNavigation.block);
      expect(dshAppNavigation(origin, 'https://example.com/a'), DshAppNavigation.external);
      expect(dshAppNavigation(origin, 'http://example.com/a'), DshAppNavigation.external);
      expect(dshAppNavigation(origin, 'https://user:pw@example.com/'), DshAppNavigation.block);
      expect(dshAppNavigation(origin, 'intent://scan#Intent;scheme=zxing;end'), DshAppNavigation.block);
      expect(dshAppNavigation(origin, 'javascript:alert(1)'), DshAppNavigation.block);
      expect(dshAppNavigation(origin, 'file:///data/data/x'), DshAppNavigation.block);
      expect(dshAppNavigation(origin, 'weixin://dl/scan'), DshAppNavigation.block);
      expect(dshAppNavigation(origin, 'https://example.com/', isMainFrame: false), DshAppNavigation.stay);
    });
  });

  group('budget', () {
    DshAppSlot slot(int id, {bool visible = false, bool pinned = false, required int used}) =>
        DshAppSlot(id: id, visible: visible, pinned: pinned, used: used);

    test('evictions: off screen first, then least recently used; on screen only for a tap; pinned never', () {
      expect(dshAppEvictions([slot(1, used: 1)], 2, user: false), isEmpty);
      final live = [slot(1, visible: true, used: 1), slot(2, used: 3)];
      expect(dshAppEvictions(live, 2, user: false), [2]);
      final onScreen = [slot(1, visible: true, used: 5), slot(2, visible: true, used: 2)];
      expect(dshAppEvictions(onScreen, 2, user: false), isNull);
      expect(dshAppEvictions(onScreen, 2, user: true), [2]);
      expect(dshAppEvictions([slot(1, pinned: true, used: 1), slot(2, visible: true, used: 2)], 2, user: true), [2]);
      expect(dshAppEvictions([slot(1, pinned: true, used: 1)], 1, user: true), isNull);
    });

    test('tickets: closes the one that ranks lowest, frees on release, tells the waiting', () async {
      final budget = DshAppBudget();
      final evicted = <String>[];
      var told = 0;
      budget.addListener(() => told++);
      final a = budget.request(onEvict: () => evicted.add('a'))!..visible = false;
      final b = budget.request(onEvict: () => evicted.add('b'))!;
      expect(budget.request(onEvict: () {}, evict: false), isNull);
      final c = budget.request(onEvict: () => evicted.add('c'))!;
      expect(evicted, ['a']);
      expect(a.released, isTrue);
      expect(budget.liveCount, 2);
      b.pinned = true;
      // On screen and the person asked: c goes, the pinned one stays.
      budget.request(onEvict: () {}, user: true);
      expect(evicted, ['a', 'c']);
      b.release();
      await Future<void>.delayed(Duration.zero);
      expect(told, 1);
      expect(c.released, isTrue);
    });
  });

  group('cards', () {
    testWidgets('Markdown: dsh-app runs as an app, html stays code', (tester) async {
      debugDshAppWebView = false;
      await tester.pumpWidget(
        page(const MarkdownBody(text: '前言\n\n```dsh-app\n<title>计时器</title>\n<p>hi</p>\n```\n', selectable: false)),
      );
      await tester.pump();
      expect(find.byType(DshUiAppBlock), findsOneWidget);
      expect(find.text('这台设备不能运行小应用，下面是它的源码'), findsOneWidget);
      await tester.pumpWidget(page(const MarkdownBody(text: '```html\n<p>hi</p>\n```\n', selectable: false)));
      await tester.pump();
      expect(find.byType(DshUiAppBlock), findsNothing);
      expect(find.byType(CodeBlock), findsOneWidget);
    });

    testWidgets('streaming: the name, lines written, a skeleton, no code', (tester) async {
      await tester.pumpWidget(
        page(
          const DshUiAppBlock(source: '<!doctype html>\n<title>贪吃蛇</title>\n<style>', streaming: true, closed: false),
        ),
      );
      await tester.pump();
      expect(find.text('贪吃蛇'), findsOneWidget);
      expect(find.textContaining('正在编写'), findsOneWidget);
      expect(find.textContaining('3 行'), findsOneWidget);
      expect(find.byType(DshAppGhost), findsOneWidget);
      expect(find.byType(CodeBlock), findsNothing);
      // No title yet: the generic name.
      await tester.pumpWidget(page(const DshUiAppBlock(source: '<div', streaming: true, closed: false)));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('小应用'), findsOneWidget);
    });

    testWidgets('interrupted, too large, no WebView: a note and the source', (tester) async {
      await tester.pumpWidget(page(const DshUiAppBlock(source: '<title>半截</title><div', closed: false)));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('小应用没有写完'), findsOneWidget);
      expect(find.byType(CodeBlock), findsOneWidget);

      debugDshAppWebView = true;
      final big = '<title>大</title>${'a' * (130 * 1024)}';
      await tester.pumpWidget(page(DshUiAppBlock(source: big)));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('小应用有 131 KB，超过上限 128 KB，没有运行'), findsOneWidget);
      expect(find.byType(CodeBlock), findsNothing);
      expect(find.text('源码'), findsOneWidget);

      debugDshAppWebView = false;
      await tester.pumpWidget(page(const DshUiAppBlock(source: snake)));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('这台设备不能运行小应用，下面是它的源码'), findsOneWidget);
      expect(find.byType(CodeBlock), findsOneWidget);
    });

    group('running', () {
      late AppWebPlatform web;

      setUp(() {
        debugDshAppWebView = true;
        web = AppWebPlatform();
        WebViewPlatform.instance = web;
        DshAppBudget.instance = DshAppBudget();
      });

      testWidgets('loads the sandboxed document, reveals on paint, takes the content height', (tester) async {
        usePhoneView(tester);
        await tester.pumpWidget(page(const DshUiAppBlock(source: snake)));
        await tester.pump();
        await tester.pump();
        final app = web.apps.single;
        expect(app.html.single, contains('Content-Security-Policy'));
        expect(app.html.single, contains('<canvas id="c"'));
        expect(app.baseUrl, dshAppOrigin(snake).toString());
        expect(find.byType(DshAppGhost), findsOneWidget);
        expect(tester.getSize(find.byKey(fakeWebViewKey)).height, DshAppLimits.maxHeight);

        app
          ..say('h', 312)
          ..say('p', 1);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.byType(DshAppGhost), findsNothing);
        expect(tester.getSize(find.byKey(fakeWebViewKey)).height, 312);

        // Taller than the card allows: clamped (the page scrolls inside).
        app.say('h', 2000);
        await tester.pump(const Duration(milliseconds: 200));
        await tester.pump(const Duration(milliseconds: 400));
        expect(tester.getSize(find.byKey(fakeWebViewKey)).height, DshAppLimits.maxHeight);

        // A line of an earlier document is ignored.
        app.console!(const JavaScriptConsoleMessage(level: JavaScriptLogLevel.debug, message: '⁣dshapp:old:h:200'));
        await tester.pump(const Duration(milliseconds: 400));
        expect(tester.getSize(find.byKey(fakeWebViewKey)).height, DshAppLimits.maxHeight);
      });

      testWidgets('errors: a quiet pill, the list, and ask AI to fix', (tester) async {
        usePhoneView(tester);
        final sent = <String>[];
        await tester.pumpWidget(page(scoped(const DshUiAppBlock(source: snake), sent: sent)));
        await tester.pump();
        await tester.pump();
        final app = web.apps.single;
        app
          ..say('p', 1)
          ..error('Failed to load resource: net::ERR_NAME_NOT_RESOLVED')
          ..error('Uncaught ReferenceError: score is not defined')
          ..say('e', 'Failed to load script https://cdn.example.com/x.js');
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.text('2 个错误'), findsOneWidget);
        expect(find.text('让 AI 修复'), findsNothing);

        await tester.tap(find.text('2 个错误'));
        await settle(tester);
        expect(find.textContaining('score is not defined'), findsOneWidget);
        await tester.tap(find.text('让 AI 修复'));
        await settle(tester);
        expect(sent, hasLength(1));
        expect(sent.single, contains('贪吃蛇'));
        expect(sent.single, contains('- Uncaught ReferenceError: score is not defined'));
        expect(sent.single, contains('cdn.example.com'));
        expect(find.text('让 AI 修复'), findsNothing);

        // A reload starts clean.
        await tester.tap(find.byTooltip('重新运行'));
        await settle(tester);
        expect(app.html, hasLength(2));
        expect(find.text('2 个错误'), findsNothing);
      });

      testWidgets('no fix while the reply can’t be answered', (tester) async {
        usePhoneView(tester);
        await tester.pumpWidget(page(scoped(const DshUiAppBlock(source: snake), state: DshUiState.running)));
        await tester.pump();
        await tester.pump();
        web.apps.single
          ..say('p', 1)
          ..say('e', 'boom');
        await tester.pump(const Duration(milliseconds: 400));
        await tester.tap(find.text('1 个错误'));
        await settle(tester);
        expect(find.text('boom'), findsOneWidget);
        expect(find.text('让 AI 修复'), findsNothing);
      });

      testWidgets('links: the app stays, the web asks first, other schemes go nowhere', (tester) async {
        usePhoneView(tester);
        await tester.pumpWidget(page(const DshUiAppBlock(source: snake)));
        await tester.pump();
        await tester.pump();
        final app = web.apps.single..say('p', 1);
        await tester.pump(const Duration(milliseconds: 400));
        final origin = dshAppOrigin(snake);
        expect(await app.navigate('$origin#top'), NavigationDecision.navigate);
        expect(await app.navigate('intent://x#Intent;end'), NavigationDecision.prevent);
        await tester.pump();
        expect(find.byType(AlertDialog), findsNothing);
        expect(await app.navigate('https://example.com/docs'), NavigationDecision.prevent);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.text('在浏览器打开 example.com？'), findsOneWidget);
        await tester.tap(find.text('取消'));
        await settle(tester);
        expect(find.byType(AlertDialog), findsNothing);
      });

      testWidgets('full screen takes the same WebView and gives it back', (tester) async {
        usePhoneView(tester);
        await tester.pumpWidget(page(const DshUiAppBlock(source: snake)));
        await tester.pump();
        await tester.pump();
        web.apps.single.say('p', 1);
        await settle(tester);
        await tester.tap(find.byTooltip('全屏'));
        await settle(tester);
        await settle(tester);
        expect(find.byType(DshAppPage), findsOneWidget);
        expect(web.apps, hasLength(1));
        expect(find.byKey(fakeWebViewKey), findsOneWidget);
        expect(find.text('正在全屏运行', skipOffstage: false), findsOneWidget);

        await tester.tap(find.byTooltip('关闭'));
        await settle(tester);
        await settle(tester);
        expect(find.byType(DshAppPage), findsNothing);
        expect(find.text('正在全屏运行'), findsNothing);
        expect(find.byKey(fakeWebViewKey), findsOneWidget);
        expect(web.apps, hasLength(1));
      });

      testWidgets('a theme change restyles the page in place', (tester) async {
        usePhoneView(tester);
        await tester.pumpWidget(page(const DshUiAppBlock(source: snake)));
        await tester.pump();
        await tester.pump();
        final app = web.apps.single..say('p', 1);
        await settle(tester);
        expect(app.html.single, contains('color-scheme:light'));
        await tester.pumpWidget(page(const DshUiAppBlock(source: snake), brightness: Brightness.dark));
        await settle(tester);
        await settle(tester);
        expect(app.html, hasLength(1));
        expect(app.scripts.last, contains('color-scheme:dark'));
      });

      testWidgets('at most two run; the third waits for a tap and takes the oldest place', (tester) async {
        usePhoneView(tester);
        String app(int i) => '<title>应用 $i</title><p>$i</p>';
        await tester.pumpWidget(
          page(
            Column(
              children: [
                for (var i = 1; i <= 3; i++) ...[const SizedBox(height: 8), DshUiAppBlock(source: app(i))],
              ],
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(web.apps, hasLength(2));
        expect(find.text('点按运行'), findsOneWidget);

        await tester.tap(find.text('点按运行'));
        await settle(tester);
        expect(web.apps, hasLength(3));
        expect(web.apps[2].html.single, contains('<p>3</p>'));
        // The first (least recently started) made room.
        expect(find.text('点按运行'), findsOneWidget);
        expect(DshAppBudget.instance.liveCount, 2);
      });
    });
  });
}
