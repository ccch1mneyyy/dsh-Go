// Whether the app runs as a desktop app (docs/design/desktop.md), in one place so screens and
// start-up ask the same question. Windows is the only desktop with a runner so far.

import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';

bool? _override;

/// True on Windows, macOS and Linux; false on the phone platforms.
bool get isDesktop => _override ?? (Platform.isWindows || Platform.isMacOS || Platform.isLinux);

/// Tests pick the answer; null goes back to the real platform.
@visibleForTesting
set debugIsDesktop(bool? value) => _override = value;
