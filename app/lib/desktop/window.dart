// The desktop window (docs/design/desktop.md): no system title bar, a minimum size, where it
// was last, and a tray icon that keeps the app, and the host behind it, running when the window
// is closed. The screens draw their own title bar and use this for what it does:
//
//   DesktopWindow.instance.dragArea(child: ...)   the bar's empty part moves the window
//   .minimize() / .toggleMaximize() / .close()    the system buttons; close hides to the tray
//   .isMaximized                                  the maximise button's icon
//   .onPairRequested                              the tray's 配对手机 (see [consumePairRequest])
//
// Nothing here runs off the desktop: [init] does nothing there.

import 'dart:async';
import 'dart:io' show exit;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import '../l10n/l10n.dart';
import 'platform.dart';
import 'ui/window_controls.dart';

class DesktopWindow with WindowListener, TrayListener implements WindowControls {
  DesktopWindow._();

  static final instance = DesktopWindow._();

  static const minimumSize = Size(880, 600);
  static const _defaultSize = Size(1180, 760);
  static const _trayIcon = 'desktop/app_icon.ico';
  static const _closeToTrayKey = 'desktop.close_to_tray';
  static const _boundsKey = 'desktop.window_bounds';
  static const _maximizedKey = 'desktop.window_maximized';

  final isMaximized = ValueNotifier(false);

  @override
  ValueListenable<bool> get maximized => isMaximized;

  @override
  bool get drawsKeys => true;

  /// Closing the window hides it to the tray (设置). Off, closing quits.
  final closeToTray = ValueNotifier(true);

  final _pairRequests = StreamController<void>.broadcast();
  bool _pairPending = false;
  bool _trayReady = false;
  Timer? _saveBounds;
  SharedPreferences? _prefs;

  /// The tray menu's 配对手机: the screens show the pairing page. The window is already in front.
  Stream<void> get onPairRequested => _pairRequests.stream;

  /// True once if a pairing was asked for before anyone listened (the window may have been hidden
  /// and the screens not built yet).
  bool consumePairRequest() {
    final pending = _pairPending;
    _pairPending = false;
    return pending;
  }

  /// Sets the window up and shows it where it was. Call once, before `runApp`.
  Future<void> init() async {
    if (!isDesktop) return;
    final prefs = _prefs = await SharedPreferences.getInstance();
    closeToTray.value = prefs.getBool(_closeToTrayKey) ?? true;
    await windowManager.ensureInitialized();
    await windowManager.setPreventClose(true);
    windowManager.addListener(this);
    final bounds = await _storedBounds(prefs);
    final maximized = prefs.getBool(_maximizedKey) ?? false;
    await windowManager.waitUntilReadyToShow(
      WindowOptions(
        size: bounds?.size ?? _defaultSize,
        minimumSize: minimumSize,
        center: bounds == null,
        titleBarStyle: TitleBarStyle.hidden,
        windowButtonVisibility: false,
      ),
      () async {
        if (bounds != null) await windowManager.setBounds(bounds);
        if (maximized) await windowManager.maximize();
        await windowManager.show();
        await windowManager.focus();
      },
    );
    isMaximized.value = maximized;
    await _initTray();
  }

  Future<void> setCloseToTray(bool value) async {
    closeToTray.value = value;
    await _prefs?.setBool(_closeToTrayKey, value);
  }

  Widget dragArea({required Widget child}) => isDesktop ? DragToMoveArea(child: child) : child;

  /// Edges and corners that resize a window drawn without a frame.
  Widget resizeArea({required Widget child}) => isDesktop ? DragToResizeArea(child: child) : child;

  @override
  void minimize() => unawaited(windowManager.minimize());

  @override
  void startDragging() => unawaited(windowManager.startDragging());

  @override
  void toggleMaximize() => unawaited(isMaximized.value ? windowManager.unmaximize() : windowManager.maximize());

  /// The close button: to the tray if that is on and there is one, else quit.
  @override
  void close() => unawaited(closeToTray.value && _trayReady ? windowManager.hide() : quit());

