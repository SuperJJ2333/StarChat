import '../../core/business_phone_contracts.dart';
import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../../core/business_api_error.dart';
import '../../core/session_failure.dart';
import '../../core/startup_failure_metadata.dart';
import '../../core/business_auth_contracts.dart';
import '../../core/performance_trace.dart';

typedef LoginOperation = Future<void> Function(
    String username, String password);

enum MatrixIdentityDecision {
  firstLogin,
  reuse,
  reauthenticate,
  switchRequired,
}

final class MatrixAccountSwitchRequired implements Exception {
  const MatrixAccountSwitchRequired({
    required this.fromMxid,
    required this.toMxid,
  });

  final String fromMxid;
  final String toMxid;

  @override
  String toString() => 'MATRIX_ACCOUNT_SWITCH_REQUIRED';
}

/// Raised only after a conclusive local identity check finds that the old
/// encrypted device cannot be reused. No account or key material is exposed.
final class MatrixNewDeviceRecoveryRequired implements Exception {
  const MatrixNewDeviceRecoveryRequired();

  @override
  String toString() => 'MATRIX_NEW_DEVICE_RECOVERY_REQUIRED';
}

abstract interface class MatrixTokenLoginGateway {
  bool get isLoggedIn;
  bool get credentialsInvalid;
  String? get userId;
  String? get deviceId;
  Future<void> loginWithToken({
    required String loginToken,
    required Uri homeserver,
    String? deviceId,
  });
  Future<void> sync();
  Future<void> suspend();
  Future<void> clearLocalChatData();
}

abstract interface class MatrixAccountSelectionGateway {
  Future<void> selectAccount(String matrixUserId, Uri homeserver);
}

abstract interface class MatrixNewDeviceRecoveryGateway {
  /// Called only after the user confirms that the old store is kept intact.
  Future<void> confirmNewDeviceRecovery(String matrixUserId, Uri homeserver);
}

/// Production gateways validate the raw Matrix login response against this
/// Business-authorized identity before the SDK stores it or uploads keys.
abstract interface class MatrixExpectedIdentityTokenLoginGateway {
  Future<void> loginWithTokenForExpectedIdentity({
    required String expectedMatrixUserId,
    required String loginToken,
    required Uri homeserver,
    String? deviceId,
  });
}

final class DualDomainLoginService {
  DualDomainLoginService({
    required this.business,
    required this.matrix,
    required this.deviceKey,
    this.retainedHomeserver,
    this.completeMatrixSession,
    this.prepareLocalLogin,
    this.performanceRecorder,
    DateTime Function()? now,
  }) : now = now ?? DateTime.now;
  final DualDomainBusinessGateway business;
  final MatrixTokenLoginGateway matrix;
  final String Function() deviceKey;
  final Uri? retainedHomeserver;
  final Future<void> Function()? completeMatrixSession;
  final Future<void> Function()? prepareLocalLogin;
  final PerformanceTraceRecorder? performanceRecorder;
  String get _retainedHomeserver =>
      retainedHomeserver?.toString() ??
      (throw StateError('Account homeserver is not configured'));
  final DateTime Function() now;
  MatrixAccountSwitchRequired? _pendingAccountSwitch;
  (String, Uri)? _pendingNewDeviceRecovery;
  bool _pendingNewDeviceStorageCommitted = false;
  MatrixLoginGrant? _pendingGrant;
  DateTime? _pendingGrantExpiresAt;
  bool _operationRunning = false;
  DateTime? _retryAt;
  String _stage = 'business_login';

  PerformanceTrace? _homePerformanceTrace;

  PerformanceTrace? takeHomePerformanceTrace() {
    final trace = _homePerformanceTrace;
    _homePerformanceTrace = null;
    return trace;
  }

  Future<void> _run(Future<void> Function() operation) async {
    if (_operationRunning) {
      throw const BusinessApiException(
          statusCode: 409, code: 'LOGIN_IN_PROGRESS', message: '登录正在进行，请稍候');
    }
    if (_retryAt != null && _retryAt!.isAfter(now())) {
      final seconds = (_retryAt!.difference(now()).inMilliseconds / 1000)
          .ceil()
          .clamp(1, 86400);
      throw BusinessApiException(
          statusCode: 429,
          code: 'MATRIX_LOGIN_RATE_LIMITED',
          message: '聊天登录请求较频繁，请等待 $seconds 秒后重试',
          retryAfterSeconds: seconds);
    }
    _operationRunning = true;
    try {
      await operation();
    } on BusinessApiException catch (error) {
      if (error.statusCode == 429) {
        _retryAt = now().add(Duration(seconds: error.retryAfterSeconds ?? 60));
      }
      rethrow;
    } finally {
      _operationRunning = false;
    }
  }

