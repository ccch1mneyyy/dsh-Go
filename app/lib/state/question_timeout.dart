import 'dart:async';

import 'package:clock/clock.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'connection_state.dart';

/// Blocking deadlines are owned by the Host. These are separate from timed
/// foreground waits, where the Client claims the wait and can reject it.
final questionTimeoutProvider = NotifierProvider.autoDispose.family<QuestionTimeout, int?, UserQuestionRequest>(
  QuestionTimeout.new,
);

class QuestionTimeout extends Notifier<int?> {
  QuestionTimeout(this.request);

  final UserQuestionRequest request;
  Timer? _timer;
  bool _holding = false;
  bool _ended = false;

  @override
  int? build() {
    final owner = ref;
    final client = owner.watch(activeConnectionProvider.select((connection) => connection.value?.client));
    final id = request.timeoutId;
    if (client == null || id == null) return null;
    _holding = false;
    _ended = false;
    final stream = client.watchQuestionTimeout(request.sessionId, id);
    var failed = false;
    final subscription = stream.listen(
      (time) {
        if (!owner.mounted || _ended) return;
        if (time == null) return _end();
        final deadline = clock.now().add(time);
        void tick() {
          final left = deadline.difference(clock.now()).inMilliseconds;
          state = left <= 0 ? 0 : (left / 1000).ceil();
          if (left <= 0) _timer?.cancel();
        }

        _timer?.cancel();
        _timer = Timer.periodic(const Duration(seconds: 1), (_) => tick());
        tick();
      },
      // An observed deadline remains valid if the stream fails. Keep the
      // countdown and allow another hold gesture until the request goes away.
      onError: (Object _) => failed = true,
      onDone: () {
        if (owner.mounted && !_ended && !failed) _end();
      },
    );
    owner.onDispose(() {
      _timer?.cancel();
      unawaited(subscription.cancel());
    });
    return null;
  }

  void _end() {
    _ended = true;
    _timer?.cancel();
    state = null;
  }

  Future<void> hold() async {
    final owner = ref;
    final client = owner.read(activeConnectionProvider).value?.client;
    final id = request.timeoutId;
    if (_holding || _ended || client == null || id == null) return;
    _holding = true;
    try {
      final held = await client.holdQuestionTimeout(request.sessionId, id);
      if (owner.mounted && held) _end();
    } on DshException {
      // A refusal never claims a hold. The next gesture may try again.
    } finally {
      if (owner.mounted) _holding = false;
    }
  }
}