  /// Shows the window and brings it to the front, from the tray or a second start.
  Future<void> bringForward() async {
    if (await windowManager.isMinimized()) await windowManager.restore();
    await windowManager.show();
    await windowManager.focus();
  }

  Future<void> quit() async {
    await _saveNow();
    await trayManager.destroy();
    await windowManager.setPreventClose(false);
    await windowManager.destroy();
    // destroy closes the window and the runner ends the process; this is for a runner that does not.
    exit(0);
  }

  Future<Rect?> _storedBounds(SharedPreferences prefs) async {
    final raw = prefs.getStringList(_boundsKey);
    if (raw == null || raw.length != 4) return null;
    final v = raw.map(double.tryParse).toList();
    if (v.any((e) => e == null)) return null;
    final rect = Rect.fromLTWH(v[0]!, v[1]!, v[2]!, v[3]!);
    if (rect.width < minimumSize.width || rect.height < minimumSize.height) return null;
    // A window left on a screen that is gone would open out of reach.
    final displays = await screenRetriever.getAllDisplays();
    final visible = displays.any((d) {
      final area = (d.visiblePosition ?? Offset.zero) & (d.visibleSize ?? d.size);
      final overlap = area.intersect(rect);
      return overlap.width >= 120 && overlap.height >= 60;
    });
    return visible ? rect : null;
  }

  Future<void> _initTray() async {
    try {
      await trayManager.setIcon(_trayIcon);
      await trayManager.setToolTip(appL10n.desktopWindowTrayTip);
      await _setTrayMenu();
      trayManager.addListener(this);
      _trayReady = true;
    } on Object catch (e, s) {
      // No tray (the shell lacks one): closing then quits, as it has nowhere to hide to.
      debugPrint('Tray unavailable: $e\n$s');
    }
  }

  /// The tray menu in the current language; call again after it changes.
  Future<void> _setTrayMenu() => trayManager.setContextMenu(
    Menu(
      items: [
        MenuItem(key: 'open', label: appL10n.desktopWindowTrayOpen),
        MenuItem(key: 'pair', label: appL10n.desktopWindowTrayPair),
        MenuItem.separator(),
        MenuItem(key: 'quit', label: appL10n.desktopWindowTrayQuit),
      ],
    ),
  );

  Future<void> refreshTrayMenu() async {
    if (_trayReady) await _setTrayMenu();
  }

  Future<void> _saveNow() async {
    _saveBounds?.cancel();
    final prefs = _prefs;
    if (prefs == null) return;
    final maximized = await windowManager.isMaximized();
    await prefs.setBool(_maximizedKey, maximized);
    // The maximised rectangle would come back as the restored size.
    if (maximized || await windowManager.isMinimized()) return;
    final r = await windowManager.getBounds();
    await prefs.setStringList(_boundsKey, [r.left, r.top, r.width, r.height].map((e) => e.toString()).toList());
  }

  void _saveSoon() {
    _saveBounds?.cancel();
    _saveBounds = Timer(const Duration(milliseconds: 500), () => unawaited(_saveNow()));
  }

  @override
  void onWindowClose() => close();

  @override
  void onWindowMaximize() {
    isMaximized.value = true;
    _saveSoon();
  }

  @override
  void onWindowUnmaximize() {
    isMaximized.value = false;
    _saveSoon();
  }

  @override
  void onWindowResized() => _saveSoon();

  @override
  void onWindowMoved() => _saveSoon();

  @override
  void onTrayIconMouseDown() => unawaited(bringForward());

  @override
  void onTrayIconRightMouseDown() => unawaited(trayManager.popUpContextMenu());

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    switch (menuItem.key) {
      case 'open':
        unawaited(bringForward());
      case 'pair':
        _pairPending = !_pairRequests.hasListener;
        unawaited(bringForward());
        _pairRequests.add(null);
      case 'quit':
        unawaited(quit());
    }
  }
}
