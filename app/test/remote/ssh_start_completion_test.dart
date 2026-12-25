import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
// These two pinned dependency internals drive its real session and channel
// without a network server; the application only uses the public API.
// ignore: implementation_imports
import 'package:dartssh2/src/message/msg_channel.dart';
// ignore: implementation_imports
import 'package:dartssh2/src/ssh_channel.dart';
import 'package:dsh_app/remote/link_status.dart';
import 'package:dsh_app/remote/ssh/agent_host_link.dart';
import 'package:dsh_app/remote/ssh/remote_bootstrap.dart';
import 'package:dsh_app/remote/ssh/remote_shell.dart';
import 'package:dsh_app/remote/ssh/ssh_transport.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _MemorySocket extends SSHSocket {
  _MemorySocket() {
    outgoing.stream.listen((_) {});
  }

  final incoming = StreamController<Uint8List>();
  final outgoing = StreamController<List<int>>();
  final _closed = Completer<void>();

  @override
  Stream<Uint8List> get stream => incoming.stream;
  @override
  StreamSink<List<int>> get sink => outgoing.sink;
  @override
  Future<void> get done => _closed.future;

  @override
  Future<void> close() {
    if (_closed.isCompleted) return done;
    _closed.complete();
    if (!incoming.isClosed) unawaited(incoming.close());
    if (!outgoing.isClosed) unawaited(outgoing.close());
    return done;
  }

  @override
  void destroy() => unawaited(close());
}

class _Session {
  _Session() {
    controller = SSHChannelController(
      localId: 0,
      remoteId: 0,
      localMaximumPacketSize: 32768,
      remoteMaximumPacketSize: 32768,
      localInitialWindowSize: 1 << 20,
      remoteInitialWindowSize: 1 << 20,
      sendMessage: sent.add,
    );
    session = SSHSession(controller.channel);
  }

  final sent = <Object>[];
  late final SSHChannelController controller;
  late final SSHSession session;

  int get closeRequests => sent.whereType<SSH_Message_Channel_Close>().length;

  void bytes(List<int> data, {bool stderr = false}) {
    final bytes = Uint8List.fromList(data);
    controller.handleMessage(
      stderr
          ? SSH_Message_Channel_Extended_Data(recipientChannel: 0, dataTypeCode: 1, data: bytes)
          : SSH_Message_Channel_Data(recipientChannel: 0, data: bytes),
    );
  }

  void text(String data, {bool stderr = false}) => bytes(utf8.encode(data), stderr: stderr);

  void exitStatus(int status) =>
      controller.handleMessage(SSH_Message_Channel_Request.exitStatus(recipientChannel: 0, exitStatus: status));

  void finish(int status) {
    exitStatus(status);
    controller.handleMessage(SSH_Message_Channel_EOF(recipientChannel: 0));
    controller.handleMessage(SSH_Message_Channel_Close(recipientChannel: 0));
  }

  void destroy() => session.channel.destroy();
}

class _Execution {
  _Execution(this.command);

  final String command;
  final channel = _Session();
  final pending = Completer<SSHSession>();

  // The original implementation has no frame. Keeping a synthetic marker in
  // that case lets the same test reach its old runWithResult wait, not a
  // missing-method or parsing failure. A Windows host gets the script on stdin.
  String get marker =>
      RegExp(r'DSHAPP_DONE_[0-9a-f]{32}').firstMatch('$command\n$script')?.group(0) ?? 'DSHAPP_DONE_BASELINE';

  /// Everything written to the command's stdin.
  String get stdin => ascii.decode([
    for (final message in channel.sent.whereType<SSH_Message_Channel_Data>()) ...message.data,
  ]);

  bool get stdinClosed => channel.sent.whereType<SSH_Message_Channel_EOF>().isNotEmpty;

  /// The script Git Bash decodes from [stdin] on a Windows host.
  String get script => utf8.decode(base64.decode(stdin.trim()));

  String frame({bool stderr = false, int status = 0}) => '\n$marker ${stderr ? 'stderr' : 'stdout'} $status\n';

