import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:matrix/matrix.dart'
    show Client, SyncStatus, SyncStatusUpdate, SyncUpdate;

import '../../core/performance_metrics.dart';
import 'matrix_sync_recovery_controller.dart';
import 'matrix_sync_phase_metrics.dart';

/// 同步循环看门狗目标抽象（可注入测试）。
abstract interface class SyncWatchdogTarget {
  /// SDK 同步状态流：健康循环每次长轮询都会发 waitingForResponse。
  Stream<SyncStatusUpdate> get syncStatus;

  /// 立即执行一次同步；已有同步在途时复用该请求。
  Future<void> oneShotSync();

  /// 黑洞化在途同步并停止后台循环（可重入）。
  Future<void> abortSync();

  /// 置 true 重新启动后台同步循环。
  set backgroundSync(bool enabled);
}

/// Optional bounded sync-volume stream. Existing watchdog targets may omit it.
abstract interface class SyncTimelineCountSource {
  Stream<int> get timelineEventCounts;
}

final class ClientSyncWatchdogTarget
    implements SyncWatchdogTarget, SyncTimelineCountSource {
  const ClientSyncWatchdogTarget(this._client);
  final Client _client;

  @override
  Stream<SyncStatusUpdate> get syncStatus => _client.onSyncStatus.stream;

  @override
  Stream<int> get timelineEventCounts =>
      _client.onSync.stream.map(countTimelineEnvelopes);

  /// Counts raw joined/left timeline envelopes, without reading event fields.
  static int countTimelineEnvelopes(SyncUpdate update) {
    var count = 0;
    final joined = update.rooms?.join;
    if (joined != null) {
      for (final room in joined.values) {
        count += room.timeline?.events?.length ?? 0;
        if (count >= 100000) return 100000;
      }
    }
    final left = update.rooms?.leave;
    if (left != null) {
      for (final room in left.values) {
        count += room.timeline?.events?.length ?? 0;
        if (count >= 100000) return 100000;
      }
    }
    return count;
  }

  @override
  Future<void> oneShotSync() => _client.oneShotSync();

  @override
  Future<void> abortSync() => _client.abortSync();

  @override
  set backgroundSync(bool enabled) => _client.backgroundSync = enabled;
}

/// Closed recovery facts. The callback never receives SDK errors or room data.
enum MatrixSyncRecoveryAction { softKick, hardRestart }

enum MatrixSyncRecoverySignal { stalled, timeout, failed }

typedef MatrixSyncRecoveryDiagnostic = void Function(
  MatrixSyncRecoveryAction action,
  MatrixSyncRecoverySignal signal,
  Duration elapsed,
);

/// Matrix 同步循环看门狗（后台/锁屏通知 BUG 第四次修复）。
///
/// 真机病理：退后台后同步循环可能整体悬挂（长轮询连接黑洞、SDK 续环
/// 断裂、数据库事务卡死）。SDK 会重试已返回的请求错误，却无法自行
/// 恢复没有完成或没有报错的悬挂循环。看门狗以"循环心跳"为准：健康循环每次长轮询都会发出
/// `waitingForResponse`（≤ 40 秒一次），心跳停跳即判定异常：
///
/// - 停跳 > [softStallThreshold]：踢一次 `oneShotSync`（覆盖循环活着
///   但请求悬挂的常见形态）；
/// - 停跳 > [hardStallThreshold]：`abortSync` 完成后重开 `backgroundSync`
///   强制重建循环；15 秒仅输出诊断，绝不在 SDK 清理未完成时抢跑，并补一次
///   `oneShotSync` 立即对账漏掉的消息。
///
/// Profile/diagnostic builds can print detailed actions under the
/// `chatflow/matrix` tag. Release keeps bounded typed counters and, when a
/// diagnostic sink is attached, closed stall/recovery failure facts.
final class MatrixSyncWatchdog {
  MatrixSyncWatchdog({
    required this.target,
    DateTime Function()? clock,
    this.interval = const Duration(seconds: 5),
    this.softStallThreshold = const Duration(seconds: 45),
    this.hardStallThreshold = const Duration(seconds: 65),
    this.oneShotTimeout = const Duration(seconds: 45),
    MatrixTransportMonitor? transport,
    MatrixSyncPhaseMetrics? syncPhaseMetrics,
    this.onRecoveryDiagnostic,
    this.onTransportSwitch,
  })  : assert(oneShotTimeout > Duration.zero),
        _clock = clock ?? DateTime.now,
        _transport = transport,
        _syncPhaseMetrics = syncPhaseMetrics ?? MatrixSyncPhaseMetrics();

  final SyncWatchdogTarget target;
  final MatrixSyncRecoveryDiagnostic? onRecoveryDiagnostic;
  final void Function()? onTransportSwitch;
  final Duration interval;

