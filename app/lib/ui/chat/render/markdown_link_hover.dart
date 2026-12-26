// SPDX-License-Identifier: MIT

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:gpt_markdown/gpt_markdown.dart' show InlineTapTargets, LinkTextSpan;

import '../../../state/artifacts.dart' show resolveWorkspaceLink;

/// A read-only pointer affordance for the existing link spans. Never rebuild a
/// link as a widget: that loses Markdown's wrapping, selection and inline code.
class MarkdownLinkHover extends StatelessWidget {
  const MarkdownLinkHover({super.key, required this.source, required this.child});
  final String source;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // A dsh-ui text card contains another MarkdownBody. One pointer and one
    // outer owner suffice: its hit test sees all of the inner link spans.
    if (context.dependOnInheritedWidgetOfExactType<_HoverOwner>() != null) return child;
    return _HoverOwner(
      child: _LinkPreview(source: source, child: child),
    );
  }
}

class _HoverOwner extends InheritedWidget {
  const _HoverOwner({required super.child});
  @override
  bool updateShouldNotify(_HoverOwner oldWidget) => false;
}

class _LinkPreview extends StatefulWidget {
  const _LinkPreview({required this.source, required this.child});
  final String source;
  final Widget child;
  @override
  State<_LinkPreview> createState() => _MarkdownLinkHoverState();
}

class _MarkdownLinkHoverState extends State<_LinkPreview> {
  final _portal = OverlayPortalController();
  Timer? _delay;
  String? _target;
  bool _framePending = false;
  int _generation = 0;
  // Position the preview in the overlay, not in the moving Markdown box.
  // The global pointer is the source of truth; only a different overlay
  // coordinate needs to relayout the tooltip.
  final _anchor = ValueNotifier<Offset>(Offset.zero);
  Offset _pointer = Offset.zero;
  ScrollPosition? _scroll;

  // A run already resolves styled/nested labels and line breaks. Look up the
  // destination on that same link; don't reparse text, stat a file or open it.
  static String? _link(InlineSpan span, VoidCallback callback) {
    if (span is LinkTextSpan && identical(span.onTap, callback)) return span.url;
    if (span is TextSpan && span.children != null) {
      for (final child in span.children!) {
        final found = _link(child, callback);
        if (found != null) return found;
      }
    }
    return null;
  }

  String? _at(Offset global) {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    final hit = BoxHitTestResult();
    box.hitTest(hit, position: box.globalToLocal(global));
    for (final entry in hit.path) {
      final paragraph = entry.target;
      if (paragraph is! InlineTapTargets) continue;
      final tap = paragraph.runAt(paragraph.globalToLocal(global), requireHandler: true)?.onTap;
      if (tap == null) return null;
      return _link(paragraph.text, tap);
    }
    return null;
  }

  bool _refreshAnchor() {
    final box = Overlay.maybeOf(context)?.context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return false;
    final anchor = box.globalToLocal(_pointer);
    if (!anchor.isFinite) return false;
    _anchor.value = anchor;
    return true;
  }

  void _hover(PointerEvent event) {
    if (event.kind != PointerDeviceKind.mouse || event.buttons != 0) return;
    _pointer = event.position;
    final target = _at(_pointer);
    if (target == _target) {
      if (target != null && !_refreshAnchor()) _clear();
      return;
    }
    _clear();
    if (target == null || target.isEmpty || !_refreshAnchor()) return;
    _target = target;
    _scroll = Scrollable.maybeOf(context)?.position;
    _scroll?.addListener(_clear);
    final generation = _generation;
    _watchLayout();
    _delay = Timer(TooltipTheme.of(context).waitDuration ?? const Duration(milliseconds: 450), () {
      // A frame may be queued for layout without a new pointer event. Show
      // only after that frame has resolved the actual span under the pointer.
      final binding = WidgetsBinding.instance;
      binding.addPostFrameCallback((_) {
        if (!mounted || generation != _generation || !_stillOverTarget()) return;
        _portal.show();
      });
      binding.ensureVisualUpdate();
    });
  }

  void _clear() {
    _generation++;
    _delay?.cancel();
    _delay = null;
    _scroll?.removeListener(_clear);
    _scroll = null;
    _target = null;
    if (_portal.isShowing) _portal.hide();
  }

  bool _stillOverTarget() {
    if (_target == null) return false;
    if (_at(_pointer) == _target && _refreshAnchor()) return true;
    _clear();
    return false;
  }

  // Recheck after any real frame while a hover is pending or visible: width,
  // fonts, descendant cards and other layout changes need not change source.
  // addPostFrameCallback itself never requests a frame, so an idle tooltip
  // has no polling timer or continuous rendering cost.
  void _watchLayout() {
    if (_framePending || _target == null) return;
    _framePending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _framePending = false;
      if (mounted && _stillOverTarget()) _watchLayout();
    });
  }

  @override
  void dispose() {
    _scroll?.removeListener(_clear);
    _delay?.cancel();
    _anchor.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => OverlayPortal(
    controller: _portal,
    overlayChildBuilder: (context) {
      final colors = Theme.of(context).colorScheme;
      return IgnorePointer(
        child: CustomSingleChildLayout(
          delegate: _NearPointer(_anchor),
          child: Material(
            color: colors.inverseSurface,
            borderRadius: BorderRadius.circular(6),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Text(_display(_target ?? ''), style: TextStyle(color: colors.onInverseSurface, fontSize: 13)),
            ),
          ),
        ),
      );
    },
    child: MouseRegion(
      opaque: false,
      onEnter: _hover,
      onHover: _hover,
      onExit: (_) => _clear(),
      child: Listener(onPointerDown: (_) => _clear(), onPointerSignal: (_) => _clear(), child: widget.child),
    ),
  );

  // Codex emits Windows drive paths in Markdown URL spelling (/d:/dir/file).
  // Keep websites, relative paths, escapes, fragments and queries as written.
  static final _drive = RegExp(r'^/?[a-zA-Z]:[\\/]');
  static String _display(String url) {
    final end = url.indexOf(RegExp(r'[?#]'));
    final raw = end < 0 ? url : url.substring(0, end);
    final suffix = end < 0 ? '' : url.substring(end);
    // Local absolute file URIs already contain the full path. Never borrow a
    // session working directory to expand a relative link. A remote file URI
    // is not a local path and stays in its original URL spelling.
    final fileUri = raw.toLowerCase().startsWith('file:') ? Uri.tryParse(raw) : null;
    final path = fileUri?.hasAbsolutePath == true ? resolveWorkspaceLink(raw) : raw;
    if (path == null) return url;
    if (!_drive.hasMatch(path)) return path + suffix;
    return (path.startsWith('/') ? path.substring(1) : path).replaceAll('/', r'\') + suffix;
  }
}

class _NearPointer extends SingleChildLayoutDelegate {
  _NearPointer(this.anchor) : super(relayout: anchor);
  final ValueNotifier<Offset> anchor;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) => BoxConstraints(
    maxWidth: math.min(480, math.max(0, constraints.maxWidth - 16)),
    maxHeight: math.max(0, constraints.maxHeight - 16),
  );

  @override
  Offset getPositionForChild(Size size, Size childSize) =>
      positionDependentBox(size: size, childSize: childSize, target: anchor.value, preferBelow: true, verticalOffset: 16);

  @override
  bool shouldRelayout(_NearPointer oldDelegate) => anchor != oldDelegate.anchor;
}
