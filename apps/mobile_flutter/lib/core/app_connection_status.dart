import 'dart:async';

import 'package:flutter/foundation.dart';

enum AppConnectionStatus {
  unknown,
  connecting,
  offline,
  connected,
  serviceUnavailable,
  loadingAccount,
}

/// Product-level connectivity state. It intentionally knows nothing about
/// Matrix, HTTP, accounts, or business operations.
final class AppConnectionStatusHub {
  AppConnectionStatusHub._();
  static final shared = AppConnectionStatusHub._();

  // The Matrix SDK retries after three seconds. Allow the next response to
  // arrive before surfacing a first-sync error.
  static const _initialSyncErrorGrace = Duration(seconds: 5);

  final _status = ValueNotifier(AppConnectionStatus.unknown);
  ValueListenable<AppConnectionStatus> get status => _status;
  Object? _owner;
  VoidCallback? _removeListener;
  Future<void> Function()? _retry;
  Future<void>? _retryFlight;

  void bind<T>(Object owner, ValueListenable<T> source,
      AppConnectionStatus Function(T) map,
      {Future<void> Function()? onRetry}) {
    _removeListener?.call();
    _retryFlight = null;
    _owner = owner;
    _retry = onRetry;
    var initialSyncPending = true;
    var hasSeenInitialFailure = false;
    Timer? initialErrorTimer;
    void update() {
      if (!identical(_owner, owner)) return;
      final next = map(source.value);
      if (next == AppConnectionStatus.connected) initialSyncPending = false;
      if (next == AppConnectionStatus.serviceUnavailable &&
          initialSyncPending) {
        hasSeenInitialFailure = true;
        if (initialErrorTimer == null) {
          // An error can persist long enough to offer retry while the first
          // sync is still pending. Following real progress, give a subsequent
          // interruption the same grace period.
          initialErrorTimer = Timer(_initialSyncErrorGrace, () {
            if (identical(_owner, owner)) {
              _status.value = AppConnectionStatus.serviceUnavailable;
            }
          });
          _status.value = AppConnectionStatus.loadingAccount;
        }
        return;
      }
      initialErrorTimer?.cancel();
      initialErrorTimer = null;
      _status.value = initialSyncPending &&
              hasSeenInitialFailure &&
              next == AppConnectionStatus.connecting
          ? AppConnectionStatus.loadingAccount
          : next;
    }

    source.addListener(update);
    _removeListener = () {
      initialErrorTimer?.cancel();
      source.removeListener(update);
    };
    update();
  }

  void unbind(Object owner) {
    if (!identical(_owner, owner)) return;
    _removeListener?.call();
    _removeListener = null;
    _owner = null;
    _retry = null;
    _retryFlight = null;
    _status.value = AppConnectionStatus.unknown;
  }

  Future<void> retry() {
    final retry = _retry;
    if (retry == null) return Future.value();
    final existing = _retryFlight;
    if (existing != null) return existing;
    late final Future<void> flight;
    flight = Future.sync(retry).whenComplete(() {
      if (identical(_retryFlight, flight)) _retryFlight = null;
    });
    _retryFlight = flight;
    return flight;
  }
}