  /// Leave room for the normal 30s long poll plus the SDK's 10s allowance.
  @visibleForTesting
  final Duration softStallThreshold;

  /// 软踢后仍无心跳，强制重建循环的阈值。
  @visibleForTesting
  final Duration hardStallThreshold;

  /// Bounds recovery attempts; tests can use a shorter duration.
  final Duration oneShotTimeout;

  final DateTime Function() _clock;
  final MatrixTransportMonitor? _transport;
  final MatrixSyncPhaseMetrics _syncPhaseMetrics;
  final ValueNotifier<MatrixConnectionStatus> connectionStatus =
      ValueNotifier(MatrixConnectionStatus.unknown);
  final ValueNotifier<bool?> _transportAvailable = ValueNotifier<bool?>(null);

  /// Actual device transport observation. Null until the transport monitor
  /// reports; SDK sync errors never change this signal.
  ValueListenable<bool?> get transportAvailable => _transportAvailable;

  StreamSubscription<SyncStatusUpdate>? _subscription;
  StreamSubscription<int>? _countSubscription;
  Timer? _timer;
  Future<void>? _restarting;
  Future<void>? _softKicking;
  Timer? _abortDiagnosticTimer;
  bool _transportOffline = false;
  bool _kickedForStall = false;
  bool _waitingForResponse = false;
  bool _retryingAfterError = false;
  DateTime? _failureStart;
  DateTime? _lastRestart;
  int _consecutiveFailures = 0;
  late final MatrixSyncRecoveryController? _recoveryController =
      _transport == null
          ? null
          : MatrixSyncRecoveryController(
              transport: _transport,
              onCandidate: _recoverFromTransport,
              onTransportSwitch: onTransportSwitch,
              onOffline: () => _setStatus(MatrixConnectionStatus.offline),
              onTransportStateChanged: (online) {
                _transportOffline = !online;
                if (!_disposed && _transportAvailable.value != online) {
                  _transportAvailable.value = online;
                }
              },
            );
  bool _disposed = false;
  bool _processingSyncResponse = false;
  DateTime _lastProgress = DateTime.now();
  DateTime? _lastHealthySyncAt;
  bool _hasConnected = false;
  int _softKickCount = 0;
  int _hardRestartCount = 0;
  int _syncErrorCount = 0;
  int _reconnectCount = 0;
  static const int _maxDiagnosticCount = 1000000;

  /// Monotonic action counts for per-resume deltas, even in low-overhead
  /// release builds where PerformanceMetrics sampling is disabled.
  int get softKickCount => _softKickCount;
  int get hardRestartCount => _hardRestartCount;
  int get syncErrorCount => _syncErrorCount;
  int get reconnectCount => _reconnectCount;

  /// Age of the last SDK `finished` status while transport was available.
  /// A waiting/processing heartbeat does not establish a healthy sync.
  Duration? get lastHealthySyncAge {
    final healthyAt = _lastHealthySyncAt;
    if (healthyAt == null || _disposed) return null;
    final age = _clock().difference(healthyAt);
    return age.isNegative ? Duration.zero : age;
  }

