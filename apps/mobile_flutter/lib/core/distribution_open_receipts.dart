import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

import 'app_config.dart';

/// One anonymous event per installed build. File operations are serialized
/// separately from uploads so a later link is durable even during a slow POST.
final class DistributionOpenReceipts with WidgetsBindingObserver {
  DistributionOpenReceipts({
    required this.platform,
    required this.endpoint,
    required this.networkAvailable,
    this.clientFactory = http.Client.new,
  });

  static const _channel = MethodChannel('chatflow/distribution_opens');
  static final _ticketPattern = RegExp(r'^[0-9a-f]{64}$');
  static final _modelSeparators =
      RegExp(r'[^\p{L}\p{M}\p{N}._(),+/\-]+', unicode: true);
  static final _modelPrefix = RegExp(r'^[^\p{L}\p{N}]+', unicode: true);
  final String platform;
  final Uri endpoint;
  final Stream<void> networkAvailable;
  final http.Client Function() clientFactory;
  StreamSubscription<void>? _network;
  Future<void> _disk = Future.value();
  Future<void>? _sending;
  File? _file;
  Timer? _retry;
  var _backoffSeconds = 15;
  var _changed = false;
  var _disposed = false;

  static void install() {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    DistributionOpenReceipts(
      platform: Platform.operatingSystem,
      endpoint: Uri.parse(AppConfig.businessApiBaseUrl)
          .resolve('/api/v1/distribution/opens'),
      networkAvailable: Connectivity()
          .onConnectivityChanged
          .where((values) => values.any((v) => v != ConnectivityResult.none))
          .map((_) {}),
    ).start();
  }