  void _forgetPending() {
    _pendingAccountSwitch = null;
    _pendingNewDeviceRecovery = null;
    _pendingNewDeviceStorageCommitted = false;
    _pendingGrant = null;
    _pendingGrantExpiresAt = null;
  }

  /// Dismisses the recovery choice without changing the authenticated
  /// Business session, old Matrix store, or its Keychain material.
  Future<void> cancelNewDeviceRecovery() async {
    if (_operationRunning) {
      throw const BusinessApiException(
          statusCode: 409, code: 'LOGIN_IN_PROGRESS', message: '登录正在进行，请稍候');
    }
    _forgetPending();
  }

  Future<void> confirmNewDeviceAndLogin() => _run(() async {
        final pending = _pendingNewDeviceRecovery;
        if (pending == null) {
          throw StateError('No new-device recovery is pending');
        }
        final recovery = matrix;
        if (recovery is! MatrixNewDeviceRecoveryGateway) {
          throw const BusinessApiException(
              statusCode: 409,
              code: 'ACCOUNT_STORAGE_UNAVAILABLE',
              message: '此客户端无法安全恢复聊天设备，请升级后重试');
        }
        final (target, selectedHomeserver) = pending;
        _stage = 'local_identity';
        final currentBusinessMxid = await business.currentMatrixUserId();
        if (currentBusinessMxid != null && currentBusinessMxid != target) {
          throw StateError('Matrix recovery target changed');
        }
        // Obtain and validate authority before touching any local scope.
        var grant = await _issueGrant();
        if (grant.matrixUserId != target ||
            grant.homeserver != selectedHomeserver.toString()) {
          throw StateError('Matrix recovery grant identity changed');
        }
        _stage = 'account_storage';
        if (!_pendingNewDeviceStorageCommitted) {
          await (recovery as MatrixNewDeviceRecoveryGateway)
              .confirmNewDeviceRecovery(target, selectedHomeserver);
          _pendingNewDeviceStorageCommitted = true;
        } else {
          // A suspended client may still report isLoggedIn, while its access
          // has been revoked. Reopen the committed scope and refresh its
          // broker-authorized session on every retry without another archive.
          if (matrix.isLoggedIn && matrix.userId != target) {
            throw StateError('Recovered Matrix identity changed');
          }
          final selector = matrix;
          if (selector is! MatrixAccountSelectionGateway) {
            throw StateError('Recovered Matrix account cannot be selected');
          }
          await (selector as MatrixAccountSelectionGateway)
              .selectAccount(target, selectedHomeserver);
        }
        if ((matrix.userId != null && matrix.userId != target) ||
            (matrix.userId != null && matrix.deviceId == null)) {
          throw StateError('Recovered Matrix identity changed');
        }
        // Archive can be slow. A one-time grant must still be valid when sent.
        if (_pendingGrantExpiresAt == null ||
            !now().isBefore(_pendingGrantExpiresAt!)) {
          grant = await _issueGrant();
          if (grant.matrixUserId != target ||
              grant.homeserver != selectedHomeserver.toString()) {
            throw StateError('Matrix recovery grant identity changed');
          }
        }
        _pendingGrant = null;
        _pendingGrantExpiresAt = null;
        _stage = 'matrix_login';
        await _loginWithAuthorizedGrant(grant, target, selectedHomeserver,
            deviceId: matrix.deviceId);
        if (matrix.userId != target || matrix.deviceId == null) {
          throw StateError('Matrix login returned an unexpected identity');
        }
        _stage = 'identity_binding';
        await business.bindMatrixUserId(target);
        if (completeMatrixSession != null) {
          _stage = 'matrix_session';
          await completeMatrixSession!();
        }
        _stage = 'matrix_sync';
        await matrix.sync();
        _forgetPending();
      });

  Future<void> cancelAccountSwitch() async {
    if (_operationRunning) {
      throw const BusinessApiException(
          statusCode: 409, code: 'LOGIN_IN_PROGRESS', message: '登录正在进行，请稍候');
    }
    _operationRunning = true;
    try {
      _forgetPending();
      await business.logoutBusiness();
    } finally {
      _operationRunning = false;
    }
  }

