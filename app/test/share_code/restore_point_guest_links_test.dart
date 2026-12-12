import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/share_code/guest_fs.dart';
import 'package:dsh_app/share_code/restore_point.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_engine.dart' show tempGuest, writeGuest;

const _profile = '/root/.dsh/profiles/web';
const _package = '$_profile/package.json';
const _patch = '$_profile/cordis.patch.yml';
const _version = '$_profile/node_modules/dsh-notes/package.json';
const _settings = 'subagent:\n  maxDepth: 2\n';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dsh/files');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late GuestFs fs;
  late RestorePoint restore;

  setUp(() {
    fs = tempGuest();
    restore = RestorePoint(fs);
    writeGuest(
      fs,
      _package,
      jsonEncode({
        'dependencies': {'dsh-notes': '1.2.0'},
        'dsh': {
          'profile': {
            'bundles': ['@deepseek-ai/dsh-web-app', 'dsh-notes'],
          },
        },
      }),
    );
    writeGuest(fs, _patch, _settings);
    writeGuest(fs, _version, '{"name":"dsh-notes","version":"1.2.0"}');
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    fs.root.parent.deleteSync(recursive: true);
  });

  // Disk layout after a guest hard-link backup. The platform mapping below
  // exercises RestorePoint's reads; it does not run Android or tawc.
  File opaque(String path, String token) {
    final original = fs.file(path);
    final object = File('${fs.root.parent.path}/tawcroot/link/$token');
    object.parent.createSync(recursive: true);
    object.writeAsBytesSync(original.readAsBytesSync());
    File('${object.path}.cnt').writeAsStringSync('0000000002\n');
    original.deleteSync();
    Link(original.path).createSync('tawcroot:link:$token');
    Link(fs.file('/root/backup-$token').path).createSync('tawcroot:link:$token');
    return object;
  }

  test('ordinary and absent profile files keep their existing snapshot behavior', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => throw StateError('ordinary files need no resolver'));
    expect(await restore.pinCurrentProfile(), isTrue);
    final initial = jsonDecode(restore.lkgFile.readAsStringSync()) as Map;
    expect(initial['patch'], _settings);
    expect(initial['versions'], {'dsh-notes': '1.2.0'});

    messenger.setMockMethodCallHandler(channel, null);
    fs.file(_patch).deleteSync();
    fs.file(_version).deleteSync();
    expect(await restore.pinCurrentProfile(), isTrue);
    final missing = jsonDecode(restore.lkgFile.readAsStringSync()) as Map;
    expect(missing['patch'], isNull);
    expect(missing['versions'], isEmpty);

    final saved = restore.lkgFile.readAsBytesSync();
    fs.file(_package).deleteSync();
    expect(await restore.pinCurrentProfile(), isFalse);
    expect(restore.lkgFile.readAsBytesSync(), saved);
  });

  test('guest-linked manifest, patch and installed version reach the restore point unchanged', () async {
    final tokens = {_package: '1', _patch: '2-1', _version: '3'};
    final objects = {for (final entry in tokens.entries) entry.key: opaque(entry.key, entry.value)};
    final before = {for (final entry in objects.entries) entry.key: entry.value.readAsBytesSync()};
    final sources = {for (final entry in objects.entries) fs.file(entry.key).path: entry.value.path};
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'resolveGuest');
      return sources[call.arguments['path']];
    });

    final now = DateTime.utc(2026, 12, 12, 8);
    expect(await restore.pinCurrentProfile(now: now), isTrue);
    expect(jsonDecode(restore.lkgFile.readAsStringSync()), {
      'at': now.millisecondsSinceEpoch,
      'bundles': ['@deepseek-ai/dsh-web-app', 'dsh-notes'],
      'deps': ['dsh-notes'],
      'versions': {'dsh-notes': '1.2.0'},
      'patch': _settings,
    });
    for (final entry in objects.entries) {
      final token = tokens[entry.key]!;
      expect(Link(fs.file(entry.key).path).targetSync(), 'tawcroot:link:$token');
      expect(Link(fs.file('/root/backup-$token').path).targetSync(), 'tawcroot:link:$token');
      expect(entry.value.readAsBytesSync(), before[entry.key]);
      expect(File('${entry.value.path}.cnt').readAsStringSync(), '0000000002\n');
    }
  });

  for (final failure in ['unresolved', 'invalid UTF-8']) {
    test('an $failure guest patch keeps the previous restore point', () async {
      expect(await restore.pinCurrentProfile(), isTrue);
      final saved = restore.lkgFile.readAsBytesSync();
      final object = opaque(_patch, '7');
      if (failure == 'invalid UTF-8') object.writeAsBytesSync([0xc3, 0x28]);
      final before = object.readAsBytesSync();
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'resolveGuest');
        expect(call.arguments['path'], fs.file(_patch).path);
        return failure == 'unresolved' ? null : object.path;
      });

      expect(await restore.pinCurrentProfile(), isFalse);
      expect(restore.lkgFile.readAsBytesSync(), saved);
      expect(Link(fs.file(_patch).path).targetSync(), 'tawcroot:link:7');
      expect(object.readAsBytesSync(), before);
    });
  }

  test('an unavailable guest version retains the existing unknown-version policy', () async {
    final object = opaque(_version, '9');
    final before = object.readAsBytesSync();
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'resolveGuest');
      expect(call.arguments['path'], fs.file(_version).path);
      return null;
    });

    expect(await restore.pinCurrentProfile(), isTrue);
    final record = jsonDecode(restore.lkgFile.readAsStringSync()) as Map;
    expect(record['bundles'], ['@deepseek-ai/dsh-web-app', 'dsh-notes']);
    expect(record['deps'], ['dsh-notes']);
    expect(record['versions'], isEmpty);
    expect(record['patch'], _settings);
    expect(Link(fs.file(_version).path).targetSync(), 'tawcroot:link:9');
    expect(object.readAsBytesSync(), before);
  });
}
