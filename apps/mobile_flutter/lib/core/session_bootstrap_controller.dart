import 'dart:async';
import '../features/matrix/media_cache.dart';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:matrix/matrix.dart';

import '../features/matrix/matrix_e2ee_client.dart';
import '../features/matrix/matrix_security_logger.dart';
import 'business_api_client.dart';
import 'business_auth_contracts.dart';
import 'session_failure.dart';
import 'startup_failure_metadata.dart';
import '../features/auth/login_controller.dart'
    show LoginStageException, MatrixNewDeviceRecoveryRequired;
import 'cache/cache_repository.dart';
import 'permissions/blocked_contacts.dart';

enum SessionBootstrapStatus {
  loading,
  authenticated,
  offlineAuthenticated,
  unauthenticated,
  recoveryRequired,
  fatalError,
}

final class SessionBootstrapState {
  const SessionBootstrapState(this.status, {this.message});
  final SessionBootstrapStatus status;
  final String? message;
}

final class SessionBootstrapController extends ChangeNotifier {
  SessionBootstrapController({
    required this.business,
    required this.matrix,
    this.restoreLocalMatrixSession,
    this.onLocalProjectionEligibility,
    this.onFailure,
    MatrixSecurityLogger? securityLogger,
    this.remoteLogoutTimeout = const Duration(seconds: 5),
  }) : securityLogger =
            securityLogger ?? MatrixSecurityLogger.create(sink: (_) {}) {
    final gateway = business;
    if (gateway is BusinessSessionMonitor) {
      final monitor = gateway as BusinessSessionMonitor;
      _sessionSubscription = monitor.sessionInvalidations.listen((event) {
        if (event.epoch == monitor.sessionEpoch) {
          unawaited(_sessionInvalidated(event.code));
        }
      });
    }
  }

  final BusinessSessionGateway business;
  final MatrixSessionGateway matrix;
  final Future<void> Function(String? matrixUserId)? restoreLocalMatrixSession;
  final StartupFailureObserver? onFailure;
  final void Function(bool eligible)? onLocalProjectionEligibility;
  bool canShowCachedMessages = false;
  int _generation = 0;
  Future<void>? _bootstrapFlight;
  Completer<void>? _logoutFlight;
  StreamSubscription<BusinessSessionInvalidation>? _sessionSubscription;
  Timer? _sessionMonitorTimer;
  bool _sessionCheckInProgress = false;
  bool _disposed = false;
  bool _foreground = true;

  void setForeground(bool foreground) {
    _foreground = foreground;
    final gateway = business;
    if (gateway is BusinessSessionLifecycle) {
      (gateway as BusinessSessionLifecycle).setSessionForeground(foreground);
    }
    if (!foreground) {
      _sessionMonitorTimer?.cancel();
      _sessionMonitorTimer = null;
    } else if (_authenticated && business is BusinessSessionMonitor) {
      _sessionMonitorTimer ??= Timer.periodic(const Duration(seconds: 60),
          (_) => unawaited(checkSessionValidity()));
    }
  }

  bool _matrixRestorePending = false;
  bool _startupRetirementPending = false;

  Future<void> checkSessionValidity() async {
    final gateway = business;
    if (!_foreground ||
        !_authenticated ||
        _sessionCheckInProgress ||
        gateway is! BusinessSessionMonitor) {
      return;
    }
    _sessionCheckInProgress = true;
    try {
      await (gateway as BusinessSessionMonitor).checkSessionValidity();
      // 心跳成功即业务 API 可达且会话有效：离线认证态（顶部
      // “正在重新连接”胶囊）应立即恢复为正常认证态，而不是等下次
      // 冷启动。网络失败保持原状，见下方 catch。
      if (state.status == SessionBootstrapStatus.offlineAuthenticated) {
        _set(const SessionBootstrapState(
          SessionBootstrapStatus.authenticated,
        ));
      }
    } catch (_) {
      // Network failure preserves the local session. Auth invalidation arrives
      // through the gateway's epoch-checked event, never through this catch.
    } finally {
      _sessionCheckInProgress = false;
    }
  }

  Future<void> _sessionInvalidated(String code) async {
    if (_disposed || _logoutFlight != null) return;
    ++_generation;
    _matrixRestorePending = false;
    _bootstrapFlight = null;
    clearMediaMemoryCaches();
    _set(SessionBootstrapState(SessionBootstrapStatus.unauthenticated,
        message: '${switch (code) {
          'SESSION_REPLACED' => '账号已重新登录，当前会话已结束，请重新登录。',
          'REFRESH_TOKEN_REUSED' => '登录凭证校验异常，请重新登录。',
          'REFRESH_TOKEN_EXPIRED' => '登录已过期，请重新登录。',
          'ACCOUNT_NOT_ACTIVE' => '账号当前不可用，请联系管理员。',
          _ => '当前登录已失效，请重新登录。',
        }}本地聊天记录已保留。'));
    await _bestEffortMatrixSuspend();
  }

