import 'dart:async';

import 'package:flutter/cupertino.dart';

import 'core/app_connection_status.dart';
import 'core/session_bootstrap_controller.dart';
import 'core/business_auth_contracts.dart';
import 'ui/components/modern_action_button.dart';
import 'ui/components/network_status_capsule.dart';

final class SessionGate extends StatefulWidget {
  const SessionGate({
    super.key,
    required this.controller,
    required this.unauthenticatedBuilder,
    required this.authenticatedBuilder,
    this.cachedMessagesBuilder,
    this.localSessionBuilder,
    this.onConfirmNewDeviceRecovery,
  });

  final SessionBootstrapController controller;
  final WidgetBuilder unauthenticatedBuilder;
  final WidgetBuilder authenticatedBuilder;

  /// This builder must expose only local, read-only presentation. Scrolling is
  /// allowed while the controller's existing identity eligibility is true.
  final WidgetBuilder? cachedMessagesBuilder;

  /// Same account shell for eligible local loading and verified authentication.
  /// The false phase permits only local navigation and durable text drafts.
  final Widget Function(BuildContext context, bool verified)?
      localSessionBuilder;
  final Future<void> Function()? onConfirmNewDeviceRecovery;

  @override
  State<SessionGate> createState() => _SessionGateState();
}

final class _SessionGateState extends State<SessionGate>
    with WidgetsBindingObserver {
  String? _shownSessionMessage;
  late bool _wasAuthenticated;
  Object? _lastAccountIdentity;
  bool _rootResetPending = false;
  bool _recoveryBusy = false;
  bool _recoveryDeferred = false;
  String? _recoveryError;

  Future<void> _confirmNewDeviceRecovery() async {
    final confirm = widget.onConfirmNewDeviceRecovery;
    if (confirm == null || _recoveryBusy) return;
    setState(() {
      _recoveryBusy = true;
      _recoveryError = null;
    });
    try {
      await confirm();
      await widget.controller.bootstrapAfterConfirmedNewDevice();
    } catch (_) {
      if (mounted) {
        setState(() => _recoveryError = '建立新设备未完成，旧聊天数据已保留，请重试');
      }
    } finally {
      if (mounted) setState(() => _recoveryBusy = false);
    }
  }

  Object get _accountIdentity => (
        widget.controller.matrix.userId,
        widget.controller.matrix.deviceId,
        switch (widget.controller.business) {
          BusinessSessionMonitor monitor => monitor.sessionEpoch,
          _ => null,
        },
      );

  bool get _accountAccessible =>
      _isAuthenticated ||
      (widget.controller.state.status == SessionBootstrapStatus.loading &&
          widget.controller.canShowCachedMessages);

  bool get _isAuthenticated => switch (widget.controller.state.status) {
        SessionBootstrapStatus.authenticated ||
        SessionBootstrapStatus.offlineAuthenticated =>
          true,
        _ => false,
      };

  @override
  void initState() {
    super.initState();
    _wasAuthenticated = _accountAccessible;
    _lastAccountIdentity = _accountIdentity;
    WidgetsBinding.instance.addObserver(this);
    widget.controller.addListener(_changed);
    _showSessionMessage();
  }

  @override
  void didUpdateWidget(covariant SessionGate oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
      if (_wasAuthenticated) _clearOldAccountRoutes();
      _lastAccountIdentity = _accountIdentity;
      _wasAuthenticated = _accountAccessible;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.controller.removeListener(_changed);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    widget.controller.setForeground(state == AppLifecycleState.resumed);
    if (state == AppLifecycleState.resumed) {
      widget.controller.checkSessionValidity();
    }
  }

  void _changed() {
    if (widget.controller.state.status !=
        SessionBootstrapStatus.recoveryRequired) {
      _recoveryDeferred = false;
      _recoveryError = null;
    }
    final authenticated = _accountAccessible;
    if (_wasAuthenticated &&
        (!authenticated || _lastAccountIdentity != _accountIdentity)) {
      _clearOldAccountRoutes();
    }
    _lastAccountIdentity = _accountIdentity;
    _wasAuthenticated = authenticated;
    setState(() {});
    _showSessionMessage();
  }

  void _clearOldAccountRoutes() {
    if (_rootResetPending) return;
    _rootResetPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _rootResetPending = false;
      if (!mounted) return;
      Navigator.maybeOf(context, rootNavigator: true)
          ?.popUntil((route) => route.isFirst);
    });
  }

  void _showSessionMessage() {
    final state = widget.controller.state;
    final message = state.message;
    if (state.status != SessionBootstrapStatus.unauthenticated) {
      _shownSessionMessage = null;
      return;
    }
    if (message == null || message == _shownSessionMessage) return;
    _shownSessionMessage = message;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          widget.controller.state.message != message ||
          widget.controller.state.status !=
              SessionBootstrapStatus.unauthenticated) {
        return;
      }
      showCupertinoDialog<void>(
          context: context,
          builder: (dialogContext) => CupertinoAlertDialog(
                  title: const Text('账号已退出'),
                  content: Text(message),
                  actions: [
                    CupertinoDialogAction(
                        onPressed: () => Navigator.of(dialogContext).pop(),
                        child: const Text('知道了'))
                  ]));
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.controller.state;
    final localBuilder = widget.localSessionBuilder;
    if (localBuilder != null && _accountAccessible) {
      return _AuthenticatedLayer(
        offline: state.status == SessionBootstrapStatus.offlineAuthenticated,
        controller: widget.controller,
        cachedShell: true,
        child: localBuilder(context, _isAuthenticated),
      );
    }
    // Authentication boundaries replace the old subtree immediately. A fading
    // outgoing account view must not remain visible or actionable after revoke.
    return switch (state.status) {
      SessionBootstrapStatus.loading =>
        widget.controller.canShowCachedMessages &&
                widget.cachedMessagesBuilder != null
            ? widget.cachedMessagesBuilder!(context)
            : const _SessionLoadingPage(),
      SessionBootstrapStatus.authenticated => _AuthenticatedLayer(
          offline: false,
          controller: widget.controller,
          child: widget.authenticatedBuilder(context),
        ),
      SessionBootstrapStatus.offlineAuthenticated => _AuthenticatedLayer(
          offline: true,
          controller: widget.controller,
          child: widget.authenticatedBuilder(context),
        ),
      SessionBootstrapStatus.unauthenticated =>
        widget.unauthenticatedBuilder(context),
      SessionBootstrapStatus.recoveryRequired => CupertinoPageScaffold(
          navigationBar: const CupertinoNavigationBar(middle: Text('恢复聊天身份')),
          child: SafeArea(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(CupertinoIcons.lock_shield, size: 42),
                    const SizedBox(height: 16),
                    const Text('本机聊天身份无法验证', textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    const Text('旧聊天数据将保留', textAlign: TextAlign.center),
                    const SizedBox(height: 8),
                    const Text('建立新设备后，部分旧消息可能无法解密；其他设备可能因单设备登录规则退出。',
                        textAlign: TextAlign.center),
                    if (_recoveryError != null) ...[
                      const SizedBox(height: 12),
                      Text(_recoveryError!, textAlign: TextAlign.center),
                    ],
                    const SizedBox(height: 20),
                    if (_recoveryDeferred) ...[
                      const Text('旧数据已保留，您可以稍后继续恢复。'),
                      CupertinoButton(
                        onPressed: () =>
                            setState(() => _recoveryDeferred = false),
                        child: const Text('继续恢复'),
                      ),
                    ] else ...[
                      if (widget.onConfirmNewDeviceRecovery != null)
                        CupertinoButton.filled(
                          onPressed:
                              _recoveryBusy ? null : _confirmNewDeviceRecovery,
                          child: const Text('保留旧库并建立新设备'),
                        ),
                      CupertinoButton(
                        onPressed: _recoveryBusy
                            ? null
                            : () => setState(() => _recoveryDeferred = true),
                        child: const Text('暂不恢复'),
                      ),
                    ],
                    CupertinoButton(
                      onPressed:
                          _recoveryBusy ? null : widget.controller.bootstrap,
                      child: const Text('重试原身份'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      SessionBootstrapStatus.fatalError => CupertinoPageScaffold(
          child: SafeArea(
            child: Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(state.message ?? '无法恢复登录状态'),
                  const SizedBox(height: 12),
                  ModernActionButton(
                    icon: CupertinoIcons.refresh,
                    label: '重试',
                    onPressed: widget.controller.bootstrap,
                  ),
                ],
              ),
            ),
          ),
        ),
    };
  }
}

