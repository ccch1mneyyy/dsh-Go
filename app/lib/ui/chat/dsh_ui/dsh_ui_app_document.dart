// The pure side of ```dsh-app mini apps: what the fence's HTML is called,
// how big it may be, the document the WebView loads (a prelude in front of
// the model's HTML), the app's look as CSS variables, which navigations stay,
// and what the page says through its console.
//
// The page has no bridge into the app. It talks only through console lines
// the app reads: its content height, "painted" and its uncaught errors, each
// prefixed with a per-load nonce. A page that forges them only changes its own
// card's height (clamped) or reveal time.

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';

import '../../plugins/islands/island_theme.dart' show cssColor;
import '../../theme/theme.dart';

abstract final class DshAppLimits {
  /// Larger sources show as source only: a model that writes more than this
  /// in one reply has usually inlined data or a library.
  static const maxBytes = 128 * 1024;

  /// The app area inline (logical px): measured content height, clamped; the
  /// page scrolls inside past [maxHeight].
  static const minHeight = 160.0;
  static const maxHeight = 480.0;

  /// The skeleton's height while the app is written and while it loads (when
  /// no earlier height of the same app is known).
  static const placeholderHeight = 220.0;

  /// Errors kept per load, and how much of each.
  static const maxErrors = 5;
  static const maxErrorLength = 400;
}

/// The source runs only when it is at most [DshAppLimits.maxBytes] of UTF-8.
bool dshAppTooLarge(String source) {
  if (source.length * 3 <= DshAppLimits.maxBytes) return false;
  if (source.length > DshAppLimits.maxBytes) return true;
  return utf8.encode(source).length > DshAppLimits.maxBytes;
}

/// Size in KB, rounded up (for the "too large" note).
int dshAppKilobytes(String source) => (utf8.encode(source).length + 1023) ~/ 1024;

/// Lines written so far.
int dshAppLines(String source) => source.isEmpty ? 0 : '\n'.allMatches(source.trimRight()).length + 1;

final _titleTag = RegExp(r'<title[^>]*>([\s\S]*?)</title\s*>', caseSensitive: false);
final _heading = RegExp(r'<h([1-3])\b[^>]*>([\s\S]*?)</h\1\s*>', caseSensitive: false);
final _codeBlocks = RegExp(r'<(script|style|template)\b[\s\S]*?(?:</\1\s*>|$)', caseSensitive: false);
final _tags = RegExp(r'<[^>]*>');
final _space = RegExp(r'\s+');
final _entity = RegExp(r'&(#x[0-9a-fA-F]+|#\d+|amp|lt|gt|quot|apos|nbsp);');

/// The app's name: its `<title>`, else its first h1–h3 (outside scripts and
/// styles), as plain text; null when it has neither yet.
String? dshAppTitle(String source) {
  final title = _plain(_titleTag.firstMatch(source)?.group(1));
  if (title != null) return title;
  return _plain(_heading.firstMatch(source.replaceAll(_codeBlocks, ''))?.group(2));
}

String? _plain(String? html) {
  if (html == null) return null;
  String char(int? code) => code != null && code > 0 && code <= 0x10FFFF ? String.fromCharCode(code) : ' ';
  final text = html.replaceAll(_tags, ' ').replaceAllMapped(_entity, (m) {
    final e = m.group(1)!;
    if (e.startsWith('#x')) return char(int.tryParse(e.substring(2), radix: 16));
    if (e.startsWith('#')) return char(int.tryParse(e.substring(1)));
    return const {'amp': '&', 'lt': '<', 'gt': '>', 'quot': '"', 'apos': "'", 'nbsp': ' '}[e]!;
  });
  final line = text.replaceAll(_space, ' ').trim();
  if (line.isEmpty) return null;
  return line.length <= 48 ? line : '${line.substring(0, 47)}…';
}

/// The app's origin: its own per source, so apps don't share storage and
/// the same app finds its storage again. `.invalid` never resolves, so the
/// page's own relative URLs fail instead of reaching anything.
Uri dshAppOrigin(String source) =>
    Uri.parse('https://${sha1.convert(utf8.encode(source)).toString().substring(0, 16)}.app.dsh-go.invalid/');

