import 'dart:io';

import 'package:dsh_app/desktop/local_computer.dart';
import 'package:dsh_app/remote/ssh/agent_host_package.dart';
import 'package:dsh_client/dsh_client.dart';

import '../../remote/support/agent_host_sources.dart';

/// Why the real host cannot run here, or null: it needs Node 22.
String? missingForRealHost() {
  try {
    final version = '${Process.runSync('node', ['-p', 'process.versions.node']).stdout}'.trim();
    return (int.tryParse(version.split('.').first) ?? 0) >= 22 ? null : 'Node $version here';
  } on ProcessException {
    return 'no Node here';
  }
}

/// The real agent host with a home of its own, on this machine: another computer, or this one.
class RealHost {
  RealHost._(this.home, this.host, this.place, this.connection);

  final Directory home;
  final LocalHost host;
  final AgentHostPlace place;
  final DshConnection connection;

  static LocalHostPlace placeIn(Directory home) =>
      LocalHostPlace(home: home, environment: {'DSH_HOME': '${home.path}/no-dsh'});

  static LocalHost hostIn(Directory home, {String id = '2.0.0+1'}) => LocalHost(
    place: placeIn(home),
    loadPackage: () async => AgentHostPackage(id: id, files: agentHostSources()),
  );

  static Future<RealHost> start({Directory? home}) async {
    final dir = home ?? Directory.systemTemp.createTempSync('real host ');
    final host = hostIn(dir);
    final place = await host.ensure();
    return RealHost._(dir, host, place, place.connection(Uri(scheme: 'http', host: '127.0.0.1', port: place.port)));
  }

  Future<void> stop() async {
    try {
      await connection.changeAgentHost(action: 'stop');
    } on Object {
      // Gone already.
    }
    connection.close();
    for (var i = 0; home.existsSync() && i < 20; i++) {
      try {
        home.deleteSync(recursive: true);
      } on FileSystemException {
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    }
  }
}