  @override
  void dispose() {
    _disposed = true;
    ++_generation;
    _sessionMonitorTimer?.cancel();
    unawaited(_sessionSubscription?.cancel());
    super.dispose();
  }

  final MatrixSecurityLogger securityLogger;
  final Duration remoteLogoutTimeout;
  SessionBootstrapState state = const SessionBootstrapState(
    SessionBootstrapStatus.loading,
  );

  bool get _authenticated =>
      state.status == SessionBootstrapStatus.authenticated ||
      state.status == SessionBootstrapStatus.offlineAuthenticated;

  /// The completion belongs only to the business session that started work.
  Future<void> runAuthenticatedBackground({
    required Future<bool> Function() prepare,
    required Future<void> Function() complete,
  }) async {
    if (!_authenticated) return;
    final generation = _generation;
    if (!await prepare()) return;
    if (generation != _generation || !_authenticated) return;
    await complete();
  }

  Future<void> bootstrap() =>
      _startBootstrap(confirmedNewDeviceRecovery: false);

  /// Only call after the explicit new-device flow has completed its Matrix
  /// login, Business binding, broker completion, and sync successfully.
  Future<void> bootstrapAfterConfirmedNewDevice() =>
      _startBootstrap(confirmedNewDeviceRecovery: true);

  Future<void> _startBootstrap({required bool confirmedNewDeviceRecovery}) {
    final logout = _logoutFlight;
    if (logout != null) return logout.future;
    final existing = _bootstrapFlight;
    if (existing != null) return existing;
    final flight = _bootstrap(++_generation,
        confirmedNewDeviceRecovery: confirmedNewDeviceRecovery);
    _bootstrapFlight = flight;
    return flight.whenComplete(() {
      if (identical(_bootstrapFlight, flight)) _bootstrapFlight = null;
    });
  }

