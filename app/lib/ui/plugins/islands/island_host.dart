import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../plugins/seams/seat_models.dart';
import '../../../state/hosts_state.dart';
import 'island_assets.dart';
import 'island_budget.dart';
import 'island_gate.dart';
import 'island_handle.dart';
import 'island_messages.dart';
import 'island_platform.dart';
import 'island_theme.dart';

// A pending WebView can have several admitted callers, each with its own
// still-current check. Its retirement waits for the single native startup.
class _IslandStartup {
  final settled = Completer<bool>();
  final admissions = <bool Function()>{};
  bool loaded = false;
}

/// The user's reopen request, separate from automatic recovery eligibility.
enum IslandReopenRequest { idle, pending, refused }

/// The pool of live islands and the memory policy that runs it (§7):
/// how many may live, which go first, warm reuse, background, memory
/// pressure and renderer loss. Notifies when the live set, visibility or
/// renderer health change (not on every message of an island).
class IslandHost extends ChangeNotifier {
  IslandHost({IslandPlatform? platform, IslandAssets? assets, this.islandMb = IslandBudgetRules.extraIslandMb})
    : platform = platform ?? IslandPlatform.instance,
      assets = assets ?? IslandAssets.shared {
    _events = this.platform.events.listen(_onPlatform);
    _lifecycle = AppLifecycleListener(onHide: _onHide, onShow: _onShow);
    unawaited(_loadDevice());
  }

  final IslandPlatform platform;
  final IslandAssets assets;

  /// What each island past the first costs, MB (tests can pretend otherwise).
  final int islandMb;

  final _live = <String, IslandHandle>{};
  // Ownership of opening/retiring is by handle, not just a reusable spec key.
  final _starting = <IslandHandle, _IslandStartup>{};
  final _retiring = <IslandHandle, Future<bool>>{};
  final _retiredWebViewIds = <int>{};
  // IDs of this loss, including those that finish retirement before another
  // callback for the same exit arrives. A previous loss must not veto this one.
  final _rendererLossIds = <int>{};
  int _rendererEpoch = 0;
  bool _rendererRetiring = false;
  // A failed earlier cleanup cannot become confirmed just because its Future
  // has left the retirement table. Keep automatic recovery conservative for
  // this pool's lifetime; explicit user reopening remains available.
  bool _unconfirmedCleanup = false;
  bool _restoreOnForeground = false;
  IslandReopenRequest _reopenRequest = IslandReopenRequest.idle;
  IslandReopenRequest get reopenRequest => _reopenRequest;

  /// Specs that stay web links for now (each until its timer ends).
  final _failed = <String, Timer>{};
  final _hiddenTimers = <String, Timer>{};
  StreamSubscription<IslandPlatformEvent>? _events;
  AppLifecycleListener? _lifecycle;
  Timer? _backgroundTimer;
  bool _background = false;

  IslandDevice get device => _device;
  IslandDevice _device = IslandDevice.unknown;

  /// The platform side answered (Android or HarmonyOS, with the islands plugin).
  bool get supported => _device.totalMem > 0;

  /// Overrides the tier (the PoC opens three on a 2 GB emulator).
  int? maxOverride;

  int get max => maxOverride ?? maxLiveIslands(_device, islandMb: islandMb);

  bool get rendererLost => _rendererLost;
  bool _rendererLost = false;

  Iterable<IslandHandle> get live => _live.values;

  Future<void> _loadDevice() async {
    _device = await platform.device();
    if (kDebugMode) debugPrint('[island] device: webView=${_device.webView ?? 'unknown'}');
    notifyListenersIfLive();
  }

  List<LiveIsland> get _liveView => [
    for (final h in _live.values)
      if (h.phase != IslandPhase.closed)
        LiveIsland(key: h.spec.key, form: h.spec.form, visible: h.visible && h.views > 0, lastSeen: h.lastSeen),
  ];

  /// What the seat planner reads; [allowHost] is the security gate.
  IslandBudgetSnapshot snapshot({required bool Function(IslandSpec spec) allowHost}) {
    return IslandBudgetSnapshot(
      supported: supported,
      max: max,
      live: _liveView,
      rendererLost: _rendererLost,
      failed: {..._failed.keys},
      allowHost: allowHost,
    );
  }

  /// Whether an island for [spec] fits now (closing ones that rank lower).
  bool hasRoomFor(IslandSpec spec) =>
      supported && !_rendererLost && evictionsFor(spec.form, _liveView, max, key: spec.key) != null;