  Future<MatrixLoginGrant> _issueGrant() async {
    _stage = 'matrix_grant';
    final start = now();
    try {
      final grant = await business.issueMatrixLoginToken();
      final expiresAt = start
          .add(Duration(seconds: grant.expiresIn.clamp(0, 60)))
          .subtract(const Duration(seconds: 5));
      if (!now().isBefore(expiresAt)) {
        throw const BusinessApiException(
            statusCode: 408,
            code: 'MATRIX_LOGIN_GRANT_EXPIRED',
            message: '聊天登录凭据已过期，请重试');
      }
      _pendingGrant = grant;
      _pendingGrantExpiresAt = expiresAt;
      return grant;
    } on BusinessApiException {
      rethrow;
    } catch (error, stackTrace) {
      Error.throwWithStackTrace(
          LoginStageException.fromCause(_stage, error), stackTrace);
    }
  }

  Future<void> _loginWithAuthorizedGrant(
      MatrixLoginGrant grant, String expectedMatrixUserId, Uri homeserver,
      {String? deviceId}) async {
    if (grant.matrixUserId != expectedMatrixUserId ||
        grant.homeserver != homeserver.toString()) {
      throw StateError('Matrix login grant identity changed');
    }
    final gateway = matrix;
    if (gateway is MatrixExpectedIdentityTokenLoginGateway) {
      await (gateway as MatrixExpectedIdentityTokenLoginGateway)
          .loginWithTokenForExpectedIdentity(
        expectedMatrixUserId: expectedMatrixUserId,
        loginToken: grant.loginToken,
        homeserver: homeserver,
        deviceId: deviceId,
      );
    } else {
      await matrix.loginWithToken(
        loginToken: grant.loginToken,
        homeserver: homeserver,
        deviceId: deviceId,
      );
    }
  }

  Future<void> _compensate({bool revokeBusiness = true}) async {
    try {
      if (revokeBusiness) await business.logoutBusiness();
    } catch (_) {/* Preserve original failure. */}
    try {
      await matrix.suspend();
    } catch (_) {/* Preserve original failure. */}
  }

  Future<void> login(String username, String password) =>
      _run(() => _login(() => business.loginBusiness(
          username: username,
          password: password,
          deviceKey: deviceKey(),
          deviceName: '畅聊移动端')));

  Future<void> loginPhone(String phone, String code,
          {String invitationCode = '',
          bool termsAccepted = false,
          bool Function()? shouldContinue}) =>
      _run(() => _login(() async {
            final gateway = business;
            if (gateway is! PhoneAuthGateway) {
              throw StateError('Phone login unavailable');
            }
            await (gateway as PhoneAuthGateway).phoneLogin(
                phone: phone,
                code: code,
                invitationCode: invitationCode,
                termsAccepted: termsAccepted,
                shouldContinue: shouldContinue,
                deviceKey: deviceKey(),
                deviceName: '畅聊移动端');
          }));

  Future<void> continuePhoneInvitation(
          String phone, String invitationTicket, String invitationCode,
          {bool termsAccepted = false, bool Function()? shouldContinue}) =>
      _run(() => _login(() async {
            final gateway = business;
            if (gateway is! PhoneInvitationContinuationGateway) {
              throw StateError('Phone invitation continuation unavailable');
            }
            await (gateway as PhoneInvitationContinuationGateway)
                .completePhoneLoginInvitation(
                    invitationTicket: invitationTicket,
                    phone: phone,
                    invitationCode: invitationCode,
                    termsAccepted: termsAccepted,
                    shouldContinue: shouldContinue,
                    deviceKey: deviceKey(),
                    deviceName: '畅聊移动端');
          }));

  Future<void> _login(Future<void> Function() authenticate) async {
    takeHomePerformanceTrace()?.finish(result: PerformanceResult.cancelled);
    final trace =
        performanceRecorder?.start(PerformanceOperationType.interactiveLogin);
    try {
      await _signIn(authenticate, trace);
      trace?.mark(PerformanceStage.matrixReady);
      _homePerformanceTrace = trace;
    } catch (_) {
      trace?.finish(result: PerformanceResult.failed);
      rethrow;
    }
  }

