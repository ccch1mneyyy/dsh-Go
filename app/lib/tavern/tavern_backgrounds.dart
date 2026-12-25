// A chat's background picture: the stage under its messages
// (docs/design/roleplay.md, layer 1). Picked and kept the way the app's
// own wallpaper is (lib/wallpaper/wallpaper_import.dart), in a folder of the
// tavern's own, and drawn the same way: softened, with the page's colour laid
// over it wherever text would lose contrast (WallpaperBackdrop.scene). A card
// that names a background of its own (§10) gives the chat one when the chat
// has not picked a picture (tavern_card_theme.dart).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../wallpaper/custom_wallpaper.dart';
import '../wallpaper/wallpaper_import.dart';

export '../wallpaper/wallpaper_import.dart' show LaunchImportProblem;

/// `<app support>/tavern/backgrounds`: the tavern's own pictures, apart from the wallpaper's.
Future<Directory> tavernBackgroundDirectory() async =>
    Directory('${(await getApplicationSupportDirectory()).path}/tavern/backgrounds').create(recursive: true);

final tavernBackgroundImportProvider = Provider<WallpaperImport>(
  // A chat's background is a still (its first frame), never a clip.
  (ref) => WallpaperImport(directory: tavernBackgroundDirectory, videos: false),
);

/// One chat's picture, or null for none.
class TavernChatBackground extends Notifier<CustomWallpaper?> {
  TavernChatBackground(this.chatId);

  final String chatId;

  late Future<void> _loaded;
  Future<void> _writes = Future.value();

  static String keyFor(String chatId) => 'tavern.background.$chatId';

  @override
  CustomWallpaper? build() {
    _loaded = _load();
    unawaited(_loaded);
    return null;
  }

  Future<void> _load() async {
    CustomWallpaper? stored;
    try {
      stored = _read(await SharedPreferences.getInstance(), chatId);
      // Its file gone (the app's data cleared in part): none.
      if (stored != null && !File(stored.path).existsSync()) stored = null;
    } catch (_) {}
    if (ref.mounted) state = stored;
  }

  /// The system picker; display the choice only after the platform confirms its save.
  /// ([LaunchImportProblem.cancelled] included).
  Future<LaunchImportProblem?> choose() async {
    final keep = ref.keepAlive();
    try {
      final importer = ref.read(tavernBackgroundImportProvider);
      await _loaded;
      if (!ref.mounted) return LaunchImportProblem.cancelled;
      final (picked, problem) = await importer.pick(previous: state);
      if (picked == null) return problem ?? LaunchImportProblem.unreadable;
      return await _store(picked) ? null : LaunchImportProblem.unreadable;
    } finally {
      keep.close();
    }
  }

  /// Back to the page's own gradient; the picture's file goes.
  Future<void> remove() async {
    final keep = ref.keepAlive();
    try {
      await _loaded;
      await _store(null);
    } finally {
      keep.close();
    }
  }

  Future<bool> _store(CustomWallpaper? picture) {
    final write = _writes.then((_) async {
      SharedPreferences? prefs;
      CustomWallpaper? previous;
      try {
        prefs = await SharedPreferences.getInstance();
        try {
          previous = _read(prefs, chatId);
        } catch (_) {}
        final saved = picture == null
            ? await prefs.remove(keyFor(chatId))
            : await prefs.setString(keyFor(chatId), jsonEncode(picture.toJson()));
        if (saved) {
          if (ref.mounted) state = picture;
          if (previous != null) await WallpaperImport.removeFiles(previous, kept: picture);
          return true;
        }
      } catch (_) {}
      // A refused write can still change the preferences cache. Only reclaim
      // the new copy only when neither the old nor the reloaded entry points to it.
      try {
        if (prefs != null) {
          await prefs.reload();
          final persisted = _read(prefs, chatId);
          if (picture != null) {
            final retained = {...?previous?.files, ...?persisted?.files};
            for (final path in picture.files.where((path) => !retained.contains(path))) {
              await WallpaperImport.removeFile(path);
            }
          }
        }
      } catch (_) {
        // Without a reliable read, keep both copies rather than delete a
        // file that a persisted entry might still reference.
      }
      return false;
    });
    _writes = write.then<void>((_) {}, onError: (Object _) {});
    return write;
  }

  static CustomWallpaper? _read(SharedPreferences prefs, String chatId) {
    final raw = prefs.getString(keyFor(chatId));
    return raw == null ? null : CustomWallpaper.fromJson(jsonDecode(raw));
  }
}

final tavernChatBackgroundProvider = NotifierProvider.autoDispose
    .family<TavernChatBackground, CustomWallpaper?, String>(TavernChatBackground.new);

/// Lets a deleted chat's picture go: its file and its entry.
Future<void> forgetTavernBackground(String chatId) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final picture = TavernChatBackground._read(prefs, chatId);
    final saved = await prefs.remove(TavernChatBackground.keyFor(chatId));
    if (saved && picture != null) await WallpaperImport.removeFiles(picture);
    if (!saved) await prefs.reload();
  } catch (_) {}
}