  void frames({int status = 0}) {
    channel.text(frame(status: status));
    channel.text(frame(stderr: true, status: status), stderr: true);
  }
}

// runWithResult is inherited unchanged, so the baseline exercises the actual
// dependency's original drain-and-done wait. Only opening the session is faked.
class _Client extends SSHClient {
  _Client({this.holdExecute = false, this.banner})
    : super(
        _MemorySocket(),
        username: 'synthetic-test',
        onVerifyHostKey: (_, _) => false,
        keepAliveInterval: null,
        handshakeTimeout: null,
        authTimeout: null,
      ) {
    unawaited(authenticated.then<void>((_) {}, onError: (Object _) {}));
    unawaited(done.then<void>((_) {}, onError: (Object _) {}));
  }

  final bool holdExecute;
  final String? banner;
  final executions = <_Execution>[];

  @override
  String? get remoteVersion => banner;

  @override
  Future<SSHSession> execute(String command, {SSHPtyConfig? pty, SSHX11Config? x11, Map<String, String>? environment}) {
    expect(pty, isNull);
    final execution = _Execution(command);
    executions.add(execution);
    if (!holdExecute) execution.pending.complete(execution.channel.session);
    return execution.pending.future;
  }
}

class _Outcome<T> {
  _Outcome(Future<T> future) {
    unawaited(
      future.then<void>(
        (result) {
          value = result;
          settled = true;
        },
        onError: (Object cause) {
          error = cause;
          settled = true;
        },
      ),
    );
  }

  T? value;
  Object? error;
  bool settled = false;
}

class _Harness {
  _Harness({bool holdExecute = false, String? banner}) : client = _Client(holdExecute: holdExecute, banner: banner) {
    transport = DartSshTransport.fromClient(client);
    bootstrap = RemoteDshBootstrap(transport, startTimeout: const Duration(seconds: 5));
  }

  final _Client client;
  late final DartSshTransport transport;
  late final RemoteDshBootstrap bootstrap;

  _Execution get execution => client.executions.single;

  Future<void> dispose() async {
    for (final execution in client.executions) {
      if (!execution.pending.isCompleted) execution.pending.complete(execution.channel.session);
      execution.channel.destroy();
    }
    await client.close();
  }
}

Future<void> _using(
  WidgetTester tester,
  Future<void> Function(_Harness) body, {
  bool holdExecute = false,
  String? banner,
}) async {
  final harness = _Harness(holdExecute: holdExecute, banner: banner);
  try {
    await body(harness);
  } finally {
    await harness.dispose();
    await tester.pump();
  }
}

// An isolated SSH account, not the developer machine's shell startup files.
Map<String, String> _loginEnvironment(Directory home, String shell) => {
  'HOME': home.path,
  'SHELL': shell,
  'ZDOTDIR': home.path,
  'XDG_CONFIG_HOME': '${home.path}/.config',
  'PATH': Platform.environment['PATH'] ?? '/usr/bin:/bin',
  'LC_ALL': 'C',
};