  Future<void> _signIn(
      Future<void> Function() authenticate, PerformanceTrace? trace) async {
    _forgetPending();
    _stage = 'account_storage';
    try {
      await prepareLocalLogin?.call();
    } catch (error, stackTrace) {
      // No remote login has happened; do not compensate or mutate local state.
      Error.throwWithStackTrace(
          LoginStageException.fromCause(_stage, error), stackTrace);
    }
    _stage = 'business_login';
    await authenticate();
    trace?.mark(PerformanceStage.businessAuthenticated);
    try {
      if (matrix is MatrixAccountSelectionGateway) {
        await _loginRetained();
        return;
      }
      _stage = 'local_identity';
      final boundMatrixUserId = await business.currentMatrixUserId();
      if (matrix.isLoggedIn && !matrix.credentialsInvalid) {
        if (boundMatrixUserId != null && matrix.userId == boundMatrixUserId) {
          _stage = 'matrix_sync';
          await matrix.sync();
          _stage = 'identity_binding';
          await business.bindMatrixUserId(boundMatrixUserId);
          return;
        }
        if (boundMatrixUserId != null && matrix.userId != boundMatrixUserId) {
          throw _requireAccountSwitch(
            fromMxid: matrix.userId!,
            toMxid: boundMatrixUserId,
          );
        }
      }
      final grant = await _issueGrant();
      if (matrix.isLoggedIn && matrix.userId != grant.matrixUserId) {
        throw _requireAccountSwitch(
          fromMxid: matrix.userId!,
          toMxid: grant.matrixUserId,
        );
      }
      if (!matrix.isLoggedIn || matrix.credentialsInvalid) {
        _pendingGrant = null;
        _pendingGrantExpiresAt = null;
        _stage = 'matrix_login';
        await _loginWithAuthorizedGrant(
            grant, grant.matrixUserId, Uri.parse(grant.homeserver),
            deviceId: matrix.deviceId);
      }
      if (matrix.userId != grant.matrixUserId) {
        throw StateError('Matrix login returned an unexpected identity');
      }
      _stage = 'matrix_sync';
      await matrix.sync();
      _stage = 'identity_binding';
      await business.bindMatrixUserId(grant.matrixUserId);
      _forgetPending();
    } on MatrixAccountSwitchRequired {
      rethrow;
    } on MatrixNewDeviceRecoveryRequired {
      rethrow;
    } catch (error, stackTrace) {
      _forgetPending();
      final network = (error is LoginStageException && error.network) ||
          error is SocketException ||
          error is TimeoutException ||
          error is http.ClientException;
      final pendingCompletion = error is BusinessApiException &&
          error.code == 'MATRIX_SESSION_REVOKE_PENDING';
      if (!network && !pendingCompletion) await _compensate();
      if (error is BusinessApiException || error is LoginStageException) {
        Error.throwWithStackTrace(error, stackTrace);
      }
      // Only fixed stage names are exposed. Never stringify the original error.
      Error.throwWithStackTrace(
          LoginStageException.fromCause(_stage, error), stackTrace);
    }
  }

  /// Caller must first validate the retained business session with the server.
  /// If its legacy Matrix binding is absent, the broker grant supplies the
  /// account identity before any local scope is opened.
  Future<void> restoreAuthenticatedSession(String? expectedMatrixUserId) =>
      _run(() async {
        _forgetPending();
        _stage = 'local_identity';
        try {
          await _loginRetained(expectedMatrixUserId: expectedMatrixUserId);
        } catch (error, stackTrace) {
          if (error is! MatrixNewDeviceRecoveryRequired) _forgetPending();
          // A local recovery failure does not revoke an authenticated family.
          if (error is BusinessApiException ||
              error is LoginStageException ||
              error is MatrixNewDeviceRecoveryRequired) {
            Error.throwWithStackTrace(error, stackTrace);
          }
          Error.throwWithStackTrace(
              LoginStageException.fromCause(_stage, error), stackTrace);
        }
      });