  void start() {
    if (_disposed || _timer != null) return;
    _lastProgress = _clock();
    final SyncTimelineCountSource? countSource =
        target is SyncTimelineCountSource
            ? target as SyncTimelineCountSource
            : null;
    if (countSource != null) {
      _countSubscription = countSource.timelineEventCounts.listen(
        (count) {
          if (!_disposed) _syncPhaseMetrics.recordTimelineEventCount(count);
        },
        onError: (Object _, StackTrace __) {},
      );
    }
    _subscription = target.syncStatus.listen((update) {
      if (_disposed) return;
      // Only _innerSync's progress-free status establishes response arrival.
      // Room progress also comes from synthetic history/local echo updates:
      // while waiting it cannot renew the loop heartbeat or move diagnostics.
      // After a real response, preserve progress heartbeats for slow batches.
      if (update.status == SyncStatus.processing && update.progress != null) {
        if (_processingSyncResponse) _lastProgress = _clock();
        return;
      }
      _processingSyncResponse = update.status == SyncStatus.processing;
      _waitingForResponse = update.status == SyncStatus.waitingForResponse;
      _retryingAfterError = update.status == SyncStatus.error;
      // waitingForResponse 每轮长轮询必发，是最可靠的心跳；
      // finished/processing 视为额外进展。error 不算心跳——持续报错
      // 的循环同样需要被强制重建。
      if (update.status == SyncStatus.waitingForResponse ||
          update.status == SyncStatus.processing ||
          update.status == SyncStatus.finished) {
        _lastProgress = _clock();
        _kickedForStall = false;
      }
      if (update.status == SyncStatus.error) {
        if (!_transportOffline) {
          _failureStart ??= _clock();
          _consecutiveFailures++;
        }
        if (_syncErrorCount < _maxDiagnosticCount) _syncErrorCount++;
        _syncPhaseMetrics.metrics.increment(PerformanceCounter.syncErrors);
      }
      if (update.status == SyncStatus.finished && !_transportOffline) {
        _consecutiveFailures = 0;
        _failureStart = null;
        if (_hasConnected &&
            connectionStatus.value != MatrixConnectionStatus.connected) {
          if (_reconnectCount < _maxDiagnosticCount) _reconnectCount++;
          _syncPhaseMetrics.metrics
              .increment(PerformanceCounter.syncReconnects);
        }
        _hasConnected = true;
        _lastHealthySyncAt = _clock();
        _setStatus(MatrixConnectionStatus.connected);
      } else if (!_hasConnected &&
          !_transportOffline &&
          _processingSyncResponse &&
          connectionStatus.value == MatrixConnectionStatus.serviceUnavailable) {
        _setStatus(MatrixConnectionStatus.connecting);
      } else if (update.status == SyncStatus.error &&
          connectionStatus.value != MatrixConnectionStatus.offline) {
        _setStatus(MatrixConnectionStatus.serviceUnavailable);
      }
      _syncPhaseMetrics.record(update.status,
          error: update.error,
          counters: MatrixSyncCounterSnapshot(
              softKicks: _softKickCount,
              hardRestarts: _hardRestartCount,
              errors: _syncErrorCount,
              reconnects: _reconnectCount,
              lastHealthyAge: lastHealthySyncAge));
      // The SDK can start the next wait before our periodic check runs.
      if (_retryingAfterError &&
          _consecutiveFailures >= 3 &&
          !_transportOffline) {
        unawaited(tick());
      }
    });
    _timer = Timer.periodic(interval, (_) => tick());
    _recoveryController?.start();
  }

  void onAppResumed() => _recoveryController?.onAppResumed();

  /// Starts (or joins) an awaited hard recovery for the current session.
  /// Product UI uses this rather than [onAppResumed] so its retry affordance
  /// remains disabled until the actual SDK abort/replacement sequence settles.
  Future<void> retry() {
    if (_disposed) return Future.value();
    final recovery = _recoveryController;
    return recovery?.retry() ?? _recoverFromTransport(true);
  }

  Future<void> _recoverFromTransport(bool forceRestart) {
    _setStatus(MatrixConnectionStatus.connecting);
    return forceRestart ? _restartLoop() : _softKick();
  }

  void _setStatus(MatrixConnectionStatus value) {
    if (!_disposed && connectionStatus.value != value) {
      connectionStatus.value = value;
    }
  }

  void _logDiagnostic(String details) {
    if (_syncPhaseMetrics.metrics.enabled) {
      debugPrint('[chatflow/matrix] $details');
    }
  }

  void _reportRecovery(
    MatrixSyncRecoveryAction action,
    MatrixSyncRecoverySignal signal, [
    Duration elapsed = Duration.zero,
  ]) {
    if (_disposed) return;
    try {
      onRecoveryDiagnostic?.call(action, signal, elapsed);
    } catch (_) {
      // Telemetry cannot change the SDK recovery sequence.
    }
  }

  /// 看门狗拍：按停跳时长分级处置。测试可直接驱动。
  @visibleForTesting
  Future<void> tick() async {
    if (_disposed) return;
    if (_transportOffline) {
      await _recoveryController?.recheckOffline();
      return;
    }
    if (_restarting != null) return;
    final now = _clock();
    final idle = now.difference(_lastProgress);
    final failureStart = _failureStart;
    // Repeated SDK retries keep emitting waitingForResponse. Only a successful
    // cycle clears the failure streak. Don't interrupt actual batch processing.
    if (_consecutiveFailures >= 3 &&
        failureStart != null &&
        _retryingAfterError &&
        now.difference(failureStart) >= const Duration(seconds: 15) &&
        (_lastRestart == null ||
            now.difference(_lastRestart!) >= const Duration(seconds: 60))) {
      _reportRecovery(MatrixSyncRecoveryAction.hardRestart,
          MatrixSyncRecoverySignal.stalled, now.difference(failureStart));
      _setStatus(MatrixConnectionStatus.connecting);
      await _restartLoop();
      return;
    }
    // An initial full snapshot can legitimately wait up to 120s. Keep the
    // previous tolerance for local processing, which may own an SDK transaction.
    if (_processingSyncResponse &&
        idle <= const Duration(minutes: 2, seconds: 30)) {
      return;
    }
    if (idle <= softStallThreshold) return;
    if (idle <= hardStallThreshold ||
        (!_hasConnected &&
            _waitingForResponse &&
            _syncErrorCount == 0 &&
            idle <= const Duration(seconds: 125)) ||
        (_processingSyncResponse && idle <= const Duration(minutes: 5))) {
      if (_softKicking != null || _kickedForStall) return;
      _kickedForStall = true;
      _reportRecovery(MatrixSyncRecoveryAction.softKick,
          MatrixSyncRecoverySignal.stalled, idle);
      _logDiagnostic('sync stalled ${idle.inSeconds}s, kicking oneShotSync');
      unawaited(_softKick());
      return;
    }
    _logDiagnostic(
        'sync stalled ${idle.inSeconds}s, queuing serialized loop restart');
    _reportRecovery(MatrixSyncRecoveryAction.hardRestart,
        MatrixSyncRecoverySignal.stalled, idle);
    _setStatus(MatrixConnectionStatus.connecting);
    unawaited(_restartLoop());
  }

