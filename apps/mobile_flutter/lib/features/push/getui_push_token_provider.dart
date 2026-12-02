import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../core/notification/notification_diagnostics.dart';
import 'push_token_provider.dart';

/// 个推 Token（CID）提供方。
///
/// 隐私门槛（构造前由组合根检查，本类不重复判断）：
/// 1. 仅 Android；
/// 2. 用户已持久化同意隐私政策（PrivacyConsentStore）——原生入口也会
///    核验此状态，同意后才调用 preInit 和 initialize；
/// 3. 未同意/初始化失败 → token 为 null，不注册 pusher，聊天不受影响。
///
/// CID 即 Matrix pusher 的 pushkey（设备级绑定；登出=删 pusher，
/// 绝不做手机号/用户名 alias）。
///
/// CID 竞态修复：PushManager.initialize 后 CID 异步返回（可能数秒）。
/// [token] 在 CID 为空时短暂等待（轮询 ≤ [cidWaitTimeout]），避免
/// 首次注册时永远拿到 null；[tokenUpdates] 依赖原生 onListen 回放 +
/// CID 事件补注册。initialize 失败可重试（不一旦置 true）。
final class GetuiPushTokenProvider implements PassivePushTokenLookup {
  GetuiPushTokenProvider(
      {NotificationDiagnostics? diagnostics,
      this.verifiedSession,
      this.isScopeCurrent})
      : diagnostics = diagnostics ?? NotificationDiagnostics.shared {
    verifiedSession?.addListener(_observeVerification);
    _observeVerification();
  }

  static const _methodChannel = MethodChannel('chatflow/getui');
  static const _eventChannel = EventChannel('chatflow/getui/events');

  /// 一次原生初始化或一轮完整 CID 查询的等待上限。
  static const cidWaitTimeout = Duration(seconds: 8);
  static const _cidPollInterval = Duration(milliseconds: 500);

  final NotificationDiagnostics diagnostics;
  final ValueListenable<bool>? verifiedSession;
  final bool Function()? isScopeCurrent;

  /// null 表示尚未显式启动，false 表示初始化中或上次失败。
  bool? _initResult;
  Future<bool>? _initializing;
  bool _disposed = false;
  bool _verificationRevoked = false;

  bool get _started => _initResult != null;

  void _observeVerification() {
    // A later login owns a new provider, even if it reuses this notifier.
    if (verifiedSession?.value == false) _verificationRevoked = true;
  }

  @override
  bool get registrationAllowed =>
      !_disposed && !_verificationRevoked && (isScopeCurrent?.call() ?? true);

  /// 原生入口在同意后保证 preInit 已完成，再执行 CID 注册。
  /// 必须在持久化同意之后调用。失败后置 false，允许后续重试。
  Future<bool> initialize() {
    if (!registrationAllowed) return Future.value(false);
    if (isInitialized) return Future.value(true);
    _initResult ??= false;
    return _initializing ??= _initializeOnce().whenComplete(() {
      _initializing = null;
    });
  }

  Future<bool> _initializeOnce() async {
    try {
      final ok = await _methodChannel
          .invokeMethod<bool>('initialize')
          .timeout(cidWaitTimeout, onTimeout: () => false);
      if (!registrationAllowed) return false;
      _initResult = ok == true;
      diagnostics.record(
          NotificationDiagStage.push, 'getui initialize: ${ok == true}');
      return _initResult!;
    } catch (error) {
      if (!registrationAllowed) return false;
      _initResult = false;
      diagnostics.record(NotificationDiagStage.push,
          'getui initialize failed: ${error.runtimeType}');
      return false;
    }
  }

  bool get isInitialized => !_disposed && _initResult == true;

  /// CID 存在性探针（诊断页用）：单次查询不等待；只回答有/无，
  /// 调用方绝不渲染返回的原值。
  Future<bool> hasCid() async {
    final cid =
        await _invokeGetCid().timeout(cidWaitTimeout, onTimeout: () => null);
    return cid != null && cid.isNotEmpty;
  }

  @override
  Future<String?> token() async {
    // Only the consent-checked startup may arm retries for this session.
    if (!registrationAllowed || !_started) return null;
    if (!isInitialized && !await initialize()) return null;
    return _waitForCid(passive: false);
  }

  @override
  Future<String?> existingToken() => _waitForCid(passive: true);

  Future<String?> _waitForCid({required bool passive}) async {
    if (_disposed || !_started) return null;
    // One deadline covers native replies and the gaps between polls, including
    // a last read that starts just before the eight-second budget ends.
    final deadline = Completer<String?>();
    final timer = Timer(cidWaitTimeout, () => deadline.complete(null));
    try {
      bool allowed() => !_disposed && (passive || registrationAllowed);
      while (allowed() && !deadline.isCompleted) {
        final cid = await Future.any([_invokeGetCid(), deadline.future]);
        if (!allowed() || deadline.isCompleted) return null;
        if (cid != null && cid.isNotEmpty) return cid;
        if (!isInitialized) return null;
        await Future.any<void>(
            [Future<void>.delayed(_cidPollInterval), deadline.future]);
      }
      return null;
    } finally {
      timer.cancel();
    }
  }

  Future<String?> _invokeGetCid() async {
    if (_disposed) return null;
    try {
      final value = await _methodChannel.invokeMethod<String>('getCid');
      return _disposed ? null : value;
    } catch (_) {
      return null;
    }
  }

  @override
  Stream<String?> tokenUpdates() => _eventChannel.receiveBroadcastStream().map(
        (event) {
          if (registrationAllowed && event is Map && event['type'] == 'cid') {
            final cid = event['cid'];
            return cid is String && cid.isNotEmpty ? cid : null;
          }
          return null;
        },
      ).where((cid) => cid != null);

  @override
  Future<void> dispose() async {
    _disposed = true;
    verifiedSession?.removeListener(_observeVerification);
  }
}
