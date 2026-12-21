import 'dart:async';

/// Thrown when a user explicitly cancels a local instance operation.
class LocalInstanceCancelledException implements Exception {
  const LocalInstanceCancelledException([this.message = '已取消']);

  final String message;

  @override
  String toString() => 'LocalInstanceCancelledException: $message';
}

/// Cooperative cancellation token shared across service and runtime layers.
class LocalOperationCancellation {
  bool _cancelled = false;
  final Set<void Function()> _listeners = <void Function()>{};
  final Completer<void> _whenCancelled = Completer<void>();

  bool get isCancelled => _cancelled;

  /// Completes when [cancel] is called.
  Future<void> get whenCancelled => _whenCancelled.future;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    if (!_whenCancelled.isCompleted) {
      _whenCancelled.complete();
    }
    final listeners = _listeners.toList(growable: false);
    for (final listener in listeners) {
      try {
        listener();
      } catch (_) {
        // A listener must not prevent other cleanup callbacks.
      }
    }
    _listeners.clear();
  }

  void throwIfCancelled() {
    if (_cancelled) {
      throw const LocalInstanceCancelledException();
    }
  }

  void addListener(void Function() listener) {
    if (_cancelled) {
      listener();
      return;
    }
    _listeners.add(listener);
  }

  void removeListener(void Function() listener) {
    _listeners.remove(listener);
  }
}