/// The app's look: the App's theme as CSS variables, light or dark, and the
/// text zoom the WebView applies.
@immutable
class DshAppLook {
  const DshAppLook({required this.dark, required this.vars, this.textZoom = 100});

  factory DshAppLook.of(BuildContext context, {required Color background, required Color well}) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final colors = DshColors.of(context);
    final dark = theme.brightness == Brightness.dark;
    return DshAppLook(
      dark: dark,
      textZoom: MediaQuery.textScalerOf(context).scale(100).round().clamp(50, 300),
      vars: {
        '--dsh-bg': cssColor(background),
        '--dsh-surface': cssColor(well),
        '--dsh-text': cssColor(scheme.onSurface),
        '--dsh-text-2': cssColor(scheme.onSurfaceVariant),
        '--dsh-text-3': cssColor(colors.textTertiary),
        '--dsh-accent': cssColor(scheme.primary),
        '--dsh-on-accent': cssColor(scheme.onPrimary),
        '--dsh-border': cssColor(scheme.onSurface.withValues(alpha: dark ? 0.14 : 0.12)),
        '--dsh-success': cssColor(colors.success),
        '--dsh-warning': cssColor(colors.warning),
        '--dsh-danger': cssColor(colors.danger),
      },
    );
  }

  final bool dark;
  final Map<String, String> vars;
  final int textZoom;

  @override
  bool operator ==(Object other) =>
      other is DshAppLook && other.dark == dark && other.textZoom == textZoom && _sameVars(other.vars, vars);

  static bool _sameVars(Map<String, String> a, Map<String, String> b) =>
      a.length == b.length && a.entries.every((e) => b[e.key] == e.value);

  @override
  int get hashCode =>
      Object.hash(dark, textZoom, Object.hashAllUnordered(vars.entries.map((e) => Object.hash(e.key, e.value))));
}

const _font =
    'system-ui, -apple-system, "PingFang SC", "HarmonyOS Sans SC", "Noto Sans CJK SC", "Microsoft YaHei", sans-serif';
const _mono = 'ui-monospace, "JetBrains Mono", "SF Mono", Menlo, Consolas, monospace';

/// The base stylesheet: the variables, and plain HTML made to look like the
/// App. Everything but the variables sits in `:where()`, so any rule of the
/// page's own wins.
String dshAppBaseCss(DshAppLook look) {
  final vars = [for (final e in look.vars.entries) '${e.key}:${e.value};'].join();
  return ':root{$vars--dsh-radius:12px;--dsh-pad:16px;--dsh-font:$_font;--dsh-mono:$_mono}'
      ':where(:root){color-scheme:${look.dark ? 'dark' : 'light'};background:transparent;color:var(--dsh-text);'
      'font:15px/1.55 var(--dsh-font);-webkit-text-size-adjust:100%;-webkit-tap-highlight-color:transparent}'
      ':where(*,*::before,*::after){box-sizing:border-box}'
      ':where(body){margin:0;padding:var(--dsh-pad)}'
      ':where(h1,h2,h3,h4){margin:0 0 .5em;line-height:1.3;font-weight:600}'
      ':where(h1){font-size:1.3em}:where(h2){font-size:1.15em}:where(h3,h4){font-size:1em}'
      ':where(p,ul,ol){margin:0 0 .75em}'
      ':where(a){color:var(--dsh-accent)}'
      ':where(small){color:var(--dsh-text-2)}'
      ':where(button,input,select,textarea){font:inherit;color:inherit}'
      ':where(button){border:0;border-radius:999px;padding:.5em 1.1em;background:var(--dsh-accent);'
      'color:var(--dsh-on-accent);font-weight:500;touch-action:manipulation;transition:transform .09s,opacity .16s}'
      ':where(button:active){transform:scale(.97)}'
      ':where(button:disabled){opacity:.4}'
      ':where(input:not([type=range],[type=checkbox],[type=radio],[type=color]),select,textarea){'
      'border:1px solid var(--dsh-border);border-radius:10px;padding:.5em .75em;background:var(--dsh-surface);'
      'outline:none}'
      ':where(input,select,textarea):focus-visible{border-color:var(--dsh-accent)}'
      ':where(input[type=range],input[type=checkbox],input[type=radio],progress){accent-color:var(--dsh-accent)}'
      ':where(table){border-collapse:collapse}'
      ':where(th,td){padding:.4em .6em;border-bottom:1px solid var(--dsh-border);text-align:left}'
      ':where(hr){border:0;border-top:1px solid var(--dsh-border)}'
      ':where(code,pre,kbd){font-family:var(--dsh-mono);font-size:.9em}'
      ':where(img,svg,video){max-width:100%}';
}

