import 'errors.dart';
import 'json.dart';
import 'plugins_api.dart' show compareSemver;
import 'session_api.dart';

// HTTP does not announce the release in its ready frame. Remember only the
// argument schema, never the directory or selected host of a Session.
final _locations = Expando<bool>();

final _drive = RegExp(r'^[A-Za-z]:[/\\]');
bool _windows(String path) => path.startsWith(r'\\') || _drive.hasMatch(path);
bool _absolute(String path) => path.startsWith('/') || _windows(path);

String _resolve(String cwd, String path) {
  if (_absolute(path)) return path;
  if (path.isEmpty || path == '.') return cwd;
  final windows = _windows(cwd);
  final separator = windows ? r'\' : '/';
  final prefix = cwd.endsWith('/') || cwd.endsWith(separator) ? cwd : '$cwd$separator';
  return prefix + (windows ? path.replaceAll('/', separator) : path);
}

extension WorkspaceLocationApi on DshClient {
  bool get usesWorkspaceLocations {
    final version = carrier.hostVersion;
    return _locations[this] == true || (version != null && compareSemver(version, '0.4.0-rc.1') >= 0);
  }

  // Only retry a pre-dispatch descriptor mismatch. In particular, a host
  // authorization or filesystem failure must never select a different target.
  bool needsWorkspaceLocation(String endpoint, Object error) {
    if (error is! DshRemoteException ||
        error.code != 'gateway/arguments-invalid' ||
        error.details['endpoint'] != endpoint ||
        !error.message.contains('missing "location"') ||
        !error.message.contains('unexpected "path"')) {
      return false;
    }
    _locations[this] = true;
    return true;
  }

  // Mirror the official client's executionDirectory. The Gateway verifies
  // the selected host and directory against workspaceFileScopeId.
  Future<JsonMap> workspaceLocation(String sessionId, String path) async {
    final values = (await projections(sessionId))?.values;
    final host = values?['workingDirectoryHost'];
    final hostId = asString(asMap(host)?['id']);
    final cwd = host == null ? asString(values?['workingDirectory']) : asString(asMap(host)?['cwd']);
    if ((host != null && (hostId == null || hostId.isEmpty)) || cwd == null || !_absolute(cwd)) {
      throw const DshRemoteException('workspace-file/host-unavailable', 'Cannot resolve the Session working directory');
    }
    return {
      'workspaceFileScopeId': sessionId,
      'location': {'path': _resolve(cwd, path), 'hostId': ?hostId},
    };
  }

  Future<({JsonMap target, Object? value})> workspaceRead(
    String endpoint,
    String sessionId,
    String path, [
    JsonMap params = const {},
  ]) async {
    if (!usesWorkspaceLocations) {
      final target = {'workspaceFileScopeId': sessionId, 'path': path};
      try {
        return (target: target, value: await rpc.call(endpoint, {...target, ...params}));
      } catch (error) {
        if (!needsWorkspaceLocation(endpoint, error)) rethrow;
      }
    }
    final target = await workspaceLocation(sessionId, path);
    return (target: target, value: await rpc.call(endpoint, {...target, ...params}));
  }
}