const _url = 'DSHAPP url http://127.0.0.1:43123/?token=synthetic-full-token\n';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('startup completes after its two output frames without remote EOF', (tester) async {
    await _using(tester, (h) async {
      final result = _Outcome(h.bootstrap.start());
      await tester.pump();
      h.execution.channel.text('DSHAPP home /synthetic\nDSHAPP started 42\n$_url');
      h.execution.frames();
      await tester.pump();
      expect(result.value?.port, 43123);
      expect(result.value?.token, 'synthetic-full-token');
      expect(result.value?.pid, 42);
      expect(result.value?.home, '/synthetic');
      expect(result.error, isNull);
      expect(h.execution.channel.closeRequests, 1);
      expect(h.client.isClosed, isFalse);
    });
  });

  testWidgets('split UTF-8, URL and frames wait for the last stderr frame', (tester) async {
    await _using(tester, (h) async {
      final result = _Outcome(h.bootstrap.start());
      await tester.pump();
      for (final byte in utf8.encode('DSHAPP home /家/测试\nDSHAPP url http://127.0.0.1:43123/?token=synthetic-')) {
        h.execution.channel.bytes([byte]);
      }
      await tester.pump();
      expect(result.settled, isFalse);
      h.execution.channel.text('full-token\n');
      for (final byte in utf8.encode(h.execution.frame())) {
        h.execution.channel.bytes([byte]);
      }
      h.execution.channel.text('late stderr 完整\n', stderr: true);
      await tester.pump();
      expect(result.settled, isFalse);
      final frame = h.execution.frame(stderr: true);
      h.execution.channel.text(frame.substring(0, frame.length - 1), stderr: true);
      await tester.pump();
      expect(result.settled, isFalse);
      h.execution.channel.text('\n', stderr: true);
      await tester.pump();
      expect(result.value?.token, 'synthetic-full-token');
      expect(result.value?.home, '/家/测试');
      expect(result.error, isNull);
    });
  });

  for (final terminal in ['exited', 'timeout']) {
    testWidgets('$terminal is not terminal until its complete log tail arrives', (tester) async {
      await _using(tester, (h) async {
        final result = _Outcome(h.bootstrap.start());
        await tester.pump();
        h.execution.channel.text('DSHAPP $terminal\nDSHAPP log first failure\n');
        await tester.pump();
        expect(result.settled, isFalse);
        h.execution.channel.text('DSHAPP log final failure token=synthetic-secret\n');
        h.execution.frames(status: 1);
        await tester.pump();
        expect(result.error, isA<HostLinkError>());
        final error = result.error! as HostLinkError;
        expect(error.kind, terminal == 'timeout' ? HostLinkErrorKind.dshTimeout : HostLinkErrorKind.dshStartFailed);
        expect(error.detail, contains('first failure'));
        expect(error.detail, contains('final failure'));
        expect(error.detail, isNot(contains('synthetic-secret')));
        expect(h.execution.channel.closeRequests, 1);
      });
    });
  }

  testWidgets('a stderr marker on stdout does not count as stderr completion', (tester) async {
    await _using(tester, (h) async {
      final result = _Outcome(h.bootstrap.start());
      await tester.pump();
      h.execution.channel.text(_url);
      h.execution.channel.text(h.execution.frame());
      h.execution.channel.text(h.execution.frame(stderr: true));
      await tester.pump();
      expect(result.settled, isFalse);
      expect(h.execution.channel.closeRequests, 0);
      h.execution.channel.finish(0);
      await tester.pump();
      expect(result.value?.token, 'synthetic-full-token');
    });
  });

  testWidgets('merged stderr diagnostics after a stdout frame survive the EOF fallback', (tester) async {
    await _using(tester, (h) async {
      final result = _Outcome(h.bootstrap.start());
      await tester.pump();
      h.execution.channel.text('DSHAPP exited\nDSHAPP log first failure\n');
      h.execution.channel.text(h.execution.frame(status: 1));
      await tester.pump();
      expect(result.settled, isFalse);
      h.execution.channel.text('DSHAPP log final merged failure\n');
      h.execution.channel.text(h.execution.frame(stderr: true, status: 1));
      h.execution.channel.finish(1);
      await tester.pump();
      expect(result.error, isA<HostLinkError>());
      final error = result.error! as HostLinkError;
      expect(error.kind, HostLinkErrorKind.dshStartFailed);
      expect(error.detail, contains('first failure'));
      expect(error.detail, contains('final merged failure'));
    });
  });

  testWidgets('timeout retains both diagnostic streams and redacts a whole query token', (tester) async {
    await _using(tester, (h) async {
      final result = _Outcome(h.bootstrap.start());
      await tester.pump();
      h.execution.channel.text('DSHAPP home /synthetic\nDSHAPP started 42\n');
      h.execution.channel.text('partial http://127.0.0.1:43123/?token=ab+SECRET/');
      h.execution.channel.text('TAIL%2B&next=safe\n');
      h.execution.channel.text('stderr failure token=cd/SECRET+TAIL\n', stderr: true);
      h.execution.channel.text('DEEPSEEK_API_KEY=sk-synthetic-key-value\n', stderr: true);
      await tester.pump();
      await tester.pump(const Duration(seconds: 25));
      expect(result.error, isA<HostLinkError>());
      final error = result.error! as HostLinkError;
      expect(error.kind, HostLinkErrorKind.unreachable);
      expect(error.retryable, isTrue);
      expect(error.detail, contains('DSHAPP started 42'));
      expect(error.detail, contains('stderr failure'));
      expect(error.detail, contains('next=safe'));
      expect(error.detail, isNot(contains('SECRET')));
      expect(error.detail, isNot(contains('TAIL')));
      expect(error.detail, isNot(contains('sk-synthetic-key-value')));
      expect(h.execution.channel.closeRequests, 1);
      expect(h.client.isClosed, isFalse);
    });
  });

  testWidgets('diagnostics redact before retaining only their bounded tail', (tester) async {
    await _using(tester, (h) async {
      final result = _Outcome(h.bootstrap.start());
      await tester.pump();
      h.execution.channel.text('old header\n${List.filled(20, 'ordinary-' * 70).join('\n')}\n');
      h.execution.channel.text('token=${'SYNTHETIC_SECRET_' * 700}\nlast useful failure\n');
      await tester.pump();
      await tester.pump(const Duration(seconds: 25));
      expect(result.error, isA<HostLinkError>());
      final detail = (result.error! as HostLinkError).detail!;
      expect(detail, contains('last useful failure'));
      expect(detail, contains('…'));
      expect(detail, isNot(contains('old header')));
      expect(detail, isNot(contains('SYNTHETIC_SECRET')));
      expect(detail.length, lessThan(4200));
    });
  });

  testWidgets('the same deadline covers execute and destroys a late returned session', (tester) async {
    await _using(tester, (h) async {
      final result = _Outcome(h.bootstrap.start());
      await tester.pump(const Duration(seconds: 25));
      expect(result.error, isA<HostLinkError>());
      expect(h.execution.channel.closeRequests, 0);
      h.execution.pending.complete(h.execution.channel.session);
      await tester.pump();
      expect(h.execution.channel.closeRequests, 1);
      expect(h.client.isClosed, isFalse);
    }, holdExecute: true);
  });

  testWidgets('an execute error arriving after the deadline is consumed', (tester) async {
    await _using(tester, (h) async {
      final result = _Outcome(h.bootstrap.start());
      await tester.pump(const Duration(seconds: 25));
      expect(result.error, isA<HostLinkError>());
      h.execution.pending.completeError(SSHChannelRequestError('late synthetic refusal'));
      await tester.pump();
      expect(tester.takeException(), isNull);
    }, holdExecute: true);
  });

  testWidgets('exit status alone cannot discard output that follows it', (tester) async {
    await _using(tester, (h) async {
      final result = _Outcome(h.bootstrap.start());
      await tester.pump();
      h.execution.channel.exitStatus(1);
      await tester.pump();
      expect(result.settled, isFalse);
      h.execution.channel.text('DSHAPP exited\nDSHAPP log buffered final failure\n');
      h.execution.channel.finish(1);
      await tester.pump();
      expect(result.error, isA<HostLinkError>());
      expect((result.error! as HostLinkError).detail, contains('buffered final failure'));
    });
  });

  testWidgets('a shell missing before the trap still uses its normal error classification', (tester) async {
    await _using(tester, (h) async {
      final result = _Outcome(h.bootstrap.start());
      await tester.pump();
      h.execution.channel.text('sh: command not found\n', stderr: true);
      h.execution.channel.finish(127);
      await tester.pump();
      expect(result.error, isA<HostLinkError>());
      expect((result.error! as HostLinkError).kind, HostLinkErrorKind.noShell);
    });
  });

  for (final exitCode in [0, 70]) {
    test(
      'the real POSIX trap preserves exit $exitCode and follows both outputs',
      skip: Platform.isWindows ? 'needs /bin/sh' : false,
      () async {
        final home = Directory.systemTemp.createTempSync('dsh-start-completion-');
        final h = _Harness();
        try {
          final badHome = File('${home.path}/not-a-directory')..writeAsStringSync('synthetic');
          // The synthetic launch writes its URL synchronously before the
          // background no-op. Neither path needs the script's sleep loop.
          final bootstrap = RemoteDshBootstrap(
            h.transport,
            launchCommand:
                "printf '%s\\n' ${shQuote('dsh web: http://127.0.0.1:43123/?token=synthetic-shell-token')} "
                r'> "$D/web.log"; :',
            environment: {'HOME': exitCode == 0 ? home.path : badHome.path},
            startTimeout: const Duration(seconds: 5),
          );
          final result = _Outcome(bootstrap.start());
          // Exercise the complete wire command, with the login profile's own
          // EXIT trap outside the app's stdout/stderr completion frames.
          final outerTrap = shQuote(r'_outer_status=$?; printf "OUTER_EXIT %s\n" "$_outer_status"');
          File('${home.path}/.profile').writeAsStringSync('trap $outerTrap 0\n');
          final ran = await Process.run(
            '/bin/sh',
            ['-c', h.execution.command],
            environment: _loginEnvironment(home, '/bin/sh'),
            includeParentEnvironment: false,
          );
          expect(ran.exitCode, exitCode);
          expect(ran.stdout, contains(h.execution.frame(status: exitCode)));
          expect(ran.stdout, endsWith('OUTER_EXIT $exitCode\n'));
          expect(ran.stderr, endsWith(h.execution.frame(stderr: true, status: exitCode)));
          if (exitCode == 0) {
            expect(ran.stdout, contains('DSHAPP url dsh web: http://127.0.0.1:43123/?token=synthetic-shell-token\n'));
          } else {
            expect(ran.stdout, contains('DSHAPP nodir\n'));
            expect(ran.stderr, contains('mkdir'));
          }
          expect(result.settled, isFalse);
        } finally {
          await h.dispose();
          home.deleteSync(recursive: true);
        }
      },
    );
  }

  final accountShells = {
    'sh': '/bin/sh',
    'bash': '/bin/bash',
    'zsh': '/bin/zsh',
    'fish': Platform.environment['DSH_TEST_FISH'] ?? '/usr/bin/fish',
    'tcsh': Platform.environment['DSH_TEST_TCSH'] ?? '/usr/bin/tcsh',
  };
  for (final shell in accountShells.entries) {
    test(
      'AgentHostLink.find reads the ${shell.key} login environment and parses the remote state',
      skip: !File(shell.value).existsSync() ? 'needs ${shell.value}' : false,
      () async {
        final home = Directory.systemTemp.createTempSync('dsh-account-profile-');
        final h = _Harness();
        final link = AgentHostLink(() async => h.transport);
        try {
          // Only the correct login profile selects the home with the installation.
          // A bash substitution in .profile reproduces the original dash error
          // before the host can print its ready marker.
          final nativeHome = Directory('${home.path}/login home')..createSync();
          for (final subdir in ['host', 'agents']) {
            Directory('${nativeHome.path}/.dsh-go/$subdir').createSync(recursive: true);
          }
          File('${nativeHome.path}/.dsh-go/host/state.json')
              .writeAsStringSync('{"current":{"id":"login-env","hash":"fixture"}}');
          File('${nativeHome.path}/.dsh-go/agents/host.json').writeAsStringSync('{}');
          const useHome = r'export HOME="$HOME/login home"';
          final profile = File('${home.path}/.profile');
          if (shell.key == 'sh' || shell.key == 'tcsh') {
            profile.writeAsStringSync(useHome);
          } else {
            profile.writeAsStringSync('${'\n' * 29}value=HOME\n${r'export HOME="${!value}/login home"'}\n');
            File('${home.path}/.bash_profile').writeAsStringSync(r'. "$HOME/.profile"');
            File('${home.path}/.zprofile').writeAsStringSync(useHome);
            final fish = File('${home.path}/.config/fish/config.fish')..createSync(recursive: true);
            fish.writeAsStringSync(r'if status is-login; set -gx HOME "$HOME/login home"; end');
          }
          final found = link.find();
          await pumpEventQueue();
          final ran = await Process.run(
            shell.value,
            ['-c', h.execution.command],
            environment: _loginEnvironment(home, shell.value),
            includeParentEnvironment: false,
          );
          h.execution.channel.text(ran.stdout as String);
          h.execution.channel.text(ran.stderr as String, stderr: true);
          h.execution.channel.finish(ran.exitCode);
          expect((await found).installed?.id, 'login-env');
          expect(ran.exitCode, 0, reason: '${ran.stderr}');
        } finally {
          await link.close();
          await h.dispose();
          home.deleteSync(recursive: true);
        }
      },
    );
    for (final exitCode in [0, 70]) {
      test(
        'the complete bootstrap command preserves exit $exitCode through ${shell.key}',
        skip: !File(shell.value).existsSync()
            ? 'needs ${shell.value} (set DSH_TEST_FISH for another fish path)'
            : false,
        () async {
          final home = Directory.systemTemp.createTempSync('dsh-login-shell-');
          final h = _Harness();
          try {
            final badHome = File('${home.path}/not-a-directory')..writeAsStringSync('synthetic');
            final bootstrap = RemoteDshBootstrap(
              h.transport,
              launchCommand:
                  "printf '%s\\n' ${shQuote('dsh web: http://127.0.0.1:43123/?token=synthetic-shell-token')} "
                  r'> "$D/web.log"; :',
              environment: {'HOME': exitCode == 0 ? home.path : badHome.path},
              startTimeout: const Duration(seconds: 5),
            );
            final result = _Outcome(bootstrap.start());
            // SSH passes the complete command to the account's shell first.
            // Do not remove its outer quoting before executing it here.
            final ran = await Process.run(
              shell.value,
              [if (shell.key == 'fish') '--no-config', '-c', h.execution.command],
              environment: _loginEnvironment(home, shell.value),
              includeParentEnvironment: false,
            );
            expect(ran.exitCode, exitCode, reason: '${ran.stderr}');
            expect(ran.stdout, endsWith(h.execution.frame(status: exitCode)));
            expect(ran.stderr, endsWith(h.execution.frame(stderr: true, status: exitCode)));
            expect(
              ran.stdout,
              contains(
                exitCode == 0
                    ? 'DSHAPP url dsh web: http://127.0.0.1:43123/?token=synthetic-shell-token\n'
                    : 'DSHAPP nodir\n',
              ),
            );
            expect(result.settled, isFalse);
          } finally {
            await h.dispose();
            home.deleteSync(recursive: true);
          }
        },
      );
    }
  }

  for (final action in ['probe', 'start', 'stop', 'find']) {
    test('managed state is not mistaken for absence when native login changes HOME ($action)', () async {
      final home = Directory.systemTemp.createTempSync('dsh-login-home-conflict-');
      final h = _Harness();
      final link = AgentHostLink(() async => h.transport);
      try {
        final old = Directory('${home.path}/.dsh-app-remote')..createSync();
        final marker = File('${old.path}/web.pid')..writeAsStringSync('synthetic-old');
        final next = Directory('${home.path}/new home')..createSync();
        File(
          '${home.path}/.bash_profile',
        ).writeAsStringSync("printf 'synthetic-profile-token=fixture-only\\n' >&2\nexport HOME=${shQuote(next.path)}");
        final bootstrap = RemoteDshBootstrap(
          h.transport,
          launchCommand:
              "printf '%s\\n' ${shQuote('dsh web: http://127.0.0.1:43123/?token=synthetic-only')} "
              r'> "$D/web.log"; :',
          startTimeout: const Duration(seconds: 3),
        );
        final outcome = _Outcome<Object?>(switch (action) {
          'probe' => bootstrap.probe(),
          'start' => bootstrap.start(),
          'stop' => bootstrap.stop().then((_) => null),
          _ => link.find(),
        });
        await pumpEventQueue();
        final ran = await Process.run(
          '/bin/bash',
          ['-c', h.execution.command],
          environment: _loginEnvironment(home, '/bin/bash'),
          includeParentEnvironment: false,
        );
        h.execution.channel.text(ran.stdout as String);
        h.execution.channel.text(ran.stderr as String, stderr: true);
        h.execution.channel.finish(ran.exitCode);
        await pumpEventQueue();
        expect(ran.exitCode, 65);
        expect(ran.stderr, contains(managedHomeConflict));
        expect(ran.stderr, contains('fixture-only'));
        expect(ran.stdout, isNot(contains('DSHAPP ready')));
        expect(outcome.settled, isTrue);
        expect(outcome.error, action == 'find' ? isA<AgentHostException>() : isA<HostLinkError>());
        expect(outcome.error.toString(), isNot(contains('fixture-only')));
        expect(outcome.error.toString(), contains(managedHomeConflict));
        expect(marker.readAsStringSync(), 'synthetic-old');
        expect(next.listSync(), isEmpty);
      } finally {
        await link.close();
        await h.dispose();
        home.deleteSync(recursive: true);
      }
    });
  }

  testWidgets('ordinary run keeps waiting for EOF and retains exact output', (tester) async {
    await _using(tester, (h) async {
      final result = _Outcome<RemoteExecResult>(h.transport.run('printf ordinary'));
      await tester.pump();
      final out = 'ordinary\n${h.execution.frame()}';
      final err = 'diagnostic\n${h.execution.frame(stderr: true)}';
      h.execution.channel.text(out);
      h.execution.channel.text(err, stderr: true);
      h.execution.channel.exitStatus(7);
      await tester.pump();
      expect(result.settled, isFalse);
      expect(h.execution.channel.closeRequests, 0);
      h.execution.channel.finish(7);
      await tester.pump();
      expect(result.value?.stdout, out);
      expect(result.value?.stderr, err);
      expect(result.value?.exitCode, 7);
    });
  });

  // #3682: cmd.exe ends a command at its first newline and the Windows command
  // line loses backslashes, so a Windows host must get no script in it.
  const windowsBanner = 'SSH-2.0-OpenSSH_for_Windows_9.5';
  final plainWindowsCommand = RegExp(r'^powershell -NoProfile -NonInteractive -EncodedCommand [A-Za-z0-9+/]+=*$');

  testWidgets('a Windows host gets one plain command and the exact script on stdin', (tester) async {
    await _using(tester, banner: windowsBanner, (h) async {
      const script = "printf 'a\\nb\\n'\nfor c in x \\\n  y; do echo \"\$c\"; done\necho '中文'\n";
      final result = _Outcome<RemoteExecResult>(h.transport.run(script));
      await tester.pump();
      expect(h.execution.command, matches(plainWindowsCommand));
      expect(h.execution.script, 'unset DSHAPP_SCRIPT\n$script\n');
      expect(h.execution.stdinClosed, isTrue);
      h.execution.channel.text('a\nb\n中文\n');
      h.execution.channel.text('warning\n', stderr: true);
      h.execution.channel.finish(3);
      await tester.pump();
      expect(result.value?.stdout, 'a\nb\n中文\n');
      expect(result.value?.stderr, 'warning\n');
      expect(result.value?.exitCode, 3);
    });
  });

  testWidgets('Windows startup takes its frames and Windows home from the script on stdin', (tester) async {
    await _using(tester, banner: windowsBanner, (h) async {
      final result = _Outcome(h.bootstrap.start());
      await tester.pump();
      expect(h.execution.command, matches(plainWindowsCommand));
      expect(h.execution.script, contains('cygpath -m "\$HOME"'));
      h.execution.channel.text('DSHAPP home C:/Users/me\nDSHAPP started 42\n$_url');
      h.execution.frames();
      await tester.pump();
      expect(result.value?.token, 'synthetic-full-token');
      expect(result.value?.home, 'C:/Users/me');
      expect(h.execution.channel.closeRequests, 1);
    });
  });

  testWidgets('a Windows host without Git Bash is told to install Git for Windows', (tester) async {
    await _using(tester, banner: windowsBanner, (h) async {
      final result = _Outcome(h.bootstrap.probe());
      await tester.pump();
      h.execution.channel.text('DSH Go found no Git Bash on this Windows host.\n', stderr: true);
      h.execution.channel.finish(127);
      await tester.pump();
      expect((result.error! as HostLinkError).kind, HostLinkErrorKind.noShell);
    });
  });

  testWidgets('Linux, macOS and Cygwin servers keep the POSIX launcher with nothing on stdin', (tester) async {
    await _using(tester, banner: 'SSH-2.0-OpenSSH_9.6p1 Ubuntu-3ubuntu13.5', (h) async {
      final result = _Outcome<RemoteExecResult>(h.transport.run('echo hi'));
      await tester.pump();
      expect(h.execution.command, loginShell('echo hi'));
      expect(h.execution.stdin, isEmpty);
      expect(h.execution.stdinClosed, isFalse);
      h.execution.channel.finish(0);
      await tester.pump();
      expect(result.value?.exitCode, 0);
    });
  });

  for (final exitCode in [0, 70]) {
    test(
      'the bash half of the Windows launcher preserves exit $exitCode and both frames',
      skip: !File('/bin/bash').existsSync() ? 'needs /bin/bash' : false,
      () async {
        final home = Directory.systemTemp.createTempSync('dsh-git-bash-');
        final h = _Harness(banner: windowsBanner);
        try {
          final badHome = File('${home.path}/not-a-directory')..writeAsStringSync('synthetic');
          final bootstrap = RemoteDshBootstrap(
            h.transport,
            launchCommand:
                "printf '%s\\n' ${shQuote('dsh web: http://127.0.0.1:43123/?token=synthetic-shell-token')} "
                r'> "$D/web.log"; :',
            environment: {'HOME': exitCode == 0 ? home.path : badHome.path},
            startTimeout: const Duration(seconds: 5),
          );
          final result = _Outcome(bootstrap.start());
          await pumpEventQueue();
          expect(h.execution.stdinClosed, isTrue);
          // What the PowerShell launcher asks Git Bash to run, without -l so
          // this machine's profile stays out. It passes stdin on unread.
          final launcher = base64.decode(h.execution.command.split(' ').last);
          final source = RegExp(r"""'-l -c "([^"]+)"'""").firstMatch(
            String.fromCharCodes([for (var i = 0; i < launcher.length; i += 2) launcher[i] | launcher[i + 1] << 8]),
          )!;
          final ran = await Process.run(
            '/bin/bash',
            ['-c', source[1]!],
            environment: {'DSHAPP_SCRIPT': h.execution.stdin.trim()},
          );
          expect(ran.exitCode, exitCode, reason: '${ran.stderr}');
          expect(ran.stdout, endsWith(h.execution.frame(status: exitCode)));
          expect(ran.stderr, endsWith(h.execution.frame(stderr: true, status: exitCode)));
          // No cygpath here: the home line falls back to $HOME.
          expect(ran.stdout, contains('DSHAPP home ${exitCode == 0 ? home.path : badHome.path}\n'));
          expect(
            ran.stdout,
            contains(
              exitCode == 0
                  ? 'DSHAPP url dsh web: http://127.0.0.1:43123/?token=synthetic-shell-token\n'
                  : 'DSHAPP nodir\n',
            ),
          );
          expect(result.settled, isFalse);
        } finally {
          await h.dispose();
          home.deleteSync(recursive: true);
        }
      },
    );
  }
}
