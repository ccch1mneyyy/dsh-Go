// How many mini apps run at once. Each runs in its own WebView (a renderer
// page, its scripts, its timers); a chat may hold many, so only a few live and
// the rest show "tap to run". Islands have their own pool
// (lib/ui/plugins/islands/island_budget.dart): different pages, different
// limits.

import 'dart:async';

import 'package:flutter/foundation.dart';

/// One running app, as the budget sees it.
@immutable
class DshAppSlot {
  const DshAppSlot({required this.id, required this.visible, required this.pinned, required this.used});

  final int id;

  /// On screen now.
  final bool visible;

  /// Full screen: never closed for another.
  final bool pinned;

  /// When the person last touched or started it (higher is later).
  final int used;
}

/// Which running apps to close so one more fits under [max]: null when it
/// can't. An app the person asked for ([user]) may close one on screen; one
/// starting by itself only those off screen. Off screen go first, then the
/// least recently used.
List<int>? dshAppEvictions(List<DshAppSlot> live, int max, {required bool user}) {
  final excess = live.length + 1 - max;
  if (excess <= 0) return const [];
  final candidates = [
    for (final s in live)
      if (!s.pinned && (user || !s.visible)) s,
  ]..sort((a, b) => a.visible == b.visible ? a.used.compareTo(b.used) : (a.visible ? 1 : -1));
  if (candidates.length < excess) return null;
  return [for (final s in candidates.take(excess)) s.id];
}

/// A running app's place in the budget. Released when its WebView goes.
class DshAppTicket {
  DshAppTicket._(this._budget, this.id, this._onEvict);

  final DshAppBudget _budget;
  final int id;
  final VoidCallback _onEvict;
  bool visible = true;
  bool pinned = false;
  int used = 0;
  bool _released = false;

  bool get released => _released;

  /// The person touched it.
  void touch() => used = ++_budget._clock;

  void release() {
    if (_released) return;
    _released = true;
    _budget._release(this);
  }
}

/// The running apps. Notifies when one stops, so an app waiting on screen can
/// start in its place.
class DshAppBudget extends ChangeNotifier {
  DshAppBudget({this.max = 2});

  /// The budget the chat's apps share. Tests replace it.
  static DshAppBudget instance = DshAppBudget();

  final int max;
  final _live = <DshAppTicket>[];
  int _clock = 0;
  int _ids = 0;

  int get liveCount => _live.length;

  /// A place for one more app, closing others as [dshAppEvictions] says
  /// ([evict] false: only a free place). [onEvict] is called when this one is
  /// closed for another later. Null when there's no room.
  DshAppTicket? request({required VoidCallback onEvict, bool user = false, bool evict = true}) {
    final slots = [for (final t in _live) DshAppSlot(id: t.id, visible: t.visible, pinned: t.pinned, used: t.used)];
    final out = evict ? dshAppEvictions(slots, max, user: user) : (slots.length < max ? const <int>[] : null);
    if (out == null) return null;
    for (final id in out) {
      final ticket = _live.firstWhere((t) => t.id == id);
      ticket._released = true;
      _live.remove(ticket);
      ticket._onEvict();
    }
    final ticket = DshAppTicket._(this, ++_ids, onEvict)..touch();
    _live.add(ticket);
    return ticket;
  }

  /// Apps release from `dispose`, while the tree is locked: the ones waiting
  /// hear of it right after.
  void _release(DshAppTicket ticket) {
    if (_live.remove(ticket)) scheduleMicrotask(notifyListeners);
  }
}
