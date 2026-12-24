import 'package:dsh_app/state/attachments.dart';
import 'package:dsh_app/ui/forum/forum_composer_sheet.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_android/image_picker_android.dart';
// Only the recorder at the native boundary uses Pigeon's generated types.
// ignore: implementation_imports
import 'package:image_picker_android/src/messages.g.dart' as native;
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';

typedef _Choice = ({native.SourceType source, bool photoPicker, bool many, int? limit});

class _NativeRecorder extends Fake implements native.ImagePickerApi {
  final choices = <_Choice>[];
  @override
  Future<List<String>> pickImages(
    native.SourceSpecification source,
    native.ImageSelectionOptions options,
    native.GeneralOptions generalOptions,
  ) async {
    choices.add((
      source: source.type,
      photoPicker: generalOptions.usePhotoPicker,
      many: generalOptions.allowMultiple,
      limit: generalOptions.limit,
    ));
    return const [];
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ImagePickerPlatform original;
  late _NativeRecorder host;
  setUp(() {
    original = ImagePickerPlatform.instance;
    host = _NativeRecorder();
    ImagePickerPlatform.instance = ImagePickerAndroid(api: host);
  });
  tearDown(() => ImagePickerPlatform.instance = original);

  test('gallery opts into the Android visual picker for a full tray or a final free slot', () async {
    const picker = DeviceAttachmentPicker();
    expect(await picker.pickImages(limit: 9), isEmpty);
    expect(await picker.pickImages(limit: 1), isEmpty);
    expect(host.choices, [
      (source: native.SourceType.gallery, photoPicker: true, many: true, limit: 9),
      (source: native.SourceType.gallery, photoPicker: true, many: false, limit: null),
    ]);
  });

  test('forum photo selection uses the same visual picker; the camera still requests capture', () async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    expect(await container.read(forumImagePickerProvider)(), isNull);
    expect(await const DeviceAttachmentPicker().takePhoto(), isNull);
    expect(host.choices.first, (source: native.SourceType.gallery, photoPicker: true, many: false, limit: null));
    expect(host.choices.last.source, native.SourceType.camera);
  });
}