  /// The live island for [spec], or a new one (closing others the policy
  /// ranks lower), already counted as shown by the caller's view (release it
  /// with [detachView]). Null when it can't be had: no room, no recipe, no
  /// way to it, the renderer lost, not on Android.
  Future<IslandHandle?> acquire(
    IslandSpec spec, {
    required Uri url,
    required IslandTheme theme,
    List<String> labels = const [],
    bool visible = true,
    bool Function()? mayAcquire,
  }) async {
    final epoch = _rendererEpoch;
    bool current() => !_disposed && !_rendererLost && epoch == _rendererEpoch && (mayAcquire?.call() ?? true);
    if (!current()) return null;
    final warm = _live[spec.key];
    if (warm != null && warm.phase != IslandPhase.closed && warm.phase != IslandPhase.failed && warm.url == url) {
      final opening = _starting[warm];
      opening?.admissions.add(current);
      try {
        attachView(warm);
        if (!current() || !identical(_live[spec.key], warm)) {
          detachView(warm);
          return null;
        }
        setVisible(warm, visible);
        // A warm-but-starting handle has not yet loaded. A second admitted
        // view shares that work, without inheriting the first view's admission.
        if (opening != null) await opening.settled.future;
        if (!current() || !identical(_live[spec.key], warm) || (opening != null && !opening.loaded)) {
          detachView(warm);
          return null;
        }
        return warm;
      } finally {
        opening?.admissions.remove(current);
      }
    }
    if (warm != null) await _close(warm);
    if (!current() || !supported) return null;
    final book = await assets.recipes;
    if (!current() || !supported) return null;
    final target = book.targetFor(spec, labels: labels);
    if (target == null) return null;
    // From here on no awaits until the island is in the pool: two views
    // asking at once must see each other.
    if (_live.containsKey(spec.key))
      return acquire(spec, url: url, theme: theme, labels: labels, visible: visible, mayAcquire: mayAcquire);
    final evict = evictionsFor(spec.form, _liveView, max, key: spec.key);
    if (evict == null) return null;
    for (final key in evict) {
      final handle = _live[key];
      if (handle != null) {
        unawaited(_close(handle, because: IslandFailure.evicted));
      }
    }
    // Eviction notifies synchronously; a listener can change the pool or
    // renderer generation before we register a replacement.
    if (!current()) return null;
    if (_live.containsKey(spec.key))
      return acquire(spec, url: url, theme: theme, labels: labels, visible: visible, mayAcquire: mayAcquire);
    final handle =
        IslandHandle(
            spec: spec,
            url: url,
            target: target,
            recipe: book.recipeFor(spec.slot),
            book: book,
            assets: assets,
            platform: platform,
            theme: theme,
            onPhase: _onPhase,
          )
          ..views = 1
          ..visible = visible
          ..lastSeen = DateTime.now();
    final start = _IslandStartup()..admissions.add(current);
    _starting[handle] = start;
    _live[spec.key] = handle;
    if (!visible || _background) unawaited(handle.pause());
    notifyListeners();
    var startupOk = true;
    bool ownsHandle() => identical(_live[spec.key], handle);
    bool canLoad() => ownsHandle() && start.admissions.toList().any((admitted) => admitted());
    try {
      // A listener may revoke the first owner but admit another view before
      // native attach finishes. Only the live pool and at least one current
      // admission may authorize the single load.
      if (canLoad()) {
        start.loaded = await handle.start(mayLoad: canLoad);
      }
    } catch (_) {
      startupOk = false;
      unawaited(_close(handle));
      rethrow;
    } finally {
      start.admissions.remove(current);
      start.settled.complete(startupOk);
      _starting.remove(handle);
    }
    // No late acquisition from a renderer or owner that has since retired.
    if (!ownsHandle()) return null;
    if (!start.loaded) {
      unawaited(_close(handle, because: IslandFailure.evicted));
      return null;
    }
    if (!current()) {
      if (handle.views > 1) {
        detachView(handle);
      } else {
        unawaited(_close(handle, because: IslandFailure.evicted));
      }
      return null;
    }
    return handle;
  }

  void _onPhase(IslandHandle handle) {
    if (handle.phase == IslandPhase.failed) {
      final failure = handle.failure;
      // Failures of the island itself count against the spec (a timeout only
      // briefly); memory and the renderer don't.
      final memory = failure == null ? null : IslandBudgetRules.memoryFor(failure);
      if (memory != null) {
        final key = handle.spec.key;
        _failed.remove(key)?.cancel();
        _failed[key] = Timer(memory, () {
          _failed.remove(key);
          // The planner asks again.
          notifyListenersIfLive();
        });
      }
      unawaited(_close(handle));
    }
  }

