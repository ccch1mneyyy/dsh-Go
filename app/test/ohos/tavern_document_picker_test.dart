import 'dart:convert';
import 'dart:io';

import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/state/android_features.dart';
import 'package:dsh_app/state/attachment_files_ohos.dart';
import 'package:dsh_app/tavern/tavern_file_kind.dart';
import 'package:dsh_app/ui/tavern/tavern_chat_files.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

// The old directory-path assumption, without requiring an actual OH picker.
class _GenericPicker extends FilePickerPlatform {
  var calls = 0;
  bool authorityUri = true;

  @override
  Future<List<PlatformFile>> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    calls++;
    if (authorityUri) Uri.parse('file://docs/storage/character.json').toFilePath(windows: false);
    return [];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late FilePickerPlatform original;
  late _GenericPicker generic;
  late Directory cache;
  late List<Map<String, Object?>> entries;
  late List<MethodCall> calls;
  ProviderContainer container(String os) {
    final result = ProviderContainer(overrides: [operatingSystemProvider.overrideWithValue(os)]);
    addTearDown(result.dispose);
    return result;
  }

  setUp(() async {
    original = FilePickerPlatform.instance;
    generic = _GenericPicker();
    FilePickerPlatform.instance = generic;
    cache = await Directory.systemTemp.createTemp('dsh-tavern-documents-');
    entries = [];
    calls = [];
    messenger.setMockMethodCallHandler(OhosAttachmentFiles.channel, (call) async {
      calls.add(call);
      if (call.method == 'pick') {
        expect(call.arguments, {
          'owner': isA<String>().having((s) => s.isNotEmpty, 'not empty', isTrue),
          'limit': 9,
          'maxFileBytes': 200 * 1024 * 1024,
          'maxTotalBytes': 400 * 1024 * 1024,
          'maxImageBytes': 0,
          'allowEmpty': true,
        });
        return entries;
      }
      expect(call.method, 'release');
      expect((call.arguments as Map)['owner'], (calls.first.arguments as Map)['owner']);
      return null;
    });
  });

  tearDown(() async {
    FilePickerPlatform.instance = original;
    messenger.setMockMethodCallHandler(OhosAttachmentFiles.channel, null);
    await cache.delete(recursive: true);
  });

  test('OH reads exactly the selected JSON and PNG card bytes from the owned batch', () async {
    final json = utf8.encode('{"name":"云","first_mes":"你好"}');
    // Valid 1x1 PNG with a real chara tEXt record, not just an image signature.
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAAMnRFWHRjaGFyYQBleUp1WVcxbElqb2lRMnh2ZFdRaUxDSm1hWEp6ZEY5'
      'dFpYTWlPaUpJYVNKOQVMPTAAAAAMSURBVHicY2BgYAAAAAQAAfYXOFUAAAAASUVORK5CYII=',
    );
    for (final (name, bytes) in [('云.json', json), ('云.png', png)]) {
      final owned = await File('${cache.path}/${entries.length}').writeAsBytes(bytes);
      entries.add({'name': name, 'path': owned.path, 'size': bytes.length});
    }
    final files = await container('ohos').read(tavernChatPickerProvider)();
    expect(files.map((f) => f.fileName), ['云.json', '云.png']);
    expect(files.map((f) => f.bytes), [json, png]);
    expect(files.every((f) => tavernFileKindOf(f.fileName, f.bytes) == TavernFileKind.card), isTrue);
    expect(calls.map((c) => c.method), ['pick', 'release']);
    expect(generic.calls, 0);
  });

  test('cancellation is empty; a failed import still releases its owner', () async {
    final pick = container('ohos').read(tavernChatPickerProvider);
    expect(await pick(), isEmpty);
    expect(calls.map((c) => c.method), ['pick', 'release']);
    calls.clear();
    entries.add({'name': 'card.json', 'size': 1, 'path': '${cache.path}/not-delivered'});
    await expectLater(pick(), throwsA(isA<FileSystemException>()));
    expect(calls.map((c) => c.method), ['pick', 'release']);
    expect(generic.calls, 0);
  });

  test('a rejected native document shows the localized reason and releases the batch', () async {
    entries.add({'name': 'card.json', 'size': 0, 'problem': 'too_many'});
    final pick = container('ohos').read(tavernChatPickerProvider);
    await expectLater(
      pick(),
      throwsA(isA<FormatException>().having((e) => e.toString(), 'notice', appL10n.chatAttachmentLimit(9))),
    );
    expect(calls.map((c) => c.method), ['pick', 'release']);
    expect(generic.calls, 0);
  });

  test('Android, iOS and Windows keep their ordinary picker', () async {
    generic.authorityUri = false;
    for (final os in ['android', 'ios', 'windows']) {
      expect(await container(os).read(tavernChatPickerProvider)(), isEmpty);
    }
    expect(generic.calls, 3);
    expect(calls, isEmpty);
  });
}