/// Everything over https (CDNs, APIs, wss): nothing plain-http, so neither
/// the on-device engine nor an SSH forward on 127.0.0.1 is reachable; no
/// form posts (Android routes no POST through the navigation callback).
const dshAppContentPolicy =
    "default-src https: data: blob: 'unsafe-inline' 'unsafe-eval'; "
    'connect-src https: wss: data: blob:; '
    "object-src 'none'; form-action 'none'";

final _doctype = RegExp(r'^\s*(?:<!--[\s\S]*?-->\s*)*<!doctype[^>]*>', caseSensitive: false);
final _viewport = RegExp(r'''<meta\b[^>]*name\s*=\s*["']?viewport''', caseSensitive: false);

/// The document the WebView loads: the doctype, then the prelude (charset,
/// the content policy, a viewport unless the app has one, the base styles and
/// the reporting script), then the app's HTML. In front of everything the
/// app wrote, so its first script already runs under the policy; a fragment
/// and a whole document both parse into one valid page (HTML hoists what
/// comes before `<html>` into its head).
String dshAppDocument(String source, {required DshAppLook look, required String nonce}) {
  final doctype = _doctype.firstMatch(source);
  final head = doctype?.group(0) ?? '<!doctype html>';
  final rest = doctype == null ? source : source.substring(doctype.end);
  final viewport = _viewport.hasMatch(source)
      ? ''
      : '<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">';
  return '$head<meta charset="utf-8">'
      '<meta http-equiv="Content-Security-Policy" content="$dshAppContentPolicy">'
      '$viewport<style data-dsh-app>${dshAppBaseCss(look)}</style>'
      '<script>${_reporter(nonce)}</script>'
      '$rest';
}

/// Swaps in the base stylesheet for a new look, in place.
String dshAppRestyleScript(DshAppLook look) =>
    '(function(s){if(s)s.textContent=${jsonEncode(dshAppBaseCss(look))};})'
    '(document.querySelector("style[data-dsh-app]"));';

/// Marks the app's own console lines.
const _mark = '⁣dshapp:';

/// Reports the content height (whenever it changes, once a frame at most),
/// "painted" (two frames after load) and uncaught errors, and turns
/// `window.open` into nothing. Old WebViews: ES5 only. Errors are reported
/// once, here: preventDefault keeps Chromium from logging them again.
String _reporter(String nonce) =>
    '''
(function(){var K=${jsonEncode('$_mark$nonce:')},say=console.debug.bind(console);
function tell(k,v){try{say(K+k+":"+v)}catch(_){}}
function str(v){try{return v&&v.message?String(v.message):String(v)}catch(_){return "?"}}
addEventListener("error",function(e){var t=e.target;
if(t&&t!==window&&(t.src||t.href)){tell("e","Failed to load "+String(t.tagName).toLowerCase()+" "+(t.src||t.href));return}
var m=e.message||str(e.error);if(e.lineno)m+=" (line "+e.lineno+")";tell("e",m);e.preventDefault()},true);
addEventListener("unhandledrejection",function(e){tell("e","Unhandled rejection: "+str(e.reason));e.preventDefault()});
window.open=function(){return null};
var last=-1,queued=false;
function measure(){var d=document.documentElement,b=document.body,h=d.getBoundingClientRect().height;
if(b){var s=getComputedStyle(b);h=Math.max(h,b.scrollHeight+(parseFloat(s.marginTop)||0)+(parseFloat(s.marginBottom)||0))}
return Math.ceil(h)}
function queue(){if(queued)return;queued=true;requestAnimationFrame(function(){queued=false;var h=measure();
if(Math.abs(h-last)>=1){last=h;tell("h",h)}})}
function watch(){queue();if(window.ResizeObserver){var r=new ResizeObserver(queue);r.observe(document.documentElement);
if(document.body)r.observe(document.body)}if(document.fonts&&document.fonts.ready)document.fonts.ready.then(queue)}
if(document.readyState==="loading")addEventListener("DOMContentLoaded",watch);else watch();
addEventListener("resize",queue);
addEventListener("load",function(){queue();requestAnimationFrame(function(){requestAnimationFrame(function(){tell("p",1)})})});
})();''';