  Future<void> _bootstrap(int generation,
      {required bool confirmedNewDeviceRecovery}) async {
    final resumingConfirmedRecovery =
        state.status == SessionBootstrapStatus.recoveryRequired;
    if (state.status != SessionBootstrapStatus.authenticated &&
        state.status != SessionBootstrapStatus.offlineAuthenticated) {
      canShowCachedMessages = false;
      _set(const SessionBootstrapState(SessionBootstrapStatus.loading));
    }
    try {
      if (_startupRetirementPending) {
        if (!await _bestEffortMatrixSuspend()) {
          throw StateError('Failed startup client could not be retired');
        }
        if (generation != _generation) return;
        _startupRetirementPending = false;
      }
      final localIdentity = await business.currentMatrixUserId();
      if (generation != _generation) return;
      if (resumingConfirmedRecovery &&
          confirmedNewDeviceRecovery &&
          matrix.isLoggedIn &&
          localIdentity != null &&
          matrix.userId == localIdentity) {
        // The explicit recovery action completed all login stages. A plain
        // retry must redo restoration even if Matrix token login succeeded
        // before Business binding or broker completion failed.
        _matrixRestorePending = false;
      }
      canShowCachedMessages = !resumingConfirmedRecovery &&
          !_matrixRestorePending &&
          (matrix.isLoggedIn ||
              (matrix is MatrixLocalProjectionGateway &&
                  (matrix as MatrixLocalProjectionGateway)
                      .hasLocalDisplayProjection)) &&
          localIdentity != null &&
          localIdentity == matrix.userId;
      notifyListeners();
      onLocalProjectionEligibility?.call(canShowCachedMessages);
      final initializing = matrix;
      if (initializing is MatrixInitializationGateway) {
        try {
          await (initializing as MatrixInitializationGateway)
              .initializationCompleted;
        } catch (_) {
          // A published client can fail after local presentation. Retire its
          // capabilities and require the existing online-authorized restore
          // path on Retry; never await the same failed future indefinitely.
          if (generation != _generation) return;
          _matrixRestorePending = true;
          _startupRetirementPending = true;
          canShowCachedMessages = false;
          notifyListeners();
          if (await _bestEffortMatrixSuspend()) {
            _startupRetirementPending = false;
          }
          // SDK recovery errors must never take the network-offline auth path.
          throw StateError('Local Matrix initialization did not complete');
        }
        if (generation != _generation) return;
      }
      final businessResult = await business.restoreSession();
      if (generation != _generation) return;
      if (businessResult == BusinessSessionRestore.absent ||
          businessResult == BusinessSessionRestore.invalid) {
        _matrixRestorePending = false;
        // 业务会话失效（登出/令牌过期/瞬时刷新失败）时【不得】清除本地
        // 加密数据库：同账号重新登录后必须仍能解密历史消息。账号隔离
        // 由登录流程的身份校验保证（不同账号登录时才重置本地库）。
        _set(
          const SessionBootstrapState(SessionBootstrapStatus.unauthenticated),
        );
        final suspended = await _bestEffortMatrixSuspend();
        if (generation != _generation) return;
        if (!suspended) await _clearLocalBusinessSession();
        if (generation != _generation) return;
        if (!suspended) {
          _set(
            const SessionBootstrapState(
              SessionBootstrapStatus.unauthenticated,
              message: _suspendFailureMessage,
            ),
          );
        }
        return;
      }
      if (resumingConfirmedRecovery &&
          _matrixRestorePending &&
          businessResult == BusinessSessionRestore.offline) {
        // The pending local restore requires an online Business grant. Keep
        // the recovery choice visible until authorization can be retried.
        throw const MatrixNewDeviceRecoveryRequired();
      }
      if ((!matrix.isLoggedIn ||
              _matrixRestorePending ||
              localIdentity == null) &&
          businessResult == BusinessSessionRestore.authenticated &&
          restoreLocalMatrixSession != null) {
        final identity = await business.currentMatrixUserId();
        if (generation != _generation) return;
        if (identity == null && resumingConfirmedRecovery) {
          // Matrix token login may already have succeeded while Business
          // binding failed. Keep the explicit recovery choice available;
          // neither an unauthenticated Matrix restore nor chat access is safe.
          throw const MatrixNewDeviceRecoveryRequired();
        }
        _matrixRestorePending = true;
        try {
          // A legacy Business family can have no locally bound MXID yet. The
          // authenticated restore callback must obtain the broker grant and
          // derive the target before selecting any local Matrix scope.
          await restoreLocalMatrixSession!(identity);
        } catch (_) {
          if (generation != _generation) {
            await _bestEffortMatrixSuspend();
            return;
          }
          rethrow;
        }
        if (generation != _generation) {
          await _bestEffortMatrixSuspend();
          return;
        }
        _matrixRestorePending = false;
      }
      if (!matrix.isLoggedIn || _matrixRestorePending) {
        notifyStartupFailure(
            onFailure,
            const StartupFailureMetadata(
              category: SessionFailureCategory.unknown,
              boundary: StartupFailureBoundary.localRestore,
            ));
        // A local restore failure is not evidence that the business token was
        // revoked. Keep credentials and encrypted history; deny chat access.
        _set(const SessionBootstrapState(
          SessionBootstrapStatus.fatalError,
          message: '本地聊天会话尚未恢复。请解锁设备后重试；登录凭据已保留，未执行聊天数据清理。',
        ));
        return;
      }
      final expectedMatrixUser = await business.currentMatrixUserId();
      if (generation != _generation) return;
      if (expectedMatrixUser == null || expectedMatrixUser != matrix.userId) {
        notifyStartupFailure(
            onFailure,
            const StartupFailureMetadata(
              category: SessionFailureCategory.matrixIdentity,
              boundary: StartupFailureBoundary.localIdentity,
            ));
        _set(
          const SessionBootstrapState(
            SessionBootstrapStatus.fatalError,
            message: '本地登录身份不一致，请联系技术支持',
          ),
        );
        return;
      }
      // Both identities and the business session are verified. Matrix history
      // is already restored from disk; network sync must not block Messages.
      _set(
        SessionBootstrapState(
          businessResult == BusinessSessionRestore.offline
              ? SessionBootstrapStatus.offlineAuthenticated
              : SessionBootstrapStatus.authenticated,
        ),
      );
      if (generation != _generation || !_authenticated) return;
      try {
        await matrix.sync();
        if (generation != _generation) return;
      } on MatrixException catch (error) {
        if (generation != _generation) return;
        if (error.errcode == 'M_UNKNOWN_TOKEN' ||
            error.errcode == 'M_FORBIDDEN') {
          _set(
            const SessionBootstrapState(
              SessionBootstrapStatus.unauthenticated,
              message: '登录状态已失效，请重新登录',
            ),
          );
          await _clearLocalBusinessSession();
          if (generation != _generation) return;
          final suspended = await _bestEffortMatrixSuspend();
          if (generation != _generation) return;
          if (!suspended) {
            _set(
              const SessionBootstrapState(
                SessionBootstrapStatus.unauthenticated,
                message: _suspendFailureMessage,
              ),
            );
          }
          return;
        }
        rethrow;
      } on SocketException {
        if (generation != _generation) return;
        _set(
          const SessionBootstrapState(
            SessionBootstrapStatus.offlineAuthenticated,
          ),
        );
        return;
      } on TimeoutException {
        if (generation != _generation) return;
        _set(
          const SessionBootstrapState(
            SessionBootstrapStatus.offlineAuthenticated,
          ),
        );
        return;
      } on http.ClientException {
        if (generation != _generation) return;
        _set(
          const SessionBootstrapState(
            SessionBootstrapStatus.offlineAuthenticated,
          ),
        );
        return;
      }
      _set(
        SessionBootstrapState(
          businessResult == BusinessSessionRestore.offline
              ? SessionBootstrapStatus.offlineAuthenticated
              : SessionBootstrapStatus.authenticated,
        ),
      );
    } on MatrixNewDeviceRecoveryRequired {
      if (generation != _generation) return;
      _set(const SessionBootstrapState(
        SessionBootstrapStatus.recoveryRequired,
        message: '本机聊天身份无法验证。旧聊天数据会保留；建立新设备后，部分旧消息可能无法解密。',
      ));
    } on SocketException {
      if (generation != _generation) return;
      _offlineIfPossible();
    } on TimeoutException {
      if (generation != _generation) return;
      _offlineIfPossible();
    } on http.ClientException {
      if (generation != _generation) return;
      _offlineIfPossible();
    } catch (error) {
      if (generation != _generation) return;
      final failure =
          safeStartupFailure(error, boundary: StartupFailureBoundary.bootstrap);
      notifyStartupFailure(onFailure, failure);
      _set(SessionBootstrapState(
        SessionBootstrapStatus.fatalError,
        message: error is LoginStageException
            ? error.message
            : sessionFailureCategoryMessage(failure.category,
                stage: 'local_restore'),
      ));
    }
  }

