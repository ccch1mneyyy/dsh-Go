// A mini app full screen: the card's own WebView (state and all), every
// gesture its own, any orientation. Closing hands the WebView back to the
// card once this page is gone.

import 'package:flutter/foundation.dart' show Factory;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../../l10n/l10n.dart';
import '../../shell/page_frame.dart';
import '../../theme/app_icons.dart';
import '../../theme/theme.dart';
import '../../web/web_view_page.dart' show RendererGone;
import 'dsh_ui_app_document.dart';
import 'dsh_ui_app_frame.dart';
import 'dsh_ui_app_session.dart';
import 'dsh_ui_scope.dart' show DshUiSend;
import 'dsh_ui_style.dart';

final _fullGestures = <Factory<OneSequenceGestureRecognizer>>{
  Factory<OneSequenceGestureRecognizer>(EagerGestureRecognizer.new),
};

class DshAppPage extends StatefulWidget {
  const DshAppPage({super.key, required this.session, this.send});

  /// Already in full screen ([DshAppSession.beginFullscreen]); this page
  /// ends it.
  final DshAppSession session;

  /// 「让 AI 修复」, when the reply could be answered as the page opened (the
  /// chat can't move on underneath it).
  final DshUiSend? send;

  static Route<void> route(DshAppSession session, {DshUiSend? send}) => MaterialPageRoute<void>(
    builder: (_) => DshAppPage(session: session, send: send),
  );

  @override
  State<DshAppPage> createState() => _DshAppPageState();
}

class _DshAppPageState extends State<DshAppPage> {
  late final AppLifecycleListener _lifecycle;
  bool _errorsOpen = false;
  Widget? _web;
  WebViewController? _webFor;

  DshAppSession get _session => widget.session;

  @override
  void initState() {
    super.initState();
    _session
      ..addListener(_changed)
      ..host = (() => mounted ? context : null)
      ..shown = true
      ..resume();
    _lifecycle = AppLifecycleListener(
      onHide: () {
        _session.shown = false;
        _session.pause();
      },
      onShow: () {
        _session.shown = true;
        _session.resume();
      },
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scheme = Theme.of(context).colorScheme;
    _session.setLook(DshAppLook.of(context, background: scheme.surface, well: context.dshUiWell));
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    final session = _session..removeListener(_changed);
    // This page's WebViewWidget goes in this frame: the card may show the
    // WebView again from the next.
    WidgetsBinding.instance.addPostFrameCallback((_) => session.endFullscreen());
    WidgetsBinding.instance.ensureVisualUpdate();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    if (_session.errors.isEmpty || _session.fixed) _errorsOpen = false;
    setState(() {});
  }

  Widget _webView() {
    final controller = _session.controller;
    if (_webFor != controller) {
      _webFor = controller;
      _web = WebViewWidget(key: ObjectKey(controller), controller: controller, gestureRecognizers: _fullGestures);
    }
    return _web!;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final padding = MediaQuery.paddingOf(context);
    final session = _session;
    final ready = session.phase == DshAppPhase.ready;
    final errors = session.errors;
    final duration = AppMotion.of(context, AppMotion.standard);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: dshSystemOverlay(theme.brightness),
      child: Scaffold(
        backgroundColor: theme.colorScheme.surface,
        // The page colour runs under the system bars and a side cutout; the
        // header and the app stay clear of them.
        body: Padding(
          padding: EdgeInsets.fromLTRB(padding.left, padding.top, padding.right, padding.bottom),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(
                height: 56,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    children: [
                      GlassIconButton(
                        icon: AppIcons.close,
                        tooltip: l10n.commonClose,
                        onPressed: () => Navigator.of(context).maybePop(),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          session.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium,
                        ),
                      ),
                      if (errors.isNotEmpty)
                        DshAppErrorPill(
                          count: errors.length,
                          open: _errorsOpen,
                          onTap: () => setState(() => _errorsOpen = !_errorsOpen),
                        ),
                      DshAppAction(
                        icon: AppIcons.code,
                        tooltip: l10n.viewAppSource,
                        onPressed: () => showDshAppSource(context, title: session.title, source: session.source),
                      ),
                      DshAppAction(icon: AppIcons.refresh, tooltip: l10n.viewAppReload, onPressed: session.reload),
                    ],
                  ),
                ),
              ),
              AnimatedSize(
                duration: duration,
                curve: AppMotion.std,
                alignment: Alignment.topCenter,
                child: _errorsOpen && errors.isNotEmpty
                    ? DshAppErrorPanel(
                        errors: errors,
                        busy: session.fixing,
                        onFix: widget.send == null || session.fixed ? null : () => session.askFix(widget.send!),
                      )
                    : const SizedBox(width: double.infinity),
              ),
              Expanded(
                child: session.phase == DshAppPhase.gone
                    ? RendererGone(label: l10n.viewAppClosed, onReopen: session.reload)
                    : Stack(
                        fit: StackFit.expand,
                        children: [
                          IgnorePointer(
                            ignoring: !ready,
                            child: AnimatedOpacity(
                              opacity: ready ? 1 : dshAppHiddenOpacity,
                              duration: duration,
                              curve: AppMotion.std,
                              child: Listener(onPointerDown: (_) => session.touched(), child: _webView()),
                            ),
                          ),
                          if (!ready)
                            Align(
                              alignment: Alignment.topCenter,
                              child: Semantics(label: l10n.viewAppStarting, child: const DshAppGhost()),
                            ),
                        ],
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