  bool _disposed = false;

  /// For timers that may outlive the host.
  void notifyListenersIfLive() {
    if (!_disposed) notifyListeners();
  }

  /// A view started showing [handle].
  void attachView(IslandHandle handle) {
    handle.views++;
    handle.lastSeen = DateTime.now();
    _hiddenTimers.remove(handle.spec.key)?.cancel();
    if (handle.visible && !_background) unawaited(handle.resume());
    notifyListeners();
  }

  /// A view stopped showing [handle]: it stays warm for a while.
  void detachView(IslandHandle handle) {
    handle.views = (handle.views - 1).clamp(0, 1 << 20);
    handle.lastSeen = DateTime.now();
    if (handle.views == 0 && identical(_live[handle.spec.key], handle)) {
      handle.visible = false;
      unawaited(handle.pause());
      // Turning off an overlay must stop its scripts and sound, not keep a
      // hidden live page around for the normal page-island grace period.
      final grace = handle.spec.form == IslandForm.probe || handle.spec.form == IslandForm.overlay
          ? Duration.zero
          : IslandBudgetRules.hiddenGrace;
      _hiddenTimers.remove(handle.spec.key)?.cancel();
      _hiddenTimers[handle.spec.key] = Timer(grace, () {
        _hiddenTimers.remove(handle.spec.key);
        if (handle.views == 0) unawaited(_close(handle));
      });
    }
    notifyListenersIfLive();
  }

  /// The view's page is on top (or not): islands under another page count as
  /// off screen for the budget.
  void setVisible(IslandHandle handle, bool visible) {
    if (_disposed || !identical(_live[handle.spec.key], handle) || handle.visible == visible) return;
    handle.visible = visible;
    handle.lastSeen = DateTime.now();
    if (!visible) {
      unawaited(handle.pause());
    } else if (!_background) {
      unawaited(handle.resume());
    }
    notifyListeners();
  }

  /// The user explicitly reopens the pool (the view's 重新打开).
  void reopen() {
    if (_disposed || !_rendererLost || _reopenRequest == IslandReopenRequest.pending) return;
    _reopenRequest = IslandReopenRequest.pending;
    _tryReopen();
    // An immediate reopening already notified. If the renderer is still
    // retiring or the app is hidden, all closed views can show the wait.
    if (_reopenRequest == IslandReopenRequest.pending) notifyListenersIfLive();
  }

  void _tryReopen() {
    if (_disposed || !_rendererLost || _background || _rendererRetiring) return;
    if (!_restoreOnForeground && _reopenRequest != IslandReopenRequest.pending) return;
    _restoreOnForeground = false;
    _reopenRequest = IslandReopenRequest.idle;
    _rendererLost = false;
    _rendererLossIds.clear();
    notifyListeners();
  }

  Future<bool> _close(IslandHandle handle, {IslandFailure? because}) {
    final existing = _retiring[handle];
    if (existing != null) return existing;
    // A detached old generation cannot cancel the new owner's hidden timer.
    if (!identical(_live[handle.spec.key], handle)) return Future.value(true);
    final retiring = Completer<bool>();
    _retiring[handle] = retiring.future;
    final starting = _starting[handle]?.settled.future;
    _hiddenTimers.remove(handle.spec.key)?.cancel();
    _live.remove(handle.spec.key);
    notifyListenersIfLive();
    unawaited(() async {
      var ok = false;
      try {
        // Even a failed destroy must not release a pending start. If setup
        // had no id yet, start() destroys the late id itself.
        final result = await Future.wait<bool>([
          handle.close(because: because).then((_) => true, onError: (Object _) => false),
          if (starting != null) starting,
        ]);
        ok = result.every((finished) => finished) && handle.retirementIdentityKnown;
      } catch (_) {
        // Keep the renderer closed if cleanup failed, rather than auto retry.
      } finally {
        if (handle.webViewId case final id?) {
          _retiredWebViewIds.add(id);
          if (_rendererLost) _rendererLossIds.add(id);
          if (_retiredWebViewIds.length > 256) _retiredWebViewIds.remove(_retiredWebViewIds.first);
        }
        if (!ok) _unconfirmedCleanup = true;
        _retiring.remove(handle);
        retiring.complete(ok);
      }
    }());
    return retiring.future;
  }