  Future<void> _loginRetained({String? expectedMatrixUserId}) async {
    final selector = matrix as MatrixAccountSelectionGateway;
    _stage = 'local_identity';
    var target = await business.currentMatrixUserId();
    if (expectedMatrixUserId != null && target != expectedMatrixUserId) {
      throw StateError('Matrix login returned an unexpected identity');
    }
    // The server's broker grant must authorize the account and homeserver
    // before any retained local store is selected or a recovery choice shown.
    var grant = await _issueGrant();
    target ??= grant.matrixUserId;
    if (grant.matrixUserId != target ||
        grant.homeserver != _retainedHomeserver) {
      throw StateError('Matrix login grant identity changed');
    }
    if (matrix.userId != target) {
      _stage = 'account_storage';
      final selectedHomeserver = Uri.parse(_retainedHomeserver);
      try {
        await selector.selectAccount(target, selectedHomeserver);
      } on MatrixNewDeviceRecoveryRequired {
        _pendingNewDeviceRecovery = (target, selectedHomeserver);
        rethrow;
      }
    }
    // A new business family must consume a broker grant even if the previous
    // Matrix token still works. Otherwise its older tokens would stay online.
    if (_pendingGrantExpiresAt == null ||
        !now().isBefore(_pendingGrantExpiresAt!)) {
      grant = await _issueGrant();
    }
    if (grant.matrixUserId != target ||
        grant.homeserver != _retainedHomeserver) {
      throw StateError('Matrix login grant identity changed');
    }
    _pendingGrant = null;
    _pendingGrantExpiresAt = null;
    _stage = 'matrix_login';
    await _loginWithAuthorizedGrant(grant, target, Uri.parse(grant.homeserver),
        deviceId: matrix.deviceId);
    if (matrix.userId != target || matrix.deviceId == null) {
      throw StateError('Matrix login returned an unexpected identity');
    }
    _stage = 'identity_binding';
    await business.bindMatrixUserId(target);
    if (completeMatrixSession != null) {
      _stage = 'matrix_session';
      await completeMatrixSession!();
    }
    _stage = 'matrix_sync';
    await matrix.sync();
    _forgetPending();
  }

  Future<void> confirmAccountSwitchAndLogin() => _run(() async {
        final pending = _pendingAccountSwitch;
        if (pending == null) {
          throw StateError('No Matrix account switch is pending');
        }
        var grant = _pendingGrant;
        if (grant == null ||
            _pendingGrantExpiresAt == null ||
            !now().isBefore(_pendingGrantExpiresAt!)) {
          grant = await _issueGrant();
        }
        if (grant.matrixUserId != pending.toMxid) {
          _forgetPending();
          throw StateError('Matrix account switch target changed');
        }
        // This authorization belongs only to this attempt. Invalidate before any
        // destructive action or network submission; uncertain consumption is final.
        _forgetPending();
        try {
          _stage = 'switch_local_clear';
          if (matrix is! MatrixAccountSelectionGateway) {
            throw const BusinessApiException(
                statusCode: 409,
                code: 'ACCOUNT_STORAGE_UNAVAILABLE',
                message: '此客户端无法安全切换账号，请升级后重试');
          }
          await (matrix as MatrixAccountSelectionGateway)
              .selectAccount(pending.toMxid, Uri.parse(grant.homeserver));
          _stage = 'matrix_login';
          await _loginWithAuthorizedGrant(
              grant, pending.toMxid, Uri.parse(grant.homeserver));
          if (matrix.userId != pending.toMxid || matrix.deviceId == null) {
            throw StateError('Matrix login returned an unexpected identity');
          }
          _stage = 'matrix_sync';
          await matrix.sync();
          _stage = 'identity_binding';
          await business.bindMatrixUserId(pending.toMxid);
        } catch (error, stackTrace) {
          final network = error is SocketException ||
              error is TimeoutException ||
              error is http.ClientException;
          await _compensate(revokeBusiness: !network);
          if (error is BusinessApiException) {
            Error.throwWithStackTrace(error, stackTrace);
          }
          Error.throwWithStackTrace(
              LoginStageException.fromCause(_stage, error), stackTrace);
        }
      });

  MatrixAccountSwitchRequired _requireAccountSwitch({
    required String fromMxid,
    required String toMxid,
  }) {
    final required = MatrixAccountSwitchRequired(
      fromMxid: fromMxid,
      toMxid: toMxid,
    );
    _pendingAccountSwitch = required;
    return required;
  }
}

