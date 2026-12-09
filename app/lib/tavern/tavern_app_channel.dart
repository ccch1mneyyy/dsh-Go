// 酒馆 on DeepSeek's own channel with no key there, while the app already talks to a third-party
// model: that provider (自定义渠道) becomes a tavern channel, key and all — the same copy 添加渠道 ›
// 从 App 复制 makes — and the tavern uses it. Nobody has to set a model up twice, and nobody is
// told a DeepSeek key is the only way in.

import '../state/providers_state.dart';
import 'tavern_channels.dart';
import 'tavern_settings.dart';

/// What the tavern can take from the app's [providers]: the first OpenAI-compatible one with a
/// model whose key the phone keeps in [keys] (by provider id), or that needs none. Null when none
/// can serve it.
({TavernChannel channel, String key})? tavernChannelFromApp(
  List<CustomProvider> providers,
  Map<String, String> keys, {
  required String id,
}) {
  for (final p in providers) {
    if (p.api != ProviderApi.openaiCompletions || p.baseUrl.trim().isEmpty || p.models.isEmpty) continue;
    if (tavernBaseUrlProblem(p.baseUrl.trim()) != null) continue;
    final key = keys[p.id]?.trim() ?? '';
    // A route with a key reference the phone has no copy of: only the engine could call it.
    if (key.isEmpty && (p.apiKeyEnv?.isNotEmpty ?? false)) continue;
    return (
      channel: TavernChannel(
        id: id,
        name: p.displayName.trim().isEmpty ? p.host : p.displayName.trim(),
        baseUrl: p.baseUrl.trim(),
        model: p.models.first.id,
        headers: p.headers,
      ),
      key: key,
    );
  }
  return null;
}

/// Puts the tavern on an app provider's channel when [settings] needs a key it lacks: a channel
/// copied before (same endpoint and model) is picked again, otherwise the copy is added with the
/// phone's key. The channel's name, or null when there was nothing to take.
Future<String?> adoptTavernAppChannel(
  TavernSettingsController controller,
  TavernSettings settings,
  List<CustomProvider> providers,
  Map<String, String> keys,
) async {
  final found = tavernChannelFromApp(providers, keys, id: 'c${DateTime.now().microsecondsSinceEpoch}');
  if (found == null) return null;
  final (:channel, :key) = found;
  for (final c in settings.channels) {
    if (c.baseUrl == channel.baseUrl && c.model == channel.model) {
      await controller.setChannel(c.id);
      return c.name;
    }
  }
  await controller.saveChannel(channel, key: key);
  await controller.setChannel(channel.id);
  return channel.name;
}