  /// Closes every island matching [test]. Explicit closures have one owner;
  /// retire all of them without waiting between removal of individual handles.
  Future<void> closeWhere(bool Function(IslandHandle h) test, IslandFailure because) async {
    await Future.wait([
      for (final handle in [..._live.values.where(test)]) _close(handle, because: because),
    ]);
  }

  void _rendererGone(IslandRendererGone event) {
    // Only a callback from this generation (or one whose ownership is still
    // unknown) can affect the current loss. A callback for a known previous
    // WebView cannot close a replacement or veto a later recovery.
    final id = event.webViewId;
    final owned = [..._live.values, ..._retiring.keys].any((h) => h.webViewId == id);
    if (_retiredWebViewIds.contains(id) && !owned && !_rendererLossIds.contains(id)) return;
    if (_rendererLost) {
      // A process may report the same exit for several WebViews. A later
      // crash or unknown cause vetoes an automatic recovery, never arms it.
      if (event.cause != IslandRendererCause.nonCrash) _restoreOnForeground = false;
      return;
    }
    _rendererLossIds.add(id);
    for (final handle in [..._live.values, ..._retiring.keys]) {
      if (handle.webViewId case final ownedId?) _rendererLossIds.add(ownedId);
    }
    _rendererLost = true;
    _rendererEpoch++;
    _rendererRetiring = true; // before any observer or _close can call reopen
    _restoreOnForeground = _background && event.cause == IslandRendererCause.nonCrash && !_unconfirmedCleanup;
    final pending = <Future<bool>>[
      ..._retiring.values,
      for (final handle in [..._live.values]) _close(handle, because: IslandFailure.renderer),
    ];
    notifyListenersIfLive();
    unawaited(
      Future.wait(pending).then((results) {
        if (_disposed) return;
        _rendererRetiring = false;
        if (results.any((ok) => !ok)) {
          _restoreOnForeground = false;
          if (_reopenRequest == IslandReopenRequest.pending) {
            // The user asked before cleanup was known to have failed.
            // Keep the pool closed and expose the refusal; a fresh explicit
            // request after settlement is still allowed.
            _reopenRequest = IslandReopenRequest.refused;
            notifyListenersIfLive();
          }
        }
        _tryReopen();
      }),
    );
  }

  void _onPlatform(IslandPlatformEvent event) {
    switch (event) {
      case IslandRendererGone():
        _rendererGone(event);
      case IslandTrimMemory(:final level):
        if (level >= 10) {
          unawaited(closeWhere((h) => !(h.visible && h.views > 0) || _background, IslandFailure.evicted));
        }
    }
  }

  void _onHide() {
    _background = true;
    for (final h in _live.values) {
      unawaited(h.pause());
    }
    _backgroundTimer?.cancel();
    _backgroundTimer = Timer(IslandBudgetRules.backgroundGrace, () {
      unawaited(closeWhere((_) => true, IslandFailure.evicted));
    });
  }

  void _onShow() {
    _background = false;
    _backgroundTimer?.cancel();
    _backgroundTimer = null;
    if (_rendererLost) {
      _tryReopen();
      return;
    }
    for (final h in _live.values) {
      if (h.visible && h.views > 0) unawaited(h.resume());
    }
  }

  @override
  void dispose() {
    _disposed = true;
    for (final t in _failed.values) {
      t.cancel();
    }
    unawaited(_events?.cancel());
    _lifecycle?.dispose();
    _backgroundTimer?.cancel();
    for (final t in _hiddenTimers.values) {
      t.cancel();
    }
    for (final h in [..._live.values]) {
      unawaited(_close(h));
    }
    _live.clear();
    super.dispose();
  }
}

/// The app's island pool.
final islandHostProvider = Provider<IslandHost>((ref) {
  final host = IslandHost();
  ref.onDispose(host.dispose);
  return host;
});

/// What `islandBudgetProvider` reads: the budget with the security gate,
/// rebuilt whenever the pool changes.
final liveIslandBudgetProvider = Provider<IslandBudget>((ref) {
  final host = ref.watch(islandHostProvider);
  void changed() => ref.invalidateSelf();
  host.addListener(changed);
  ref.onDispose(() => host.removeListener(changed));
  final active = ref.watch(activeHostProvider);
  final gates = <HostRef, bool>{
    HostRef.local: ref.watch(islandHostGateProvider(HostRef.local)),
    active: ref.watch(islandHostGateProvider(active)),
  };
  return host.snapshot(allowHost: (spec) => gates[spec.host] ?? false);
});
