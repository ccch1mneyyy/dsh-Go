// How many turns you had with DSH Go each day, kept on this phone only: the
// heatmap under 来过的日子 draws them (lib/ui/shell/talk_heatmap.dart). A turn
// is a message of yours that went out — in a chat, in the tavern, or to her in
// the companion room. Regenerating, continuing and her own words don't count.
// Only the days and their counts are kept, and nothing leaves the phone.
//
// Counting began with this version (`talk.since`). The turns before it are read
// back once per source from what the phone and the hosts still hold
// (talk_backfill.dart).

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'visit_days_state.dart';

@immutable
class TalkDays {
  const TalkDays({this.days = const {}, this.seenDay, this.seenTurns = 0, this.filling = false, this.loaded = false});

  /// Turns by [dayKey].
  final Map<int, int> days;

  /// Today's turns when the heatmap last showed them, and that day.
  final int? seenDay;
  final int seenTurns;

  /// Turns from before counting began are still being read back.
  final bool filling;

  final bool loaded;

  TalkDays copyWith({Map<int, int>? days, int? seenDay, int? seenTurns, bool? filling}) => TalkDays(
    days: days ?? this.days,
    seenDay: seenDay ?? this.seenDay,
    seenTurns: seenTurns ?? this.seenTurns,
    filling: filling ?? this.filling,
    loaded: true,
  );
}

final talkDaysProvider = NotifierProvider<TalkDaysController, TalkDays>(TalkDaysController.new);

class TalkDaysController extends Notifier<TalkDays> {
  static const _daysKey = 'talk.days';
  static const _seenKey = 'talk.seen';
  static const _sinceKey = 'talk.since';
  static const _filledKey = 'talk.filled';

  /// Days kept: the heatmap's 53 weeks, and some.
  static const _keep = 400;

  SharedPreferences? _prefs;
  final _ready = Completer<void>();

  /// When this was built: counting begins here on the first run, so a message
  /// that built it by being counted is not read back as well.
  late DateTime _built;

  /// Turns counted before the saved ones were loaded.
  int _early = 0;

  /// Saved turns; [state] adds the ones still being read back.
  Map<int, int> _saved = const {};
  Set<String> _filled = const {};
  DateTime? _since;

  DateTime _now() => ref.read(visitClockProvider)();

  /// Once the saved turns are in.
  Future<void> get ready => _ready.future;

  /// When counting began: what came before is read back instead.
  DateTime get since => _since ?? _now();

  @override
  TalkDays build() {
    _built = _now();
    unawaited(_load());
    return const TalkDays();
  }

  Future<void> _load() async {
    final SharedPreferences prefs;
    try {
      prefs = await SharedPreferences.getInstance();
    } on Object {
      return; // No preferences on this platform (tests): nothing is counted.
    }
    if (!ref.mounted) return;
    _prefs = prefs;
    var since = prefs.getInt(_sinceKey);
    if (since == null) {
      since = _built.millisecondsSinceEpoch;
      unawaited(prefs.setInt(_sinceKey, since));
    }
    _since = DateTime.fromMillisecondsSinceEpoch(since);
    _filled = {...?prefs.getStringList(_filledKey)};
    _saved = _decode(prefs.getString(_daysKey));
    final seen = prefs.getString(_seenKey)?.split(':');
    state = TalkDays(
      days: _saved,
      seenDay: seen?.length == 2 ? int.tryParse(seen![0]) : null,
      seenTurns: seen?.length == 2 ? int.tryParse(seen![1]) ?? 0 : 0,
      loaded: true,
    );
    if (_early > 0) {
      final early = _early;
      _early = 0;
      _add(early);
    }
    _ready.complete();
  }

  static Map<int, int> _decode(String? json) {
    if (json == null) return const {};
    try {
      final map = jsonDecode(json);
      if (map is! Map) return const {};
      return {
        for (final MapEntry(:key, :value) in map.entries)
          if (int.tryParse('$key') case final day? when value is int && value > 0) day: value,
      };
    } on FormatException {
      return const {};
    }
  }

  /// One more turn today.
  void count() {
    if (!state.loaded) {
      _early++;
      return;
    }
    _add(1);
  }

  void _add(int turns) {
    final today = dayKey(_now());
    _saved = {..._saved, today: (_saved[today] ?? 0) + turns};
    state = state.copyWith(days: {...state.days, today: (state.days[today] ?? 0) + turns});
    _save();
  }

  void _save() {
    final now = _now();
    final oldest = dayKey(DateTime(now.year, now.month, now.day - _keep));
    _saved = {
      for (final MapEntry(:key, :value) in _saved.entries)
        if (key >= oldest) key: value,
    };
    unawaited(_prefs?.setString(_daysKey, jsonEncode({for (final e in _saved.entries) '${e.key}': e.value})));
  }

  /// The heatmap has shown [turns] for [day].
  Future<void> seen(int day, int turns) async {
    if (state.seenDay == day && state.seenTurns == turns) return;
    state = state.copyWith(seenDay: day, seenTurns: turns);
    await _prefs?.setString(_seenKey, '$day:$turns');
  }

  /// [source]'s earlier turns have been read back.
  bool filled(String source) => _filled.contains(source);

  /// Turns from before counting began, read back from [source]: shown as they
  /// come in, kept once [done] (and never read back again).
  void fill(String source, Map<int, int> turns, {bool done = false}) {
    if (_filled.contains(source)) return;
    Map<int, int> plus(Map<int, int> into) => {
      ...into,
      for (final MapEntry(:key, :value) in turns.entries) key: (into[key] ?? 0) + value,
    };
    if (done) {
      _saved = plus(_saved);
      _filled = {..._filled, source};
      _save();
      unawaited(_prefs?.setStringList(_filledKey, _filled.toList()));
    }
    state = state.copyWith(days: plus(_saved));
  }

  /// Reading back has begun, or finished; what didn't finish is dropped.
  set filling(bool value) {
    if (state.filling == value) return;
    state = TalkDays(
      days: value ? state.days : _saved,
      seenDay: state.seenDay,
      seenTurns: state.seenTurns,
      filling: value,
      loaded: state.loaded,
    );
  }
}