  Future<void> logout() {
    final pending = _logoutFlight;
    if (pending != null) return pending.future;
    final flight = _logoutFlight = Completer<void>();
    flight.complete(_logout().whenComplete(() => _logoutFlight = null));
    return flight.future;
  }

  Future<void> _logout() async {
    clearMediaMemoryCaches();
    // 拉黑名单是账号级关系，登出即清空本地投影，避免影响下一个账号。
    blockedContacts.clear();
    _generation++;
    _matrixRestorePending = false;
    _bootstrapFlight = null;
    canShowCachedMessages = false;
    _set(const SessionBootstrapState(SessionBootstrapStatus.loading));
    await _clearAccountMomentsCache();
    await _clearLocalBusinessSession();
    final suspended = await _bestEffortMatrixSuspend();
    _set(SessionBootstrapState(SessionBootstrapStatus.unauthenticated,
        message: suspended ? null : _suspendFailureMessage));
  }

  Future<void> _clearAccountMomentsCache() async {
    try {
      // 与 MomentsPage 同一命名空间（matrix:<userId>）：登出清当前账号。
      final matrixUserId = await business.currentMatrixUserId();
      if (matrixUserId == null || matrixUserId.isEmpty) return;
      final repository = await CacheRepository.instance();
      await repository.momentsFor('matrix:$matrixUserId').clear();
    } catch (_) {
      // 缓存清理尽力而为，不阻断登出。
    }
  }

  void _offlineIfPossible() {
    _set(
      SessionBootstrapState(
        canShowCachedMessages && matrix.isLoggedIn
            ? SessionBootstrapStatus.offlineAuthenticated
            : SessionBootstrapStatus.unauthenticated,
      ),
    );
  }

  Future<void> _clearLocalBusinessSession() async {
    try {
      final revocation = await business.clearLocalSession();
      if (revocation != null) {
        unawaited(_revokeBusinessSession(revocation));
      }
    } catch (_) {}
  }

  Future<void> _revokeBusinessSession(
    BusinessSessionRevocation revocation,
  ) async {
    try {
      await revocation.revoke().timeout(remoteLogoutTimeout);
    } catch (_) {}
  }

  Future<bool> _bestEffortMatrixSuspend() async {
    try {
      await matrix.suspend();
      return true;
    } catch (_) {
      securityLogger.record(
        stage: MatrixSecurityStage.lifecycle,
        outcome: MatrixSecurityOutcome.failure,
        eventCode: MatrixSecurityCode.lifecycleSuspendFailed,
      );
      return false;
    }
  }

  static const _suspendFailureMessage = '聊天会话暂停失败，请重新打开应用后重试';

  void _set(SessionBootstrapState next) {
    if (_disposed) return;
    if (next.status == SessionBootstrapStatus.unauthenticated ||
        next.status == SessionBootstrapStatus.recoveryRequired ||
        next.status == SessionBootstrapStatus.fatalError) {
      canShowCachedMessages = false;
    }
    state = next;
    if (_foreground && _authenticated && business is BusinessSessionMonitor) {
      _sessionMonitorTimer ??= Timer.periodic(const Duration(seconds: 60),
          (_) => unawaited(checkSessionValidity()));
    } else {
      _sessionMonitorTimer?.cancel();
      _sessionMonitorTimer = null;
    }
    notifyListeners();
  }
}
