import 'dart:async';

/// A shared operation may be started by the room and awaited during teardown
/// in a different error zone. Only a successful future crosses that boundary.
class TimelineMaintenanceTask {
  TimelineMaintenanceTask(Future<void> operation)
      : settled = operation.then<AsyncError?>(
          (_) => null,
          onError: (Object error, StackTrace stack) => AsyncError(error, stack),
        );

  final Future<AsyncError?> settled;

  Future<void> result() async {
    final failure = await settled;
    if (failure != null) {
      Error.throwWithStackTrace(failure.error, failure.stackTrace);
    }
  }
}