  Future<void> _restartLoop() {
    final existing = _restarting;
    if (existing != null) return existing;
    _lastProgress = _clock();
    _lastRestart = _lastProgress;
    _kickedForStall = false;
    _failureStart = null;
    _consecutiveFailures = 0;
    _hardRestartCount++;
    _syncPhaseMetrics.metrics.increment(PerformanceCounter.syncHardRestarts);
    late final Future<void> restart;
    restart = _restartLoopSafely().whenComplete(() {
      if (identical(_restarting, restart)) _restarting = null;
    });
    return _restarting = restart;
  }

  Future<void> _restartLoopSafely() async {
    _abortDiagnosticTimer?.cancel();
    final diagnostic = Timer(const Duration(seconds: 15), () {
      if (!_disposed) {
        _reportRecovery(MatrixSyncRecoveryAction.hardRestart,
            MatrixSyncRecoverySignal.timeout);
        _logDiagnostic('abortSync is still settling; '
            'waiting to avoid corrupting the replacement loop');
      }
    });
    _abortDiagnosticTimer = diagnostic;
    try {
      // The Matrix SDK clears its active-sync bookkeeping only after this
      // Future settles. Starting first can attach the replacement to the old
      // request, then let a late abort clear the replacement's state.
      await target.abortSync();
    } catch (_) {
      _reportRecovery(MatrixSyncRecoveryAction.hardRestart,
          MatrixSyncRecoverySignal.failed);
      if (!_disposed &&
          !_transportOffline &&
          connectionStatus.value != MatrixConnectionStatus.offline) {
        _setStatus(MatrixConnectionStatus.serviceUnavailable);
      }
      return;
    } finally {
      diagnostic.cancel();
      if (identical(_abortDiagnosticTimer, diagnostic)) {
        _abortDiagnosticTimer = null;
      }
    }
    if (_disposed ||
        _transportOffline ||
        connectionStatus.value == MatrixConnectionStatus.offline) {
      return;
    }
    target.backgroundSync = true;
    if (_disposed ||
        _transportOffline ||
        connectionStatus.value == MatrixConnectionStatus.offline) {
      return;
    }
    unawaited(target.oneShotSync().timeout(oneShotTimeout).catchError((error) {
      _reportRecovery(
          MatrixSyncRecoveryAction.hardRestart,
          error is TimeoutException
              ? MatrixSyncRecoverySignal.timeout
              : MatrixSyncRecoverySignal.failed);
    }));
  }

  Future<void> _softKick() {
    final existing = _softKicking;
    if (existing != null) return existing;
    _softKickCount++;
    _syncPhaseMetrics.metrics.increment(PerformanceCounter.syncSoftKicks);
    late final Future<void> kick;
    kick = target.oneShotSync().timeout(
      oneShotTimeout,
      onTimeout: () {
        _reportRecovery(MatrixSyncRecoveryAction.softKick,
            MatrixSyncRecoverySignal.timeout);
        _logDiagnostic('oneShotSync kick timed out; escalating on next tick');
      },
    ).catchError((_) {
      _reportRecovery(
          MatrixSyncRecoveryAction.softKick, MatrixSyncRecoverySignal.failed);
    }).whenComplete(() {
      if (identical(_softKicking, kick)) _softKicking = null;
    });
    return _softKicking = kick;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    _abortDiagnosticTimer?.cancel();
    _abortDiagnosticTimer = null;
    _recoveryController?.dispose();
    _syncPhaseMetrics.dispose();
    _lastHealthySyncAt = null;
    _transportAvailable.dispose();
    connectionStatus.dispose();
    unawaited(_subscription?.cancel());
    _subscription = null;
    unawaited(_countSubscription?.cancel());
    _countSubscription = null;
  }
}
