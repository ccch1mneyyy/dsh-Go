import 'package:image_picker/image_picker.dart';
import 'package:image_picker_android/image_picker_android.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';

/// Opens photo-library selections through the registered picker. On Android
/// 15 and below the native Photo Picker is opt-in; AndroidX chooses its
/// supported fallback when the device has no Photo Picker.
ImagePicker galleryImagePicker() {
  final platform = ImagePickerPlatform.instance;
  if (platform is ImagePickerAndroid) platform.useAndroidPhotoPicker = true;
  return ImagePicker();
}