  bool get _foreground =>
      !_disposed &&
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  void start() {
    WidgetsBinding.instance.addObserver(this);
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'linkAvailable') throw MissingPluginException();
      unawaited(refresh());
    });
    if (_foreground) unawaited(refresh());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(refresh());
    } else {
      _retry?.cancel();
      _retry = null;
    }
  }

  // The scene may also carry a quick action or another URL on a cold launch.
  // Native code stages only an exactly validated ticket. Keep our private
  // scheme out of the Navigator if Flutter forwards a mixed scene payload.
  @override
  Future<bool> didPushRouteInformation(
          RouteInformation routeInformation) async =>
      routeInformation.uri.scheme == 'chatflow-install';

  Future<T> _onDisk<T>(Future<T> Function() work) {
    final next = _disk.then((_) => work());
    _disk = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  Future<List<_Open>> _read() async {
    final file = _file!;
    if (!await file.exists()) return [];
    final rows = jsonDecode(await file.readAsString()) as List<dynamic>;
    return rows
        .map((row) => _Open.fromJson(row as Map<String, dynamic>))
        .toList();
  }

  Future<void> _write(List<_Open> opens) async {
    final file = _file!;
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(jsonEncode(opens), flush: true);
    await temporary.rename(file.path);
  }

  Future<void> _stage() async {
    final context = await _channel.invokeMapMethod<String, dynamic>('context');
    if (context == null) {
      throw StateError('Foreground installation unavailable');
    }
    final rawBuild = context['build'] as int;
    if (rawBuild <= 0) throw const FormatException('Missing build');
    final build = platform == 'android'
        ? AppConfig.normalizeBuildNumber(rawBuild)
        : rawBuild;
    final model = _hardwareLabel(context['model'] as String?);
    _file = File('${context['directory']}/opens-v1.json');
    final rows = await _read();
    var row = rows.where((open) => open.build == build).firstOrNull;
    final fresh = row == null;
    if (row == null) {
      row = _Open(const Uuid().v4(), platform, build, model);
      rows.add(row);
    }
    final rawTicket = context['ticket'];
    final ticket = rawTicket is String &&
            rawTicket.length == 64 &&
            _ticketPattern.hasMatch(rawTicket)
        ? rawTicket
        : null;
    final added = ticket != null &&
        ticket != row.pending &&
        _digest(ticket) != row.lastTicketHash;
    if (added) row.pending = ticket;
    if (fresh || added) await _write(rows);
    if (ticket != null) {
      await _channel.invokeMethod<void>('ticketSaved', ticket);
    }
  }

  static String _digest(String ticket) =>
      sha256.convert(utf8.encode(ticket)).toString();

  static String? _hardwareLabel(String? model) {
    final label = (model ?? '')
        .replaceAll(_modelSeparators, ' ')
        .replaceFirst(_modelPrefix, '')
        .trimRight();
    if (label.isEmpty || label.toLowerCase() == 'unknown') return null;
    return String.fromCharCodes(label.runes.take(80)).trimRight();
  }

  Future<void> refresh() async {
    if (!_foreground) return;
    try {
      await _onDisk(_stage);
      if (!_foreground || _file == null) return;
      _changed = true;
      await (_sending ??= _deliver().whenComplete(() => _sending = null));
    } catch (_) {
      _retryLater();
    }
  }

  Future<void> _deliver() async {
    do {
      _changed = false;
      final rows = await _onDisk(_read);
      var retry = false;
      for (final row in rows.where((row) => !row.sent || row.pending != null)) {
        if (!_foreground) return;
        final ticket = row.pending;
        if (!await _post(row, ticket)) {
          retry = true;
          continue;
        }
        await _onDisk(() async {
          final stored = await _read();
          final current = stored.firstWhere((item) => item.id == row.id);
          current.sent = true;
          if (ticket != null) {
            current.lastTicketHash = _digest(ticket);
            if (current.pending == ticket) current.pending = null;
          }
          await _write(stored);
        });
      }
      if (retry) {
        _retryLater();
      } else {
        _retry?.cancel();
        _retry = null;
        _backoffSeconds = 15;
      }
    } while (_foreground && _changed);
  }

  Future<bool> _post(_Open row, String? ticket) async {
    if (endpoint.scheme != 'https' ||
        endpoint.userInfo.isNotEmpty ||
        endpoint.host.isEmpty ||
        endpoint.hasQuery ||
        endpoint.hasFragment ||
        endpoint.path != '/api/v1/distribution/opens') {
      return false;
    }
    final client = clientFactory();
    try {
      final request = http.Request('POST', endpoint)
        ..followRedirects = false
        ..headers['Content-Type'] = 'application/json'
        ..body =
            jsonEncode({...row.payload, if (ticket != null) 'ticket': ticket});
      final response =
          await client.send(request).timeout(const Duration(seconds: 6));
      // The contract is the HTTP status. No response content is required.
      await response.stream
          .listen(null, onError: (Object _) {})
          .cancel()
          .timeout(const Duration(seconds: 1), onTimeout: () {});
      return response.statusCode >= 200 && response.statusCode < 300;
    } catch (_) {
      return false;
    } finally {
      client.close();
    }
  }

  void _retryLater() {
    if (!_foreground || _retry != null) return;
    _network ??= networkAvailable.listen((_) => unawaited(refresh()),
        onError: (Object _) {});
    _retry = Timer(Duration(seconds: _backoffSeconds), () {
      _retry = null;
      unawaited(refresh());
    });
    _backoffSeconds = (_backoffSeconds * 2).clamp(15, 300);
  }

  Future<void> dispose() async {
    _disposed = true;
    _retry?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _channel.setMethodCallHandler(null);
    await _network?.cancel();
    await _disk;
    await _sending;
  }
}

final class _Open {
  _Open(this.id, this.platform, this.build, this.model);
  final String id;
  final String platform;
  final int build;
  final String? model;
  bool sent = false;
  String? pending;
  String? lastTicketHash;

  factory _Open.fromJson(Map<String, dynamic> row) => _Open(
      row['event_id'] as String,
      row['platform'] as String,
      row['build'] as int,
      row['model'] as String?)
    ..sent = row['sent'] == true
    ..pending = row['pending'] as String?
    ..lastTicketHash = row['last_ticket_hash'] as String?;

  Map<String, Object> get payload => {
        'event_id': id,
        'platform': platform,
        'build': build,
        if (model != null) 'model': model!,
      };
  Map<String, Object> toJson() => {
        ...payload,
        'sent': sent,
        if (pending != null) 'pending': pending!,
        if (lastTicketHash != null) 'last_ticket_hash': lastTicketHash!,
      };
}
