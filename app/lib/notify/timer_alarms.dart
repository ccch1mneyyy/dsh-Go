// 「时间到」 of a live card's countdown (lib/ui/chat/dsh_ui/dsh_ui_timer.dart),
// set with the system when the timer starts so it comes with DSH Go in the
// background or its process gone. Native: `scheduleTimer` / `cancelTimer` on
// `dsh/notify` (Android notify/TimerAlarm.kt, iOS DshPlugin.swift, HarmonyOS
// plugins/TimerReminders.ets). Asking for notifications goes the way the
// access page asks (state/access_state.dart), once.

import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../state/hosts_state.dart';
import 'notify_channel.dart';

/// One timer's alarm; an equal one is not set twice.
typedef TimerAlarm = ({
  String id,
  DateTime at,
  String title,
  String text,

  /// What the lock screen shows instead of [title] and [text].
  String publicText,

  /// The Android channel's name, in the app's language.
  String channel,

  /// The conversation a tap opens; null: just the app.
  String? sessionId,
  String? host,
});

final _run = Random().nextInt(1 << 32).toRadixString(36);
var _count = 0;

/// An alarm id no other timer has, in this run or an earlier one whose alarm
/// may still be set.
String timerAlarmId() => '$_run-${_count++}';

/// The host whose conversation is on screen ([HostRef.encode]); null outside
/// the app's provider scope.
String? timerAlarmHost(BuildContext context) =>
    context.findAncestorWidgetOfExactType<UncontrolledProviderScope>()?.container.read(activeHostProvider).encode();

/// Where timers set their alarms; tests put in their own.
TimerAlarms timerAlarms = TimerAlarms();

class TimerAlarms {
  TimerAlarms({MethodChannel channel = const MethodChannel('dsh/notify'), bool? android})
    : _channel = channel,
      _notify = NotifyChannel(methods: channel),
      _android = android ?? Platform.isAndroid;

  static const _askedKey = 'timer_alarm_asked';

  final MethodChannel _channel;
  final NotifyChannel _notify;
  final bool _android;

  /// Replaces the alarm with [alarm]'s id.
  Future<void> schedule(TimerAlarm alarm) => _call('scheduleTimer', {
    'id': alarm.id,
    'atMs': alarm.at.millisecondsSinceEpoch,
    'title': alarm.title,
    'text': alarm.text,
    'publicText': alarm.publicText,
    'channelName': alarm.channel,
    'sessionId': ?alarm.sessionId,
    'host': ?alarm.host,
  });

  /// Withdraws the alarm, and its notification if it already came.
  Future<void> cancel(String id) => _call('cancelTimer', {'id': id});

  /// The first time a timer starts with notifications off, asks once: the
  /// system's dialog on iOS and HarmonyOS; on Android, whose dialog came with
  /// the first launch, [explain] says so and offers the settings. Refused,
  /// the timer still says 时间到 in the app, and nothing asks again.
  Future<void> askOnce(VoidCallback explain) async {
    final status = await _notify.status();
    if (!status.native || status.enabled) return;
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_askedKey) ?? false) return;
    await prefs.setBool(_askedKey, true);
    if (_android) {
      explain();
    } else {
      await _notify.requestPermission();
    }
  }

  Future<bool> openSettings() => _notify.openSettings();

  Future<void> _call(String method, Map<String, Object?> args) async {
    try {
      await _channel.invokeMethod<void>(method, args);
    } on MissingPluginException {
      // No native side (tests, desktop): the card on screen is all there is.
    } on PlatformException {
      // Not set (the system refused it): the card on screen still says it.
    }
  }
}