final class LoginStageException implements Exception, StartupFailureProvider {
  const LoginStageException(this.stage,
      {this.network = false,
      this.category = SessionFailureCategory.unknown,
      this.failureMetadata});
  factory LoginStageException.fromCause(String stage, Object error) {
    if (error is LoginStageException) return error;
    final loginStage = StartupLoginStage.fromLocalStage(stage);
    final failure = safeStartupFailure(error,
            boundary:
                loginStage?.boundary ?? StartupFailureBoundary.localRestore)
        .withLoginStage(loginStage);
    final category = failure.category;
    return LoginStageException(stage,
        network: category == SessionFailureCategory.network,
        category: category,
        failureMetadata: failure);
  }
  final SessionFailureCategory category;
  final StartupFailureMetadata? failureMetadata;
  @override
  StartupFailureMetadata get startupFailure =>
      failureMetadata ??
      StartupFailureMetadata(
        category: network ? SessionFailureCategory.network : category,
        boundary: StartupLoginStage.fromLocalStage(stage)?.boundary ??
            StartupFailureBoundary.localRestore,
        loginStage: StartupLoginStage.fromLocalStage(stage),
      );
  final String stage;
  final bool network;
  String get diagnosticCode =>
      const {
        'local_identity': 'L01',
        'matrix_grant': 'L02',
        'switch_local_clear': 'L03',
        'matrix_login': 'L04',
        'matrix_sync': 'L05',
        'identity_binding': 'L06',
        'account_storage': 'L07',
        'matrix_session': 'L08',
      }[stage] ??
      'L00';
  String get message => sessionFailureCategoryMessage(
      network ? SessionFailureCategory.network : category,
      stage: stage);
}

enum LoginStatus { idle, loading, succeeded, failed }

final class LoginAuthenticationException implements Exception {
  const LoginAuthenticationException();
}

final class LoginState {
  const LoginState(this.status, {this.message, this.retryAfterSeconds});
  final LoginStatus status;
  final String? message;
  final int? retryAfterSeconds;
}

final class LoginController extends ChangeNotifier {
  LoginController({
    required this.operation,
    Future<void> Function(Duration)? delay,
  }) : delay = delay ?? Future.delayed;
  factory LoginController.dualDomain({
    required DualDomainBusinessGateway business,
    required MatrixTokenLoginGateway matrix,
    required String Function() deviceKey,
    Future<void> Function(Duration)? delay,
  }) {
    final service = DualDomainLoginService(
      business: business,
      matrix: matrix,
      deviceKey: deviceKey,
    );
    return LoginController(operation: service.login, delay: delay);
  }
  final LoginOperation operation;
  final Future<void> Function(Duration) delay;
  LoginState state = const LoginState(LoginStatus.idle);
  String? _username, _password;
  Future<bool> submit(String username, String password) async {
    if (state.status == LoginStatus.loading) return false;
    _username = username;
    _password = password;
    state = const LoginState(LoginStatus.loading);
    notifyListeners();
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        await operation(username, password);
        state = const LoginState(LoginStatus.succeeded);
        notifyListeners();
        return true;
      } on LoginAuthenticationException {
        state = const LoginState(LoginStatus.failed, message: '账号或密码错误');
        notifyListeners();
        return false;
      } on BusinessApiException catch (error) {
        state = LoginState(
          LoginStatus.failed,
          message: error.statusCode == 401 ? '账号或密码错误' : error.message,
          retryAfterSeconds: error.statusCode == 429
              ? (error.retryAfterSeconds ?? 60).clamp(1, 86400)
              : null,
        );
        notifyListeners();
        return false;
      } on SocketException catch (_) {
        if (attempt < 2) {
          await delay(Duration(milliseconds: 250 * (1 << attempt)));
          continue;
        }
        state = const LoginState(LoginStatus.failed, message: '网络连接不稳定，请重试');
        notifyListeners();
        return false;
      } on TimeoutException catch (_) {
        if (attempt < 2) {
          await delay(Duration(milliseconds: 250 * (1 << attempt)));
          continue;
        }
        state = const LoginState(LoginStatus.failed, message: '网络连接不稳定，请重试');
        notifyListeners();
        return false;
      } on http.ClientException catch (_) {
        if (attempt < 2) {
          await delay(Duration(milliseconds: 250 * (1 << attempt)));
          continue;
        }
        state = const LoginState(LoginStatus.failed, message: '网络连接不稳定，请重试');
        notifyListeners();
        return false;
      } on LoginStageException catch (error) {
        state = LoginState(LoginStatus.failed, message: error.message);
        notifyListeners();
        return false;
      } on MatrixAccountSwitchRequired {
        rethrow;
      } on MatrixNewDeviceRecoveryRequired {
        rethrow;
      } catch (_) {
        state = const LoginState(LoginStatus.failed, message: '服务暂时不可用，请稍后重试');
        notifyListeners();
        return false;
      }
    }
    return false;
  }

  Future<bool> retryNow() => submit(_username ?? '', _password ?? '');
}
