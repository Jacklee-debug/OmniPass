import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/foundation.dart';
import '../database/app_database.dart';
import 'session_manager.dart' show SessionManager;

/// A snackbar callback belongs to one session, not merely one account ID.
class ExpiredNotificationAction implements Exception {}

/// A business intent bound to a session cannot continue after that session
/// changes. UI handlers classify this typed failure instead of matching text.
final class ExpiredBusinessIntent implements Exception {
  const ExpiredBusinessIntent();
  @override
  String toString() => '会话已失效，请重新操作';
}

class SessionNotificationAction {
  static final commitEpoch = CommitAdmissionEpoch();
  static int get _generation => commitEpoch.value;

  /// Shared across SessionManager instances/provider rebuilds. Invalidate before
  /// the first await of every session transition, including same-account login.
  static final generationChanges = ValueNotifier<int>(0);
  static int invalidate() {
    commitEpoch.invalidate();
    // Retain this admission's epoch across synchronous notifier reentrancy.
    final admittedGeneration = _generation;
    generationChanges.value = admittedGeneration;
    return admittedGeneration;
  }

  /// Freeze the current session generation for a business intent. The caller
  /// carries this lease through its confirmation await; a same-account
  /// re-login therefore cannot silently authorize the old intent.
  static CommitAdmissionLease captureBusinessLease() =>
      commitEpoch.capture(commitEpoch.value);

  final int _capturedGeneration;
  final String? userId;
  final Future<bool> Function() _operation;
  final bool _captureSucceeded;

  /// Failed identity capture is terminal; retry must never obtain a new owner.
  bool get canRetry => _captureSucceeded;

  SessionNotificationAction({
    required this.userId,
    required Future<bool> Function() operation,
  }) : _capturedGeneration = _generation,
       _captureSucceeded = true,
       _operation = operation;

  SessionNotificationAction._(
    this._capturedGeneration,
    this.userId,
    this._operation, {
    bool captureSucceeded = true,
  }) : _captureSucceeded = captureSucceeded;

  /// Capture the generation before asynchronously reading the account identity.
  static Future<SessionNotificationAction> capture({
    required Future<bool> Function(String? userId) operation,
  }) async {
    final generation = _generation;
    try {
      final prefs = await SharedPreferences.getInstance();
      // Reload the durable owner while retaining the pre-await generation.
      await prefs.reload();
      final userId = prefs.getString(SessionManager.activeCurrentUserIdKey);
      return SessionNotificationAction._(
        generation,
        userId,
        () => operation(userId),
      );
    } catch (_) {
      // Notifications are best-effort, not the authority for the business write.
      // Keep a terminal failed result instead of aborting saved business work or
      // retaining a closure that could capture a replacement session on retry.
      return SessionNotificationAction._(
        generation,
        null,
        () async => false,
        captureSucceeded: false,
      );
    }
  }

  Future<bool> isCurrent() async {
    if (!_captureSucceeded) return false;
    final prefs = await SharedPreferences.getInstance();
    return _capturedGeneration == _generation &&
        prefs.getString(SessionManager.activeCurrentUserIdKey) == userId;
  }

  Future<bool> run() async {
    if (!_captureSucceeded) return false;
    final prefs = await SharedPreferences.getInstance();
    bool current() =>
        _capturedGeneration == _generation &&
        prefs.getString(SessionManager.activeCurrentUserIdKey) == userId;
    if (!current()) throw ExpiredNotificationAction();
    // No await between checking the lease and starting notification work.
    // clearSession/syncFor enqueue synchronously or fence their own collection.
    final operation = _operation();
    bool succeeded;
    try {
      succeeded = await operation;
    } on ExpiredNotificationAction {
      rethrow;
    } catch (_) {
      succeeded = false;
    }
    if (!current()) throw ExpiredNotificationAction();
    return succeeded;
  }
}
