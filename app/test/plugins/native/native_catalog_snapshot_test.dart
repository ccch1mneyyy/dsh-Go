import 'dart:async';

import 'package:dsh_app/plugins/native/native_state.dart';
import 'package:dsh_app/state/plugins_state.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _Controlled implements NativeBridge {
  final requests = <({DshGoCaps caps, DshGoContributions? previous, Completer<DshGoContributions?> reply})>[];
  @override
  Future<DshGoContributions?> contributions(DshGoCaps caps, {DshGoContributions? previous}) {
    final reply = Completer<DshGoContributions?>();
    requests.add((caps: caps, previous: previous, reply: reply));
    return reply.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Bundles extends InstalledPluginsController {
  @override
  Future<List<PluginBundle>?> build() async => const [];
}

class _Locale extends Notifier<String> {
  @override
  String build() => 'en';
  void change(String locale) => state = locale;
}

final _locale = NotifierProvider<_Locale, String>(_Locale.new);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  DshGoContributions snapshot(String rev) => DshGoContributions.fromJson({'v': 1, 'rev': rev, 'plugins': []})!;

  test('a superseded response cannot become the validator, or a fallback for different capabilities', () async {
    final bridge = _Controlled();
    final container = ProviderContainer(
      overrides: [
        nativeBridgeProvider.overrideWithValue(bridge),
        nativeCapsProvider.overrideWith((ref) => DshGoCaps(locale: ref.watch(_locale))),
        installedPluginsProvider.overrideWith(_Bundles.new),
      ],
    );
    addTearDown(container.dispose);
    await container.read(installedPluginsProvider.future);
    container.listen(nativeRawContributionsProvider, (_, _) {});
    expect(bridge.requests, hasLength(1));

    container.invalidate(nativeRawContributionsProvider);
    final newest = container.read(nativeRawContributionsProvider.future);
    expect(bridge.requests, hasLength(2));
    final current = snapshot('new');
    bridge.requests[1].reply.complete(current);
    expect(await newest, same(current));
    bridge.requests.first.reply.complete(snapshot('old'));
    await Future<void>.delayed(Duration.zero);

    container.invalidate(nativeRawContributionsProvider);
    final third = container.read(nativeRawContributionsProvider.future);
    final request = bridge.requests.last;
    request.reply.completeError(const DshTransportException('offline'));
    expect(request.previous, same(current), reason: 'late obsolete response cannot overwrite the current ETag');
    expect(await third, same(current), reason: 'same-capability offline refresh may reuse the snapshot');

    container.read(_locale.notifier).change('ja');
    final fourth = container.read(nativeRawContributionsProvider.future);
    expect(bridge.requests.last.previous, isNull);
    bridge.requests.last.reply.completeError(const DshTransportException('offline'));
    expect(await fourth, isNull, reason: 'no validated snapshot exists for this locale');
  });
}