final class _AuthenticatedLayer extends StatelessWidget {
  const _AuthenticatedLayer({
    required this.offline,
    required this.controller,
    required this.child,
    this.cachedShell = false,
  });
  final bool offline;
  final SessionBootstrapController controller;
  final Widget child;
  final bool cachedShell;

  @override
  Widget build(BuildContext context) => Stack(
        fit: StackFit.expand,
        children: [
          SessionNetworkScope(
            sessionOffline: offline,
            cachedShell: cachedShell,
            child: child,
          ),
          if (offline)
            Positioned(
              top: MediaQuery.paddingOf(context).top + 8,
              left: 16,
              right: 16,
              child: cachedShell
                  ? _CachedSessionNotice(
                      key: ObjectKey(controller), controller: controller)
                  : NetworkStatusCapsule(
                      key: const ValueKey('offline-capsule'),
                      onRetry: controller.bootstrap,
                    ),
            ),
        ],
      );
}

/// Session fallback can mean a single timed-out request, including Matrix
/// sync. Let the foreground heartbeat recheck before reporting an outage.
final class _CachedSessionNotice extends StatefulWidget {
  const _CachedSessionNotice({super.key, required this.controller});
  final SessionBootstrapController controller;

  @override
  State<_CachedSessionNotice> createState() => _CachedSessionNoticeState();
}

final class _CachedSessionNoticeState extends State<_CachedSessionNotice> {
  late final Timer _check;
  late final Timer _grace;
  bool _expired = false;

  @override
  void initState() {
    super.initState();
    _check = Timer(const Duration(seconds: 2), () {
      if (widget.controller.state.status ==
          SessionBootstrapStatus.offlineAuthenticated) {
        unawaited(widget.controller.checkSessionValidity());
      }
    });
    _grace = Timer(
        const Duration(seconds: 5), () => setState(() => _expired = true));
  }

  @override
  void dispose() {
    _check.cancel();
    _grace.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<AppConnectionStatus>(
        valueListenable: AppConnectionStatusHub.shared.status,
        builder: (context, status, _) {
          final offline = status == AppConnectionStatus.offline;
          if (!offline && !_expired) return const SizedBox.shrink();
          return NetworkStatusCapsule(
            key: const ValueKey('offline-capsule'),
            label: offline ? '网络不可用，点击重试' : '连接尚未恢复，点击重试',
            onRetry: widget.controller.bootstrap,
          );
        },
      );
}

final class _SessionLoadingPage extends StatelessWidget {
  const _SessionLoadingPage();

  @override
  Widget build(BuildContext context) => const CupertinoPageScaffold(
        navigationBar: CupertinoNavigationBar(middle: Text('消息')),
        child: SafeArea(
          child: Center(child: Text('正在恢复本机会话…')),
        ),
      );
}
