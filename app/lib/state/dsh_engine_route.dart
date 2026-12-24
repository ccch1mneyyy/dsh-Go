/// The public ID used by the ACP DSH wrapper.
const acpDshBackendId = 'acp:dsh';

/// Identity is the advertised backend ID, never the translated display label.
/// The preference and session layers still operate on the exact chosen ID.
enum DshEngineRoute {
  native(null),
  acp(acpDshBackendId),
  remote('dsh');

  const DshEngineRoute(this.backendId);
  final String? backendId;

  static bool isAlias(String id) => id == remote.backendId || id == acp.backendId;

  /// The native choice also represents the existing default/installation row
  /// when neither a native web service nor a DSH backend was detected.
  static DshEngineRoute resolve(bool hasNative, Iterable<String> installed) {
    if (hasNative) return native;
    var fallback = native;
    for (final id in installed) {
      if (id == acp.backendId) return acp;
      if (id == remote.backendId) fallback = remote;
    }
    return fallback;
  }

  bool shows(String id) => !isAlias(id) || id == backendId;
}