/// What a console line means to the app.
sealed class DshAppSignal {
  const DshAppSignal();
}

/// The page's content height (CSS px).
final class DshAppHeight extends DshAppSignal {
  const DshAppHeight(this.height);
  final double height;
}

/// Loaded and drawn: reveal it.
final class DshAppPainted extends DshAppSignal {
  const DshAppPainted();
}

/// An uncaught error, a rejected promise or a resource that didn't load.
final class DshAppError extends DshAppSignal {
  const DshAppError(this.message);
  final String message;
}

/// A line from a document this load has replaced: ignored.
final class DshAppStale extends DshAppSignal {
  const DshAppStale();
}

/// [message] as a signal of the load with [nonce]; null when it is the page's
/// own console line.
DshAppSignal? dshAppSignal(String message, String nonce) {
  if (!message.startsWith(_mark)) return null;
  final body = message.substring(_mark.length);
  final prefix = '$nonce:';
  if (!body.startsWith(prefix) || body.length < prefix.length + 2) return const DshAppStale();
  final value = body.substring(prefix.length + 2);
  return switch (body[prefix.length]) {
    'h' => switch (double.tryParse(value)) {
      final h? when h.isFinite && h >= 0 => DshAppHeight(h),
      _ => const DshAppStale(),
    },
    'p' => const DshAppPainted(),
    'e' => DshAppError(value),
    _ => const DshAppStale(),
  };
}

/// Console errors not worth showing: Chromium's own line for a failed
/// request, which the reporter already gives with its URL.
bool dshAppIgnoredConsole(String message) => message.startsWith('Failed to load resource');

/// One error as kept: one paragraph, capped.
String dshAppErrorText(String message) {
  final line = message.trim();
  return line.length <= DshAppLimits.maxErrorLength ? line : '${line.substring(0, DshAppLimits.maxErrorLength)}…';
}

/// What a navigation request inside the app does.
enum DshAppNavigation {
  /// The app's own document (its load, a `#fragment`), or a sub-frame.
  stay,

  /// A web page: never inside the card; the app offers it in the browser
  /// once the person agrees.
  external,

  /// Anything else: other schemes (intents, other apps, files), the app's
  /// own origin's other paths, junk.
  block,
}

DshAppNavigation dshAppNavigation(Uri origin, String url, {bool isMainFrame = true}) {
  if (!isMainFrame) return DshAppNavigation.stay;
  if (url == 'about:blank' || url == 'about:srcdoc') return DshAppNavigation.stay;
  final target = Uri.tryParse(url);
  if (target == null) return DshAppNavigation.block;
  if (target.scheme == origin.scheme && target.host == origin.host) {
    return target.path == origin.path || target.path.isEmpty ? DshAppNavigation.stay : DshAppNavigation.block;
  }
  final web = target.scheme == 'http' || target.scheme == 'https';
  return web && target.host.isNotEmpty && target.userInfo.isEmpty ? DshAppNavigation.external : DshAppNavigation.block;
}
