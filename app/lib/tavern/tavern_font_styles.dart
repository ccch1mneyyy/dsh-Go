// Known font-service stylesheets can wait for the page's parser and ready
// handlers. Other CSS may be needed to lay out the card before scripts run.
import 'package:html/dom.dart' show Element;
import 'package:html/parser.dart' show parseFragment;

// Public CSS endpoints only. Unknown stylesheet URLs can carry layout.
const _endpoint = r'^(?:https?:)?//(?:fonts\.googleapis\.com/css2?|fonts\.bunny\.net/css)(?:[?#]|$)';
final _fontUrl = RegExp(_endpoint, caseSensitive: false);
final _fontHost = RegExp(r'fonts\.(?:googleapis\.com|bunny\.net)', caseSensitive: false);

bool _deferFont(Element el, bool offline) {
  if (el.namespaceUri != 'http://www.w3.org/1999/xhtml') return false;
  final a = el.attributes;
  final rel = (a['rel'] ?? '').trim().toLowerCase().split(RegExp(r'\s+'));
  if (!_fontUrl.hasMatch(a['href']!.trim()) || !rel.contains('stylesheet')) return false;
  for (var p = el.parent; p != null; p = p.parent) {
    if (p.localName == 'template' || p.localName == 'noscript') return false;
  }
  final media = (a['media'] ?? '').trim().toLowerCase();
  return offline ||
      (rel.length == 1 &&
          !a.containsKey('disabled') &&
          !a.containsKey('title') &&
          (media.isEmpty || media == 'all' || media == 'screen'));
}

/// Prepare the markup going directly into an island's parser. Work from source
/// spans so a script, CSS, or unrelated attribute keeps its original bytes.
String tavernIslandFontStyles(String html, {required bool offline}) {
  if (!_fontHost.hasMatch(html)) return html;
  final doc = parseFragment(html, generateSpans: true);
  final links = [
    for (final el in doc.querySelectorAll('link[href]'))
      if (_deferFont(el, offline)) el.sourceSpan!,
  ]..sort((a, b) => a.start.offset.compareTo(b.start.offset));
  if (links.isEmpty) return html;
  // The HTML parser normalizes CRLF to LF before reporting its spans.
  final lines = [0, for (final newline in RegExp(r'\r\n|\r|\n').allMatches(html)) newline.end];
  final result = StringBuffer();
  var at = 0;
  for (final link in links) {
    final start = lines[link.start.line] + link.start.column;
    final end = lines[link.end.line] + link.end.column;
    result.write(html.substring(at, start));
    if (!offline) result.write('<template data-dsh-font>${html.substring(start, end)}</template>');
    at = end;
  }
  return (result..write(html.substring(at))).toString();
}

/// Activate known font links in their original cascade positions after parsing.
const tavernFontStylesJs =
    '''
var dshFontUrl=new RegExp(String.raw`$_endpoint`,'i');
function dshFontLink(el){
  if(!el||el.namespaceURI!=='http://www.w3.org/1999/xhtml'||el.localName!=='link')return false;
  var href=(el.getAttribute('href')||'').trim(),rel=(el.getAttribute('rel')||'').trim().toLowerCase().split(/\\s+/);
  return dshFontUrl.test(href)&&rel.indexOf('stylesheet')>=0;
}
function dshLoadFontStyles(doc,offline){
  doc.querySelectorAll('template[data-dsh-font]').forEach(function(hold){
    var original=hold.content.firstElementChild;
    if(!dshFontLink(original))return;
    if(offline){hold.remove();return;}
    var link=original.cloneNode(false);
    if(link.blocking)link.blocking.remove('render');
    hold.replaceWith(link);
  });
}
''';

/// Prepare font styles in the DOM used to build a front-end frame's srcdoc.
const tavernPrepareFontStylesJs = r'''
function dshPrepareFontStyles(doc,offline){
  doc.querySelectorAll('link[href]').forEach(function(link){
    if(!dshFontLink(link)||link.closest('noscript'))return;
    if(offline){link.remove();return;}
    var rel=link.getAttribute('rel').trim().toLowerCase(),media=(link.getAttribute('media')||'').trim().toLowerCase();
    if(rel!=='stylesheet'||link.hasAttribute('disabled')||link.hasAttribute('title')||(media&&media!=='all'&&media!=='screen'))return;
    var hold=doc.createElement('template');
    hold.setAttribute('data-dsh-font','');link.replaceWith(hold);hold.content.appendChild(link);
  });
}
''';
