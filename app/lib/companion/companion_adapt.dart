// Fitting a model to her with the person's own AI (docs/design/companion.md).
//
// The stage reports what the model is (its probe: parameters with the names
// the editor gave them, expressions, motions, what the rules already linked).
// When something only judgement can settle is left — which parameter turns
// the head, which expression is shy, where the head is — the person's model
// is asked once and answers with an adapter: data only, never code. Every
// part of the answer is checked against the probe before it's written to
// `character/adapter.json`, which the stage wears at once (stage.js
// `adapter`). Nothing of the model itself is sent: names and numbers only.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'companion_adapt_contract.dart';
import 'companion_light.dart' show CompanionUsage;
import 'companion_memory_worker.dart' show CompanionMemoryTransport;

export 'companion_adapt_contract.dart';

class CompanionAdaptError implements Exception {
  const CompanionAdaptError(this.reason);

  /// `unreadable`: the answer had no adapter in it; `empty`: nothing usable.
  final String reason;

  @override
  String toString() => 'CompanionAdaptError($reason)';
}

/// Asks her own model — [transport] is the route she already talks with (her
/// Host's selected provider, or the phone's key route when she has no session),
/// so a fitting is never sent to a key the person did not choose — and checks
/// its answer. Throws the transport's `CompanionAuxiliaryError` for the
/// request, [CompanionAdaptError] for an answer that can't be used.
Future<Map<String, Object?>> companionAdaptAsk({
  required CompanionMemoryTransport transport,
  required CompanionProbe probe,
  String? note,
  Map<String, Object?>? current,
  CompanionAdaptEvidence evidence = const CompanionAdaptEvidence(),
  void Function()? onSent,
  void Function(CompanionUsage usage)? onUsage,
  void Function(Map<String, Object?> usage, {required bool partial})? onUsageSettled,
  Future<void>? cancelled,
}) async {
  // A Host keeps request IDs across app launches, even when the wall clock repeats.
  final random = Random.secure();
  final nonce = List.generate(16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  // A text-only round: the Host serves it with the model it has selected, and
  // its auxiliary route accepts only the memory kinds, which a plain ask is.
  final reply = await transport.call(
    requestId: 'adapt-$nonce',
    category: 'followup',
    system: companionAdaptSystem,
    input: companionAdaptRequest(probe, note: note, current: current, evidence: evidence),
    maxTokens: 3000,
    cancelled: cancelled ?? Completer<void>().future,
    onDispatchUncertain: () {},
    onSent: onSent ?? () {},
    onUsage: (raw) {
      final usage = CompanionUsage.fromReceipt(raw);
      onUsage?.call(usage);
      onUsageSettled?.call(usage.telemetry, partial: !usage.complete);
    },
  );
  final answer = companionAdaptJson(reply.text);
  if (answer == null) throw const CompanionAdaptError('unreadable');
  final (:adapter, dropped: _) = companionAdapterCheck(answer, probe, evidence: evidence);
  if (companionAdapterEmpty(adapter)) throw const CompanionAdaptError('empty');
  return adapter;
}

/// `character/adapter.json` of the pack at [pack].
File companionAdapterFile(Directory pack) => File('${pack.path}/character/adapter.json');

Future<Map<String, Object?>?> companionAdapterRead(Directory pack) async {
  try {
    final decoded = jsonDecode(await companionAdapterFile(pack).readAsString());
    return decoded is Map ? decoded.cast<String, Object?>() : null;
  } on Object {
    return null;
  }
}

/// Writes [adapter] for the model at [probe] (with its moc3's fingerprint,
/// so it can be matched to the same model later).
Future<void> companionAdapterWrite(Directory pack, CompanionProbe probe, Map<String, Object?> adapter) async {
  final file = companionAdapterFile(pack);
  final fingerprint = await companionMocFingerprint(pack, probe);
  final temp = File('${file.path}.part');
  await temp.writeAsString(jsonEncode({...adapter, 'moc': ?fingerprint}), flush: true);
  await temp.rename(file.path);
}

Future<void> companionAdapterRemove(Directory pack) async {
  final file = companionAdapterFile(pack);
  if (await file.exists()) await file.delete();
}

/// The moc3's sha256, or null when it can't be read.
Future<String?> companionMocFingerprint(Directory pack, CompanionProbe probe) async {
  if (probe.moc.isEmpty || probe.moc.split('/').contains('..')) return null;
  try {
    return (await sha256.bind(File('${pack.path}/character/${probe.moc}').openRead()).first).toString();
  } on Object {
    return null;
  }
}

/// Whether the person has said yes to a fitting once (an offer, or the menu):
/// until then nothing goes out on its own.
const _consentKey = 'companion_adapt_consented';

Future<bool> companionAdaptConsented() async {
  try {
    return (await SharedPreferences.getInstance()).getBool(_consentKey) ?? false;
  } on Object {
    return false;
  }
}

Future<void> companionAdaptSetConsented(bool yes) async =>
    (await SharedPreferences.getInstance()).setBool(_consentKey, yes);

/// Whether models are fitted on their own when they arrive (on unless turned off).
const _autoKey = 'companion_adapt_auto';

Future<bool> companionAdaptAuto() async {
  try {
    return (await SharedPreferences.getInstance()).getBool(_autoKey) ?? true;
  } on Object {
    return true;
  }
}

Future<void> companionAdaptSetAuto(bool on) async => (await SharedPreferences.getInstance()).setBool(_autoKey, on);

/// An automatic try happens once per model, whatever came of it.
String _triedKey(String fingerprint) => 'companion_adapt_tried_$fingerprint';

Future<bool> companionAdaptTried(String fingerprint) async {
  try {
    return (await SharedPreferences.getInstance()).getBool(_triedKey(fingerprint)) ?? false;
  } on Object {
    return false;
  }
}

Future<void> companionAdaptMarkTried(String fingerprint) async {
  try {
    await (await SharedPreferences.getInstance()).setBool(_triedKey(fingerprint), true);
  } on Object {
    // Then it may try again next time.
  }
}
