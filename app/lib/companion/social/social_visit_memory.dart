import 'package:flutter_riverpod/flutter_riverpod.dart';

/// A real social-event port, separate from chat, screen and notification input.
/// The memory owner supplies the archive, role and deletion boundary in [capture].
abstract interface class SocialVisitMemory {
  Future<String?> capture({required String? rosterKey});
  bool isCurrent(String scope);

  /// One eligible local excerpt. The controller reads it only with explicit
  /// sharing enabled and redacts it before handing it to the runner.
  Future<String?> recentContext(String scope);

  /// Uses the original scope and an event receipt that survives memory deletion.
  /// False means the captured scope was withdrawn; the caller drops this task.
  Future<bool> remember({required String scope, required String eventId, required DateTime at, required String text});
}

/// Supplied by the memory integration. Without that port, no unrelated source
/// type is used to impersonate a social event.
final socialVisitMemoryProvider = Provider<SocialVisitMemory?>((_) => null);
