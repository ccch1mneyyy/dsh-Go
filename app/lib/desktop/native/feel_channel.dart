// `dsh/feel` on Windows: the sounds. There are no haptics on a computer, so `probe` says so and
// the app skips them. Each WAV is read into memory once and played through winmm's PlaySound,
// which mixes nothing: a new sound cuts the one still playing, fine for short interface cues.

import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../channels.dart';

const _sndAsync = 0x0001;
const _sndNoDefault = 0x0002;
const _sndMemory = 0x0004;
const _sndPurge = 0x0040;

typedef _PlaySoundC = Int32 Function(Pointer<Void> sound, Pointer<Void> module, Uint32 flags);
typedef _PlaySound = int Function(Pointer<Void> sound, Pointer<Void> module, int flags);

final _playSound = Platform.isWindows
    ? DynamicLibrary.open('winmm.dll').lookupFunction<_PlaySoundC, _PlaySound>('PlaySoundW')
    : null;

/// Cue name to its WAV in native memory (kept for the life of the process: PlaySound reads it
/// while it plays).
final _loaded = <String, Pointer<Uint8>>{};
String? _playing;

Future<Object?> handleFeelChannel(String method, Object? arguments) async {
  switch (method) {
    case 'probe':
      return {'haptics': false, 'sounds': _playSound != null};
    case 'load':
      for (final entry in (arguments! as Map).entries) {
        final name = entry.key as String;
        if (_loaded.containsKey(name)) continue;
        final bytes = await File(entry.value as String).readAsBytes();
        _loaded[name] = malloc<Uint8>(bytes.length)..asTypedList(bytes.length).setAll(0, Uint8List.fromList(bytes));
      }
      return null;
    case 'play':
      final data = _loaded[arguments as String];
      if (data == null) return null;
      _playing = arguments;
      _playSound!(data.cast(), nullptr, _sndMemory | _sndAsync | _sndNoDefault);
      return null;
    case 'stop':
      if (_playing == arguments) _stop();
      return null;
    case 'stopPending':
      return null;
  }
  return DesktopChannels.notAvailable;
}

void _stop() {
  _playing = null;
  _playSound!(nullptr, nullptr, _sndPurge);
}
