import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Result of one non-interactive remote command.
class RemoteExecResult {
  const RemoteExecResult(this.exitCode, this.stdout, this.stderr);

  final int? exitCode;
  final String stdout;
  final String stderr;

  bool get ok => exitCode == 0;
}

/// Something that can run a POSIX `sh` script on the remote: the SSH
/// session in production, a local `sh` in tests.
abstract class RemoteShell {
  /// Runs POSIX [script] with the account's login environment, or in a
  /// login Git Bash on a Windows host.
  Future<RemoteExecResult> run(String script, {Duration timeout = const Duration(seconds: 30)});
}

/// SSH can finish a startup script before a background child releases the
/// session. Ordinary commands keep the full drain-and-exit contract of run.
abstract interface class RemoteBootstrapShell implements RemoteShell {
  Future<RemoteExecResult> runBootstrap(String script, {required Duration timeout});
}

/// Scripts on a Windows host run in Git Bash, whose `$HOME` is an MSYS path
/// (`/c/Users/me`) that the Windows-native DSH cannot open.
abstract interface class RemotePlatformShell implements RemoteShell {
  bool get windowsHost;
}

/// A URL query value ends at a query separator, fragment or whitespace.
String redactRemoteTokens(String text) => text.replaceAll(RegExp(r'token=[^\s&#]+', caseSensitive: false), 'token=•••');

/// Single-quotes [value] for POSIX sh.
String shQuote(String value) => "'${value.replaceAll("'", r"'\''")}'";

// SSH first passes the command to the account's own shell. Unlike POSIX
// shells, fish interprets backslash-backslash and backslash-quote in single quotes.
String _accountWord(String value) {
  final escaped = value.replaceAllMapped(RegExp(r"['\\]"), (match) => "'\\${match[0]}'");
  return "'$escaped'";
}

/// Load startup files with their owner's shell; interpret only our script
/// with sh. In particular a bash login profile is not necessarily dash code.
/// Keep stdin available for uploads, and leave profile exit handlers intact.
String loginShell(String script) {
  const launch = r'''case "${SHELL-}" in
  /*/bash|/*/zsh|/*/fish|/*/ksh)
    if [ -f "$SHELL" ] && [ -x "$SHELL" ]; then
      DSHAPP_POSIX_SH=$(command -v sh) || exit 127
      case "$DSHAPP_POSIX_SH" in /*) ;; *) DSHAPP_POSIX_SH="$PWD/$DSHAPP_POSIX_SH";; esac
      export DSHAPP_POSIX_SH
      exec "$SHELL" -lc '"$DSHAPP_POSIX_SH" -c '"$1"
    fi ;;
esac
exec sh -c "exec sh -lc $1"''';
  // One shell word, already quoted for either login path. The fallback
  // runs the original login sh with the original body, not a child of it.
  final scriptWord = _accountWord(script);
  return 'sh -c ${_accountWord(launch)} sh ${_accountWord(scriptWord)}';
}

/// Runs scripts with the local `/bin/sh` (tests, and a "remote" that is this
/// machine).
class LocalProcessShell implements RemoteShell {
  LocalProcessShell({this.environment, this.workingDirectory});

  final Map<String, String>? environment;
  final String? workingDirectory;

  @override
  Future<RemoteExecResult> run(String script, {Duration timeout = const Duration(seconds: 30)}) async {
    final process = await Process.start(
      '/bin/sh',
      ['-c', script],
      environment: environment,
      workingDirectory: workingDirectory,
    );
    final out = process.stdout.transform(utf8.decoder).join();
    final err = process.stderr.transform(utf8.decoder).join();
    final code = await process.exitCode.timeout(
      timeout,
      onTimeout: () {
        process.kill();
        return -1;
      },
    );
    return RemoteExecResult(code, await out, await err);
  }
}
