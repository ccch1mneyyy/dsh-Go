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

/// The launcher refused a managed-state namespace change before the body.
const managedHomeConflict =
    'DSHAPP managed-home-conflict: login profile changed HOME; existing managed state must be reconciled before reconnecting.';

bool isManagedHomeConflict(RemoteExecResult result) =>
    result.exitCode == 65 && const LineSplitter().convert(result.stderr).contains(managedHomeConflict);

/// Single-quotes [value] for POSIX sh.
String shQuote(String value) => "'${value.replaceAll("'", r"'\''")}'";

// SSH first passes the command to the account's own shell. Unlike POSIX
// shells, fish interprets backslash-backslash and backslash-quote in single quotes.
String _accountWord(String value) {
  final escaped = value.replaceAllMapped(RegExp(r"['\\]"), (match) => "'\\${match[0]}'");
  return "'$escaped'";
}

// The SSH account shell may be csh/tcsh, where a literal newline in a
// quoted word terminates the command. Pass only single-line POSIX printf
// escapes; the first sh decodes the original bytes without consuming stdin.
// Other printable characters remain literal to keep long exec commands small.
String _wireWord(String value) {
  final encoded = value.runes.map((rune) {
    if (rune < 32 || rune == 39 || rune == 92 || rune == 33 || rune == 127) {
      return r'\0' + rune.toRadixString(8).padLeft(3, '0');
    }
    return String.fromCharCode(rune);
  }).join();
  return "'$encoded'";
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
      DSHAPP_ACCOUNT_HOME=${HOME-}
      export DSHAPP_POSIX_SH DSHAPP_ACCOUNT_HOME
      exec "$SHELL" -lc '"$DSHAPP_POSIX_SH" -c '"$1"
    fi ;;
esac
unset DSHAPP_ACCOUNT_HOME
exec sh -c "exec sh -lc $1"''';
  // One shell word, already quoted for either login path. The fallback
  // runs the original login sh with the original body, not a child of it.
  const verifyHome =
      r'''
if [ -n "${DSHAPP_ACCOUNT_HOME-}" ] && [ "${HOME-}" != "$DSHAPP_ACCOUNT_HOME" ]; then
  oldPhysical=$(cd -P "$DSHAPP_ACCOUNT_HOME" 2>/dev/null && pwd -P)
  newPhysical=$(cd -P "${HOME-}" 2>/dev/null && pwd -P)
  if [ -z "$oldPhysical" ] || [ "$oldPhysical" != "$newPhysical" ]; then
    for managed in "$DSHAPP_ACCOUNT_HOME/.dsh-app-remote" "$DSHAPP_ACCOUNT_HOME/.dsh-go/host" "$DSHAPP_ACCOUNT_HOME/.dsh-go/agents"; do
      if [ -e "$managed" ] || [ -L "$managed" ]; then
        printf '%s\n' '''
      "'$managedHomeConflict'"
      r''' >&2
        exit 65
      fi
    done
  fi
fi
unset DSHAPP_ACCOUNT_HOME
''';
  final scriptWord = _accountWord('$verifyHome\n$script');
  // Append a sentinel so command substitution preserves trailing newlines.
  const decode = r'a=$(printf "%b" "$1"; printf .); b=$(printf "%b" "$2"; printf .); exec sh -c "${a%.}" sh "${b%.}"';
  return "sh -c '$decode' sh ${_wireWord(launch)} ${_wireWord(scriptWord)}";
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
