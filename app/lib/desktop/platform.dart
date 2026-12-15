// Whether this run is the desktop app (docs/design/desktop.md): one Flutter app, the
// screens change on a computer.

import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';

/// Tests run on a computer too: they say which layout they mean.
@visibleForTesting
bool? debugDesktop;

bool get isDesktop => debugDesktop ?? (Platform.isWindows || Platform.isMacOS || Platform.isLinux);
