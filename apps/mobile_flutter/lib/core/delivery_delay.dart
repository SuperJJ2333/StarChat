import 'chat_diagnostics.dart';
import 'performance_trace.dart';

/// Durations only. Never pass an account, room, event ID or message here.
/// Session generation fences late completions after an account switch.
final class DeliveryDelay {
  DeliveryDelay()
      : _session = ChatDiagnostics.instance,
        _generation = ChatDiagnostics.instance.sessionGeneration,
        _start = PerformanceTraceRecorder.instance.monotonicMs;

  final ChatDiagnostics _session;
  final int _generation;
  final int _start;

  bool get current =>
      identical(_session, ChatDiagnostics.instance) &&
      _session.isActive &&
      _generation == ChatDiagnostics.instance.sessionGeneration;

  void elapsed(ChatDiagnosticStage stage) {
    final ms = PerformanceTraceRecorder.instance.monotonicMs - _start;
    _record(stage, Duration(milliseconds: ms));
  }

  /// Both endpoints are on the same device. Includes queue and retry time.
  void acknowledged(Duration queueAge) =>
      _record(ChatDiagnosticStage.textOutboxAck, queueAge);

  /// This is age at observation, including offline time, not wire latency.
  void arrival(ChatDiagnosticStage stage, DateTime? origin) {
    if (!current || origin == null) return;
    final now = PerformanceTraceRecorder.instance.calibratedServerUtc;
    if (now != null) _record(stage, now.difference(origin));
  }

  void _record(ChatDiagnosticStage stage, Duration age) {
    if (!current || age.inSeconds < 15) return;
    final lifecycle = switch (PerformanceTraceRecorder.instance.lifecycle) {
      PerformanceLifecycle.foreground => ChatDiagnosticLifecycle.foreground,
      PerformanceLifecycle.background => ChatDiagnosticLifecycle.background,
      _ => ChatDiagnosticLifecycle.unknown,
    };
    try {
      _session.record(
        stage: stage,
        error: ChatDiagnosticError.slow,
        elapsed: age,
        lifecycle: lifecycle,
      );
    } catch (_) {
      // A diagnostic failure must never alter delivery or acknowledgement.
    }
  }
}
