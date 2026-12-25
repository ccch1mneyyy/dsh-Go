part of 'chat_state.dart';

// A read proof, not a write receipt: the fresh snapshot consumes it exactly
// once, and only within the same client/mux generation.
typedef _EchoReceipt = ({MuxGeneration generation, int through, List<UserMessageEvent> echoes, Set<String> checking});

/// One read-only observer for this controller's current follow. Only a silent
/// follow with an outstanding local write may issue a foreground probe.
class _ChatReceiptWatch {
  _ChatReceiptWatch(this.chat, this.scope);
  final ChatController chat;
  final _ChatOperation scope;
  final _ids = <String>{};
  Timer? _timer;
  bool _reading = false;
  static const _grace = Duration(seconds: 5);
  Duration _delay = _grace;
  _EchoSearch? _search;
  int? _checkedThrough;
  int _failures = 0;

  bool get _current => identical(chat._receiptWatch, this) && chat._currentOperation(scope);
  bool get _foreground => scope.ref.read(appForegroundProvider);
  bool get _busy =>
      chat._delivering.isNotEmpty ||
      chat._moving.isNotEmpty ||
      chat._userWrites.isNotEmpty ||
      chat._retryingFailed.isNotEmpty ||
      chat._stoppingOperation != null;

  void observed() {
    if (_reading || !_current) return;
    pause();
    _delay = _grace;
    schedule();
  }

  void add(String id, {int after = -1}) {
    _checkedThrough = min(_checkedThrough ?? after, after);
    _ids.add(id);
    schedule();
  }

  void pause() {
    _timer?.cancel();
    _timer = null;
  }

  void prune() {
    _ids.retainAll({
      for (final p in chat._pending)
        if (chat._unsettledReceipt(p)) p.requestId,
    });
    if (_ids.isEmpty && identical(chat._receiptWatch, this)) chat._retireEchoChecks();
  }

  void schedule() {
    if (_current && _foreground && !_reading) _timer ??= Timer(_delay, _check);
  }

  Future<void> _check() async {
    _timer = null;
    if (!_current || !_foreground) return;
    prune();
    if (!_current) return;
    if (_busy) return schedule();

    final ids = {..._ids};
    bool ours(String? id) => id != null && ids.contains(id) && chat._needsEcho(id);
    _reading = true;
    bool more = false;
    try {
      final progress = await scope.client.projections(chat.sessionId);
      if (!_current || !_foreground) return;
      if (progress == null) {
        _ids.removeAll(ids); // Unsupported Host or no such session.
        return;
      }
      if (progress.asOfSeq <= max(chat._transcript.cursor, _checkedThrough ?? -1) || !ids.any(ours)) {
        _failures = 0;
        return;
      }
      var echoes = const <UserMessageEvent>[];
      // Neither a time limit nor an unrelated new event is a receipt.
      final here = {
        for (final q in chat._transcript.inbox)
          if (q.requestId case final id?) id: q.steering ? 'next-step' : 'next-turn',
      };
      final queued = {
        for (final e in progress.inbox.entries)
          for (final m in e.value)
            if (m.source.isHuman && ours(m.source.requestId)) m.source.requestId!: e.key,
      };
      final differentSlot = queued.entries.any((e) => here[e.key] != e.value);
      if (!differentSlot) {
        final absent = ids.difference(queued.keys.toSet());
        if (absent.isEmpty) {
          _failures = 0;
          return;
        }
        var scan = _search;
        if (scan == null ||
            scan.through <= chat._transcript.cursor ||
            scan.exhausted && (scan.through != progress.asOfSeq || !scan.ids.containsAll(ids))) {
          scan = _search = _EchoSearch(progress.asOfSeq, ids);
        }
        if (scan.exhausted) {
          _failures = 0;
          return;
        }
        final page = await scope.client.history(
          chat.sessionId,
          throughSeq: scan.through,
          beforeSeq: scan.before,
          maxMessages: 32,
        );
        if (!_current || !_foreground || scan.through <= chat._transcript.cursor) return;
        echoes = page.events
            .whereType<UserMessageEvent>()
            .where(
              (e) => e.seq > chat._transcript.cursor && e.seq <= scan!.through && e.isHumanPrompt && ours(e.requestId),
            )
            .toList();
        // A pre-step plugin can consume a claimed prompt without a human
        // echo. A real terminal event *after our exact known claim* warrants
        // a fresh follow; only its ordinary reducer decides the outcome.
        final endedClaim = page.events.whereType<TurnEndedEvent>().any(
          (end) =>
              end.seq > chat._transcript.cursor &&
              end.seq <= scan!.through &&
              absent.any((id) => chat._claimedAt[id] != null && chat._claimedAt[id]! < end.seq),
        );
        if (echoes.isEmpty && !endedClaim) {
          _failures = 0;
          // Freeze the upper cut, advance strictly backwards, and consume
          // at most one page per check. No repeated-cursor loop or expensive
          // full-history download for a busy conversation.
          final oldest = page.events.fold<int?>(null, (n, e) => n == null || e.seq < n ? e.seq : n);
          more =
              page.hasMore &&
              oldest != null &&
              oldest > chat._transcript.cursor + 1 &&
              oldest < (scan.before ?? scan.through + 1);
          if (more) {
            scan.before = oldest;
          } else {
            scan.exhausted = true;
          }
          return;
        }
      }
      _failures = 0;
      if (!_busy)
        await chat._resync(
          receipt: (generation: scope.generation!, through: progress.asOfSeq, echoes: echoes, checking: {..._ids}),
        );
    } catch (error) {
      // A transient read failure is not the prompt's fate. Back off on this
      // same owner; a refused/unsupported route or six failures stop reads.
      final transient =
          error is TimeoutException ||
          error is DshTransportException ||
          error is DshCarrierLostException ||
          error is DshHttpException &&
              (error.statusCode >= 500 || error.statusCode == 408 || error.statusCode == 429) ||
          error is DshRemoteException &&
              (const {'gateway/internal', 'gateway/timeout'}.contains(error.code) ||
                  error.details['retryable'] == true);
      if (_current && (!transient || ++_failures >= 6)) _ids.removeAll(ids);
    } finally {
      _reading = false;
      if (_current) {
        prune();
        _delay = more ? _grace : Duration(seconds: min(_delay.inSeconds * 3, 60));
        schedule();
      }
    }
  }
}

class _EchoSearch {
  _EchoSearch(this.through, this.ids);
  final int through;
  final Set<String> ids;
  int? before;
  bool exhausted = false;
}
