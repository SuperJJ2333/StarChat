import 'dart:async';
import 'package:flutter/cupertino.dart';

import '../../core/app_connection_status.dart';
import '../foundation/wechat_tokens.dart';

final class NetworkStatusCapsule extends StatelessWidget {
  const NetworkStatusCapsule(
      {super.key,
      required this.onRetry,
      this.reconnecting = false,
      this.disabled = false,
      this.label});
  final VoidCallback onRetry;
  final bool reconnecting, disabled;
  final String? label;
  @override
  Widget build(BuildContext context) {
    final text = label ?? (reconnecting ? '正在重新连接' : '网络不可用，点击重试');
    return Center(
        child: GestureDetector(
            onTap: disabled ? null : onRetry,
            child: Semantics(
                button: !disabled,
                label: text,
                child: DecoratedBox(
                    decoration: BoxDecoration(
                        color: WeChatColors.resolve(
                            context, WeChatColors.networkCapsuleSurface),
                        borderRadius:
                            BorderRadius.circular(WeChatRadius.networkCapsule),
                        border: Border.all(
                            color: WeChatColors.resolve(
                                context, WeChatColors.networkCapsuleBorder))),
                    child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: WeChatSpacing.networkCapsuleHorizontal,
                            vertical: WeChatSpacing.networkCapsuleVertical),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Icon(
                              reconnecting
                                  ? CupertinoIcons.arrow_2_circlepath
                                  : CupertinoIcons.wifi_slash,
                              size: WeChatTypography.callout),
                          const SizedBox(
                              width: WeChatSpacing.networkCapsuleIconGap),
                          Flexible(
                              child: Text(text, maxLines: 2, softWrap: true))
                        ]))))));
  }
}

/// Keep one notice owner while session recovery and Matrix sync overlap.
/// This wrapper stays mounted across verification to preserve local routes.
final class SessionNetworkScope extends InheritedWidget {
  const SessionNetworkScope({
    super.key,
    required this.sessionOffline,
    required this.cachedShell,
    required super.child,
  });

  final bool sessionOffline;
  final bool cachedShell;

  @override
  bool updateShouldNotify(SessionNetworkScope oldWidget) =>
      sessionOffline != oldWidget.sessionOffline ||
      cachedShell != oldWidget.cachedShell;
}

final class WeChatNetworkStatusCapsule extends StatelessWidget {
  WeChatNetworkStatusCapsule(
      {super.key, AppConnectionStatusHub? hub, this.showConnecting = true})
      : hub = hub ?? AppConnectionStatusHub.shared;
  final AppConnectionStatusHub hub;

  /// false 时“正在连接”不渲染胶囊（媒体查看器等处保持原行为可传 true）。
  final bool showConnecting;

  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<AppConnectionStatus>(
          valueListenable: hub.status,
          builder: (context, status, _) {
            final session = context
                .dependOnInheritedWidgetOfExactType<SessionNetworkScope>();
            if (session?.sessionOffline == true ||
                (session?.cachedShell == true &&
                    status == AppConnectionStatus.loadingAccount)) {
              return const SizedBox.shrink();
            }
            final label = switch (status) {
              AppConnectionStatus.loadingAccount => '正在加载账号数据',
              AppConnectionStatus.offline => '网络不可用，联网后自动重试',
              AppConnectionStatus.connecting => showConnecting ? '正在连接…' : null,
              AppConnectionStatus.serviceUnavailable => '服务暂时不可用',
              _ => null,
            };
            if (label == null) return const SizedBox.shrink();
            final busy = status == AppConnectionStatus.connecting ||
                status == AppConnectionStatus.loadingAccount;
            return Semantics(
                liveRegion: true,
                label: label,
                child: NetworkStatusCapsule(
                    key: const Key('network-status-capsule'),
                    label: label,
                    reconnecting: busy,
                    disabled: busy,
                    onRetry: () => unawaited(hub.retry().catchError((_) {}))));
          });
}
