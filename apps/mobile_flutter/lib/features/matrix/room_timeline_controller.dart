import 'dart:async';
import 'room_paged_history_source.dart';
import 'timeline_presentation_order.dart';
import 'dart:io';

import 'room_history_date_capability.dart';
import 'room_event_context_capability.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import '../../core/network_state_manager.dart';
import '../../core/chat_diagnostics.dart';
import '../../core/notification/notification_feedback.dart';
import '../../core/notification/sound_type.dart';
import '../../core/outbox/outbox_message.dart';
import '../../core/outbox/media_outbox_store.dart';
import '../../core/outbox/server_retry_policy.dart';
import '../../core/outbox/persistent_outbox_manager.dart';
import '../../core/performance_metrics.dart';
import '../../core/performance_trace.dart';

/// 发出消息的本地投递状态机（离线优先）。
///
/// - [local]：乐观行已创建，但派发尚未开始；
/// - [sending]：已交给传输层，等待服务端确认；
/// - [waitingNetwork]：因**网络**原因（[defaultNetworkFailureClassifier]）
///   暂未发出。UI 呈现红色感叹号（2026-09-19 用户修订：未发出必须及时
///   警告）+ 点击立即重发；与 [failed] 的区别在于行为——网络恢复后
///   `_drainWaitingNetwork` 会用同一 txid 自动重发；
/// - [failed]：终局失败（服务端拒绝、无权限、互动门禁等），只能手动重试；
/// - [sent]：服务端已确认。
///
/// 与持久化的 [OutboxStatus] 一一对应（`local → queued`、
/// `sending → sending`、`waitingNetwork → waitingNetwork`、
/// `failed → failed`、`sent → sent`）；内存里的乐观行负责"当前这一屏"，
/// outbox 行负责跨进程不丢消息。
enum RoomDeliveryState { local, sending, waitingNetwork, failed, sent }

PerformanceNetworkError _sendPerformanceNetworkError(Object error) {
  final status = networkFailureHttpStatus(error);
  if (status == 429) return PerformanceNetworkError.rateLimit;
  if (status != null && status >= 500) {
    return PerformanceNetworkError.server5xx;
  }
  if (status == 401 || status == 403) {
    return PerformanceNetworkError.authFailure;
  }
  if (status != null && status >= 400) {
    return PerformanceNetworkError.businessRejection;
  }
  return switch (error) {
    SocketException() => PerformanceNetworkError.socketFailure,
    // A generic timeout does not identify connect versus read.
    TimeoutException() => PerformanceNetworkError.requestTimeout,
    _ => PerformanceNetworkError.unknown,
  };
}

final class _SendTraceLease {
  _SendTraceLease(this.trace, this.expiry);

  PerformanceTrace trace;
  final Timer expiry;
  bool retainSdkContext = false;
  bool sdkInFlight = false;
}

/// 内存投递状态 → 持久化 outbox 状态（唯一映射点，避免两套词表漂移）。
OutboxStatus outboxStatusOf(RoomDeliveryState state) => switch (state) {
      RoomDeliveryState.local => OutboxStatus.queued,
      RoomDeliveryState.sending => OutboxStatus.sending,
      RoomDeliveryState.waitingNetwork => OutboxStatus.waitingNetwork,
      RoomDeliveryState.failed => OutboxStatus.failed,
      RoomDeliveryState.sent => OutboxStatus.sent,
    };

/// 持久化 outbox 状态 → 内存投递状态（恢复历史行时使用）。
RoomDeliveryState roomDeliveryStateOf(OutboxStatus status) => switch (status) {
      OutboxStatus.queued => RoomDeliveryState.local,
      OutboxStatus.sending => RoomDeliveryState.sending,
      OutboxStatus.waitingNetwork => RoomDeliveryState.waitingNetwork,
      OutboxStatus.failed => RoomDeliveryState.failed,
      OutboxStatus.sent => RoomDeliveryState.sent,
    };

enum RoomMessageKind {
  text,
  image,
  video,
  file,
  voice,
  redPacket,
  transfer,
  call,
  system
}

/// Structured payload of a 拍一拍 (nudge) event. Rendering decides the exact
/// wording per viewer so remarks stay private to the viewer who set them.
final class NudgeInfo {
  const NudgeInfo({
    required this.senderId,
    required this.senderName,
    required this.targetUserId,
    required this.targetName,
    this.suffix = '',
  });

  final String senderId;
  final String senderName;
  final String targetUserId;
  final String targetName;
  final String suffix;
}

final class RoomMessageViewModel {
  const RoomMessageViewModel({
    required this.id,
    required this.senderId,
    required this.text,
    required this.isOwn,
    required this.deliveryState,
    required this.timestamp,
    this.kind = RoomMessageKind.text,
    this.mimeType,
    this.packetId,
    this.greeting,
    this.transferId,
    this.transferAmount,
    this.transferNote,
    this.transferReceiverId,
    this.transferReceiverMatrixId,
    this.redPacketMode,
    this.redPacketRecipientId,
    this.redPacketRecipientMatrixId,
    this.voiceDuration = const Duration(seconds: 1),
    this.isRecalled = false,
    this.redactedByOther = false,
    this.replyToEventId,
    this.replyExcerpt,
    this.nudge,
    this.callVideo = false,
    this.callConnected = false,
    this.callDuration = Duration.zero,
    this.videoDuration,
    this.attachmentSize,
    this.transactionId,
    this.imageWidth,
    this.imageHeight,
    this.isSdkLocalEcho = false,
    this.isFlashPhoto = false,
  });

  final String id;
  final String senderId;
  final String text;
  final bool isOwn;
  final RoomDeliveryState deliveryState;
  final DateTime timestamp;
  final RoomMessageKind kind;
  final String? mimeType;
  final String? packetId;
  final String? greeting;
  final String? transferId;
  final String? transferAmount;
  final String? transferNote;

  /// 群聊转账的收款对象（发送时随消息一起写入房间，仅账号标识）。
  /// 业务明细对第三方不可见时，本机用它解析展示名（本机备注 → 昵称）。
  final String? transferReceiverId;
  final String? transferReceiverMatrixId;

  /// 红包类型与专属红包的指定对象（同上，仅用于第三方只读展示）。
  final String? redPacketMode;
  final String? redPacketRecipientId;
  final String? redPacketRecipientMatrixId;
  final Duration voiceDuration;
  final bool isRecalled;
  final bool redactedByOther;
  final String? replyToEventId;
  final String? replyExcerpt;
  final NudgeInfo? nudge;

  /// 通话摘要消息（RoomMessageKind.call）：类型/是否接通/时长。
  final bool callVideo;
  final bool callConnected;
  final Duration callDuration;

  /// 视频消息时长（m.video info.duration 毫秒；未知为 null）。
  final Duration? videoDuration;

  /// 原始附件字节数（m.image/m.video/m.file info.size），用于
  /// 查看器“查看原图 xK/M”的精确提示；未知为 null。
  final int? attachmentSize;
  final String? transactionId;
  final int? imageWidth;
  final int? imageHeight;

  /// SDK HTTP acknowledgement still carries the device timestamp until /sync.
  final bool isSdkLocalEcho;

  /// 闪照：m.image 事件附带 flash=1。接收端仅渲染马赛克缩略，
  /// 长按限时查看原图，阅后销毁且禁止转发。
  final bool isFlashPhoto;
  String get stableId => transactionId ?? id;

  /// Exact presentation equality; includes non-text payload and delivery changes.
  bool samePresentation(RoomMessageViewModel other) =>
      identical(this, other) ||
      (id == other.id &&
          senderId == other.senderId &&
          text == other.text &&
          isOwn == other.isOwn &&
          deliveryState == other.deliveryState &&
          timestamp == other.timestamp &&
          kind == other.kind &&
          mimeType == other.mimeType &&
          packetId == other.packetId &&
          greeting == other.greeting &&
          transferId == other.transferId &&
          transferAmount == other.transferAmount &&
          transferNote == other.transferNote &&
          transferReceiverId == other.transferReceiverId &&
          transferReceiverMatrixId == other.transferReceiverMatrixId &&
          redPacketMode == other.redPacketMode &&
          redPacketRecipientId == other.redPacketRecipientId &&
          redPacketRecipientMatrixId == other.redPacketRecipientMatrixId &&
          voiceDuration == other.voiceDuration &&
          isRecalled == other.isRecalled &&
          redactedByOther == other.redactedByOther &&
          replyToEventId == other.replyToEventId &&
          replyExcerpt == other.replyExcerpt &&
          callVideo == other.callVideo &&
          callConnected == other.callConnected &&
          callDuration == other.callDuration &&
          videoDuration == other.videoDuration &&
          attachmentSize == other.attachmentSize &&
          transactionId == other.transactionId &&
          imageWidth == other.imageWidth &&
          imageHeight == other.imageHeight &&
          isSdkLocalEcho == other.isSdkLocalEcho &&
          isFlashPhoto == other.isFlashPhoto &&
          nudge?.senderId == other.nudge?.senderId &&
          nudge?.senderName == other.nudge?.senderName &&
          nudge?.targetUserId == other.nudge?.targetUserId &&
          nudge?.targetName == other.nudge?.targetName &&
          nudge?.suffix == other.nudge?.suffix);

  RoomMessageViewModel copyWith({
    String? id,
    RoomDeliveryState? deliveryState,
    NudgeInfo? nudge,
    DateTime? timestamp,
    String? transactionId,
    String? replyExcerpt,
  }) =>
      RoomMessageViewModel(
        id: id ?? this.id,
        senderId: senderId,
        text: text,
        isOwn: isOwn,
        deliveryState: deliveryState ?? this.deliveryState,
        timestamp: timestamp ?? this.timestamp,
        kind: kind,
        mimeType: mimeType,
        packetId: packetId,
        greeting: greeting,
        transferId: transferId,
        transferAmount: transferAmount,
        transferNote: transferNote,
        transferReceiverId: transferReceiverId,
        transferReceiverMatrixId: transferReceiverMatrixId,
        redPacketMode: redPacketMode,
        redPacketRecipientId: redPacketRecipientId,
        redPacketRecipientMatrixId: redPacketRecipientMatrixId,
        voiceDuration: voiceDuration,
        isRecalled: isRecalled,
        redactedByOther: redactedByOther,
        replyToEventId: replyToEventId,
        replyExcerpt: replyExcerpt ?? this.replyExcerpt,
        nudge: nudge ?? this.nudge,
        attachmentSize: attachmentSize,
        transactionId: transactionId ?? this.transactionId,
        imageWidth: imageWidth,
        imageHeight: imageHeight,
        isSdkLocalEcho: isSdkLocalEcho,
        isFlashPhoto: isFlashPhoto,
        callVideo: callVideo,
        callConnected: callConnected,
        callDuration: callDuration,
        videoDuration: videoDuration,
      );
}

bool shouldShowMessageTimeSeparator(
  DateTime? previous,
  DateTime current,
) =>
    previous == null ||
    current.difference(previous).abs() >= const Duration(minutes: 5);

abstract interface class RoomTimelineAdapter {
  List<RoomMessageViewModel> snapshot();
  Future<String> sendText(String text);

  /// 发送红包引用消息。[mode]/[recipientId]/[recipientMatrixId] 描述红包类型
  /// 与专属对象，随消息进入房间（仅为账号标识，供其他成员本机解析展示名）。
  Future<String> sendRedPacketReference(String packetId, String greeting,
      {String? mode, String? recipientId, String? recipientMatrixId});

  /// 发送转账引用消息。[receiverId]/[receiverMatrixId] 为目的收款账号标识。
  Future<String> sendTransferReference(
      String transferId, String amount, String? note,
      {String? receiverId, String? receiverMatrixId});
  Future<Uint8List> loadAttachment(String eventId);

  /// 加载消息附带的压缩缩略图（发送端生成的 ≤800px/≤100KB 减缩版）。
  /// 旧消息无缩略图时返回 null，调用方回退 [loadAttachment] 全量加载。
  Future<Uint8List?> loadThumbnail(String eventId);
  Future<void> retry(String transactionId);
  Future<void> loadHistory();
  Future<void> markRead();
  void dispose();
}

abstract interface class RoomOptimisticTextAdapter {
  Future<String> sendTextWithTransaction(String text, String transactionId);
}

/// Optional observation at the actual SDK send boundary. Queue admission and
/// no-op retries must not invoke the factory or imply a server acknowledgement.
abstract interface class RoomRetryDiagnostics {
  Future<void> retryWithDiagnostics(
      String transactionId, PerformanceTrace Function() startSdkAttempt);
}

abstract interface class RoomHistoryStatus {
  bool get canLoadHistory;
}

/// A context fragment may have newer remote pages even when its visible
/// viewport is already at the latest loaded row.
abstract interface class RoomFutureHistoryStatus {
  bool get hasFutureHistory;
  Future<void> loadFutureHistory();
}

/// Compatibility name for the single optional date/context capability.
typedef RoomHistoryDateSource = RoomHistoryDateCapability;

/// 引用原消息解析被服务端**权威拒绝**（无权限：`M_FORBIDDEN`/`M_UNAUTHORIZED`）。
///
/// 与网络失败严格区分：无权限是可以直接告诉用户的终局结论，不该被显示成
/// 「加载失败，点击重试」让用户反复徒劳重试。
final class ReplyMessageLookupDenied implements Exception {
  const ReplyMessageLookupDenied([this.detail = '']);

  final String detail;

  @override
  String toString() => 'ReplyMessageLookupDenied($detail)';
}

/// 引用原消息解析暂时不可用（网络中断、超时、服务器 5xx）。
///
/// 语义是「可重试」，与 [ReplyMessageLookupDenied] 互斥。
final class ReplyMessageLookupUnavailable implements Exception {
  const ReplyMessageLookupUnavailable([this.detail = '']);

  final String detail;

  @override
  String toString() => 'ReplyMessageLookupUnavailable($detail)';
}

/// 可选能力：按 `event_id` 直接解析**单条**消息。
///
/// 引用卡片用它恢复距离过远的原消息，避免为了找到一条消息而从窗口顶端
/// 逐页加载上千条历史。实现必须遵守：
/// - 本地加密库优先，未命中才请求服务器（SDK `Room.getEventById` 语义）；
/// - 返回 `null` 表示服务端权威确认不存在；
/// - 无权限抛 [ReplyMessageLookupDenied]，暂时不可用抛
///   [ReplyMessageLookupUnavailable]。
abstract interface class RoomMessageLookupSource {
  /// 是否真的支持单事件解析。转发型适配器在底层能力不支持时必须返回
  /// `false`，让调用方回退到历史分页，而不是把「不支持」误报成「不存在」。
  bool get supportsMessageLookup;

  Future<RoomMessageViewModel?> lookupMessage(String eventId);
}

/// Optional SDK-backed viewport. Full history stays queryable without retaining
/// presentation objects for every event. Legacy adapters remain valid.
abstract interface class RoomNewestFirstTimelineSource {
  Iterable<RoomMessageViewModel> get newestFirstMessages;
  Iterable<RoomMessageViewModel> historyNewestFirst({String? beforeEventId});
}

abstract interface class RoomWindowedTimelineSource {
  void enableWindow();
  void setHiddenFilter(bool Function(String id, DateTime? timestamp)? hidden);
  bool get hasEarlierWindow;
  bool get hasLaterWindow;
  int get totalMessages;
  Iterable<RoomMessageViewModel> get allMessages;
  RoomMessageViewModel? findMessage(String id);
  RoomMessageViewModel? get newestMessage;
  DateTime? previousTimestamp(String id);
  bool selectAnchor(String id);
  void selectEarlier({String? retainEventId});
  void selectLater({String? retainEventId});
  void selectLatest();
  void pinWindow();
}

final class RoomTimelineController extends ChangeNotifier
    implements RoomPagedHistorySource {
  RoomTimelineController(this.adapter,
      {this.canSendNow,
      this.canDispatchNow,
      this.isSourceActive,
      this.outboxRoomId,
      this.sendPersistedText,
      bool windowed = false,
      NetworkStateManager? networkStateManager,
      OutboxJournal? outboxJournal,
      PerformanceTraceRecorder? performanceRecorder,
      this.onSourceRefreshed,
      this.onOutboxCorrelation,
      this.outboxCorrelationFor,
      this.sendDispatchTimeout = const Duration(seconds: 20)})
      : _injectedNetworkState = networkStateManager,
        _outboxJournal = outboxJournal,
        _performanceRecorder =
            performanceRecorder ?? PerformanceTraceRecorder.instance {
    if (windowed && adapter is RoomWindowedTimelineSource) {
      _windowSource = adapter as RoomWindowedTimelineSource;
      _windowSource!.enableWindow();
    }
    _sourceSnapshot = List.unmodifiable(adapter.snapshot());
    final initial = List<RoomMessageViewModel>.of(_sourceSnapshot);
    sortTimelineChronologically(initial, (message) => message.timestamp);
    _boundWindow(initial);
    messages = List.unmodifiable(initial);
    _publishedNewestId = newestMessage?.id;
    _publishedHasLater = hasLaterWindow;
    _publishedViewingHistory = isViewingHistoryContext;
    _updateReplyDependencies(messages);
    _reindex();
  }

  final RoomTimelineAdapter adapter;

  @override
  bool get supportsPagedHistory =>
      adapter is RoomPagedHistorySource &&
      (adapter as RoomPagedHistorySource).supportsPagedHistory;

  @override
  Future<RoomHistoryMessagePage> readHistoryPage({
    RoomHistoryReadCursor? cursor,
    String? anchorEventId,
    String? sourceRoomId,
    required RoomHistoryDirection direction,
    int rawLimit = 64,
    Future<void> Function()? beforeRead,
  }) async {
    if (_disposed) throw StateError('Timeline controller disposed');
    if (!supportsPagedHistory) {
      throw UnsupportedError('Read-only history paging unavailable');
    }
    final page = await (adapter as RoomPagedHistorySource).readHistoryPage(
        cursor: cursor,
        anchorEventId: anchorEventId,
        sourceRoomId: sourceRoomId,
        direction: direction,
        beforeRead: beforeRead,
        rawLimit: rawLimit);
    if (_disposed) {
      page.nextCursor?.dispose();
      throw StateError('Timeline controller disposed');
    }
    return page;
  }

  final void Function()? onSourceRefreshed;
  final PerformanceTraceRecorder _performanceRecorder;
  final void Function(String localId, PerformanceCorrelationContext context)?
      onOutboxCorrelation;
  final PerformanceCorrelationContext? Function(String localId)?
      outboxCorrelationFor;

  /// 规格§二/§三：互动权限门（非好友/拉黑 → 消息进入本地 failed，
  /// 绝不触达发送服务；UI 与服务层同一守卫）。
  final bool Function()? canSendNow;

  /// Optional recovery readiness; permission is still checked independently.
  final bool Function()? canDispatchNow;

  /// The lease can retire before its page/controller is disposed. Queued source
  /// reads must not enter a retired capability during that interval.
  final bool Function()? isSourceActive;
  bool get _sourceActive => !_disposed && (isSourceActive?.call() ?? true);

  Future<void> resumePendingDispatch() async {
    if (_disposed || !(canDispatchNow?.call() ?? true)) return;
    for (final row in List<RoomMessageViewModel>.of(_localEchoes.values)) {
      if (_disposed) return;
      if (row.deliveryState == RoomDeliveryState.local) {
        await _retry(row.stableId, rethrowErrors: false);
      }
    }
  }

  final String? outboxRoomId;
  final Future<String> Function(OutboxMessage)? sendPersistedText;
  final Set<String> _foreignOutboxTransactions = {};

  /// 单次派发的护栏超时（2026-09-19 房间瘫痪修复）。
  ///
  /// 等待超过默认20秒时结束UI等待并显示 `waitingNetwork`。
  /// 底层不可取消的派发仍保留 `_inFlightTxids` 与持久化claim，只有真实
  /// ACK/错误完成才释放，避免重试重复派发；迟到ACK仍写回原发件箱。
  /// 该预算不代表SDK网络或加密请求已取消。
  final Duration sendDispatchTimeout;
  late List<RoomMessageViewModel> messages;
  RoomWindowedTimelineSource? _windowSource;
  String? _retainedWindowEventId;
  bool _clippedEarlier = false, _clippedLater = false;
  bool? _overflowTowardEarlier;
  bool get hasEarlierWindow =>
      _clippedEarlier || (_windowSource?.hasEarlierWindow ?? false);
  bool get hasLaterWindow =>
      _clippedLater || (_windowSource?.hasLaterWindow ?? false);
  bool get hasFutureHistory =>
      adapter is RoomFutureHistoryStatus &&
      (adapter as RoomFutureHistoryStatus).hasFutureHistory;
  int get totalMessages => _windowSource?.totalMessages ?? messages.length;
  Iterable<RoomMessageViewModel> get allMessages sync* {
    final seen = <String>{};
    for (var message in _windowSource?.allMessages ?? messages) {
      final tx = _eventTransactions[message.id];
      if (tx != null) message = message.copyWith(transactionId: tx);
      if (seen.add(message.stableId)) yield message;
    }
    for (final message in _localEchoes.values) {
      if (seen.add(message.stableId)) yield message;
    }
  }

  /// Reverse the existing source-plus-local view without materializing history.
  /// Source rows retain precedence over matching local echoes, as in allMessages.
  Iterable<RoomMessageViewModel> get newestFirstMessages =>
      historyNewestFirst();

  Iterable<RoomMessageViewModel> historyNewestFirst(
      {String? beforeEventId}) sync* {
    final seen = <String>{};
    var skipLocal = beforeEventId != null;
    var sourceBefore = beforeEventId;
    for (final local in _localEchoes.values.toList().reversed) {
      if (_windowSource == null && adapter is! RoomNewestFirstTimelineSource) {
        break; // The legacy visible snapshot already contains its local rows.
      }
      final inSource = _windowSource != null
          ? _windowSource!.findMessage(local.id) != null
          : _sourceSnapshot.any((message) =>
              message.id == local.id || message.stableId == local.stableId);
      if (inSource) continue;
      if (skipLocal) {
        if (local.id == beforeEventId) {
          skipLocal = false;
          sourceBefore = null;
        }
        continue;
      }
      if (seen.add(local.stableId)) yield local;
    }
    final source = adapter is RoomNewestFirstTimelineSource
        ? (adapter as RoomNewestFirstTimelineSource)
            .historyNewestFirst(beforeEventId: sourceBefore)
        : messages.reversed.skip(sourceBefore == null
            ? 0
            : messages.length - (indexOf(sourceBefore) ?? messages.length));
    for (var message in source) {
      final tx = _eventTransactions[message.id];
      if (tx != null) message = message.copyWith(transactionId: tx);
      if (seen.add(message.stableId)) yield message;
    }
  }

  /// 引用目标解析成功后保留的投影，供 [findMessage] 命中（窗口外的消息
  /// 不在 `messages` 投影里）。容量有界，仅保存引用卡片需要展示的字段。
  final _resolvedReplyTargets = <String, RoomMessageViewModel>{};
  static const int _maxResolvedReplyTargets = 128;

  RoomMessageViewModel? findMessage(String id) {
    final index = indexOf(id);
    if (index != null) return messages[index];
    // The window source owns its lookup cache and current visibility. Falling
    // back to a controller copy would revive invalidated/hidden reply content.
    return _windowSource != null
        ? _windowSource!.findMessage(id)
        : _resolvedReplyTargets[id];
  }

  /// 单条消息的按需解析（引用原消息恢复）。
  ///
  /// 适配器实现 [RoomMessageLookupSource] 时走**单事件查询**：本地加密库
  /// 优先，未命中才请求服务器——远距离原消息一次往返即可恢复，而不是从
  /// 窗口顶端逐页翻上千条。旧适配器回退到**有界**历史分页
  /// （[replyHistoryPageBudget] 页），绝不无限拉取历史。
  Future<RoomMessageViewModel?> lookupReplyMessage(String eventId) async {
    if (_disposed || eventId.isEmpty) return null;
    final existing = findMessage(eventId);
    if (existing != null) return existing;
    final source = adapter;
    if (source is RoomMessageLookupSource &&
        (source as RoomMessageLookupSource).supportsMessageLookup) {
      final found =
          await (source as RoomMessageLookupSource).lookupMessage(eventId);
      if (_disposed) return found;
      if (found != null && _windowSource == null) {
        _rememberResolvedReplyTarget(found);
      }
      await refresh();
      return found;
    }
    return _lookupReplyByHistoryPaging(eventId);
  }

  /// 旧适配器的兼容回退：分页补齐有界页数，加载过的页仍写入 SDK 本地库。
  static const int replyHistoryPageBudget = 2;

  Future<RoomMessageViewModel?> _lookupReplyByHistoryPaging(
      String eventId) async {
    for (var page = 0; page < replyHistoryPageBudget; page++) {
      if (_disposed || historyExhausted) return null;
      final before = messages.length;
      await loadHistory();
      if (_disposed) return null;
      final found = findMessage(eventId);
      if (found != null) return found;
      // 本页没有新增（历史取尽或请求被取消）→ 不再空转。
      if (messages.length <= before) return null;
    }
    return null;
  }

  void _rememberResolvedReplyTarget(RoomMessageViewModel message) {
    _resolvedReplyTargets.remove(message.id);
    _resolvedReplyTargets[message.id] = message;
    while (_resolvedReplyTargets.length > _maxResolvedReplyTargets) {
      _resolvedReplyTargets.remove(_resolvedReplyTargets.keys.first);
    }
  }

  /// 消息撤回/删除或本地历史清空后丢弃对应投影，避免引用卡片展示
  /// 已经不可见的内容。
  void forgetResolvedReplyTarget(String eventId) =>
      _resolvedReplyTargets.remove(eventId);

  void clearResolvedReplyTargets() => _resolvedReplyTargets.clear();

  RoomMessageViewModel? get newestMessage => _windowSource != null
      ? _windowSource!.newestMessage
      : messages.lastOrNull;
  DateTime? previousTimestamp(String id) =>
      _windowSource?.previousTimestamp(id);
  void pinWindow({String? retainEventId}) {
    final retained =
        retainEventId ?? _retainedWindowEventId ?? messages.firstOrNull?.id;
    if (retained != _retainedWindowEventId) {
      _retainedWindowEventId = retained;
      _echoRevision++;
    }
    _windowSource?.pinWindow();
  }

  void setHiddenFilter(bool Function(String id, DateTime? timestamp)? hidden) =>
      _windowSource?.setHiddenFilter(hidden);
  Future<bool> openAnchor(String id) async {
    if (_disposed) return false;
    final generation = _eventLookupGeneration;
    bool found;
    if (supportsEventContext) {
      // Even a loaded row may have just been hidden/recalled. The source
      // revalidates visibility before any window selection.
      found = await (adapter as RoomEventContextCapability).locateEvent(id);
      if (_disposed || generation != _eventLookupGeneration) return false;
      if (found && _windowSource != null) {
        found = _windowSource!.selectAnchor(id);
        if (!found) {
          // Legacy capability wrappers may need to adopt their source rows
          // into a fallback viewport. Publish only once after anchoring.
          adapter.snapshot();
          found = _windowSource!.selectAnchor(id);
        }
      }
    } else {
      found = _windowSource?.selectAnchor(id) ?? indexOf(id) != null;
    }
    if (found) {
      _retainedWindowEventId = id;
      historyExhausted = adapter is RoomHistoryStatus
          ? !(adapter as RoomHistoryStatus).canLoadHistory
          : false;
      _echoRevision++;
      await refresh();
    }
    return found && indexOf(id) != null;
  }

  bool get supportsEventContext =>
      adapter is RoomEventContextCapability &&
      (adapter as RoomEventContextCapability).supportsEventContext;

  void cancelPendingEventLookup() {
    _eventLookupGeneration++;
    if (adapter is RoomEventContextCapability) {
      (adapter as RoomEventContextCapability).cancelPendingEventLookup();
    }
  }

  Future<void> showLatest() async {
    _restoreLatest();
    await refresh();
  }

  void _restoreLatest() {
    _retainedWindowEventId = null;
    _overflowTowardEarlier = null;
    cancelPendingEventLookup();
    _timelineOperationGeneration++;
    _activeHistoryRequest = null;
    _historyLoadingOwner = null;
    historyExhausted = false;
    if (adapter is RoomHistoryDateCapability) {
      (adapter as RoomHistoryDateCapability).selectLatest();
    } else {
      _windowSource?.selectLatest();
    }
    _echoRevision++;
  }

  Future<void> showEarlierWindow({String? retainEventId}) async {
    _retainedWindowEventId = retainEventId;
    _overflowTowardEarlier = true;
    if (!_clippedEarlier) {
      _windowSource?.selectEarlier(retainEventId: retainEventId);
    }
    _echoRevision++;
    await refresh();
  }

  Future<void> showLaterWindow({String? retainEventId}) async {
    _retainedWindowEventId = retainEventId;
    _overflowTowardEarlier = false;
    if (!_clippedLater) {
      _windowSource?.selectLater(retainEventId: retainEventId);
    }
    _echoRevision++;
    await refresh();
  }

  final _indexById = <String, int>{};

  /// Both server IDs and transaction aliases resolve to the same row in O(1).
  int? indexOf(String id) => _indexById[id];

  void _reindex() {
    _indexById.clear();
    for (var i = 0; i < messages.length; i++) {
      _indexById[messages[i].id] = i;
      _indexById[messages[i].stableId] = i;
    }
  }

  void _publish() {
    _reindex();
    PerformanceMetrics.instance
        .increment(PerformanceCounter.timelineNotification);
    notifyListeners();
  }

  final Set<String> _retrying = {};
  late List<RoomMessageViewModel> _sourceSnapshot;
  int _echoRevision = 0;
  int _projectedEchoRevision = 0;
  (bool, bool)? _projectedPendingBounds;
  bool _publishedViewingHistory = false;
  final _localEchoes = <String, RoomMessageViewModel>{};

  /// Route-local send intent; hydration, ACKs and recovered outbox rows never
  /// create one. Used by the view independently of chronological newest IDs.
  String? latestLocalSendIntent;
  int _localSendIntentSequence = 0;

  /// Register user intent before an asynchronous direct send. Completion must
  /// not re-register it: the reader may have moved while enqueue/ACK waited.
  void beginLocalSend() {
    if (_disposed) return;
    _restoreLatest();
    latestLocalSendIntent = 'route-send-${_localSendIntentSequence++}';
    messages = _snapshot();
    _publish();
  }

  final _eventTransactions = <String, String>{};
  final _senders = <String, Future<String> Function()>{};
  // Txids stay in this controller only. The trace exports its random operation
  // ID; this bounded map never sends a room, user, txid or message to telemetry.
  final _sendTraceLeases = <String, _SendTraceLease>{};
  int _sequence = 0;
  bool _disposed = false;

  /// 出站消息持久化日志（`PersistentOutboxManager.journalFor(...)`）。
  ///
  /// null = 不落盘（纯逻辑测试、或没有可用持久层），此时行为与旧实现完全
  /// 一致：乐观行 + 内存重发。非 null 时**先落盘再派发**，且重试/重启
  /// 一律复用同一 txid。
  OutboxJournal? _outboxJournal;

  /// Bind persistence after the cached viewport is already visible. This is a
  /// one-way transition: never replace the journal owning pending transactions.
  void attachOutboxJournal(OutboxJournal journal) {
    if (_disposed) throw StateError('Disposed room controller');
    if (_outboxJournal != null && !identical(_outboxJournal, journal)) {
      throw StateError('Room journal already attached');
    }
    _outboxJournal = journal;
  }

  /// 同一 txid 在途去重：恢复流程与用户点击可能同时命中同一行。
  final _inFlightTxids = <String>{};
  final _transportSettlements = <String, Future<void>>{};

  /// The owned operation before its UI observation timeout. Callers may wait
  /// for it but cannot cancel it or release its durable claim.
  Future<void>? pendingTransportSettlement(String transactionId) =>
      _transportSettlements[transactionId];

  Future<void>? get pendingRoomTransportSettlement =>
      _transportSettlements.isEmpty
          ? null
          : Future.wait(_transportSettlements.values).then<void>((_) {});

  PerformanceTrace? _retainedSendTrace(String tx) {
    final lease = _sendTraceLeases[tx];
    if (lease == null) return null;
    if (lease.trace.isRecording && lease.trace.correlationContext.isCurrent) {
      return lease.trace;
    }
    if (lease.retainSdkContext && lease.trace.correlationContext.isCurrent) {
      final previous = lease.trace;
      final next = previous.correlationContext.startOperation(
          PerformanceOperationType.messageSend,
          attemptIndex: previous.retryCount + 1);
      next.retryCount = previous.retryCount;
      lease.trace = next;
      return next;
    }
    // An account switch clears the recorder. Never keep its old operation ID
    // or timer in this controller if a retry races with session teardown.
    lease.expiry.cancel();
    if (lease.retainSdkContext) lease.trace.correlationContext.close();
    _sendTraceLeases.remove(tx);
    return null;
  }

  PerformanceTrace _openSendTrace(String tx, OutboxMessage? outboxRow,
      {bool fromComposer = true}) {
    final capacity = _performanceRecorder.activeCapacity <
            PerformanceThresholds.maxActiveTraces
        ? _performanceRecorder.activeCapacity
        : PerformanceThresholds.maxActiveTraces;
    if (_sendTraceLeases.length >= capacity) {
      final oldest = _sendTraceLeases.entries.first;
      _expireSendTraceLease(oldest.key);
    }
    final network = _networkState;
    final context = outboxRow == null
        ? null
        : outboxCorrelationFor?.call(outboxRow.localId);
    final trace = _performanceRecorder.start(
      PerformanceOperationType.messageSend,
      correlationContext: context,
      attemptIndex: outboxRow?.retryCount,
      transportAvailable: network?.transportAvailable,
      serviceReachable: network?.serviceReachable,
      appNetworkState: switch (network?.current) {
        NetworkState.online => PerformanceAppNetworkState.online,
        NetworkState.weak => PerformanceAppNetworkState.weak,
        NetworkState.offline => PerformanceAppNetworkState.offline,
        NetworkState.recovering => PerformanceAppNetworkState.recovering,
        null => PerformanceAppNetworkState.unknown,
      },
    );
    if (fromComposer && outboxRow == null) {
      trace.mark(PerformanceStage.composerSubmit);
    }
    trace.retryCount = outboxRow?.retryCount ?? 0;
    if (trace.correlationContext.isCurrent) {
      final expiry = Timer(PerformanceThresholds.messageTraceObservationWindow,
          () => _expireSendTraceLease(tx));
      _sendTraceLeases[tx] = _SendTraceLease(trace, expiry);
    }
    return trace;
  }

  void _expireSendTraceLease(String tx) {
    final lease = _sendTraceLeases[tx];
    if (lease == null) return;
    if (lease.sdkInFlight) {
      lease.expiry.cancel();
      _sendTraceLeases.remove(tx);
      lease.trace.correlationContext.close();
      // Core observation expiry releases its slot separately. The existing
      // SDK Future still owns this trace and may emit its actual late result.
      return;
    }
    _finishSendTrace(tx, lease.trace, PerformanceResult.waitingNetwork);
  }

  void _finishSendTrace(
      String tx, PerformanceTrace? trace, PerformanceResult result,
      {bool retainSdkContext = false}) {
    final lease = _sendTraceLeases[tx];
    if (lease != null && identical(lease.trace, trace)) {
      if (retainSdkContext) {
        lease.retainSdkContext = true;
      } else {
        lease.expiry.cancel();
        _sendTraceLeases.remove(tx);
        if (lease.retainSdkContext) lease.trace.correlationContext.close();
      }
    }
    try {
      trace?.finish(result: result);
    } catch (_) {
      // Failed observation must preserve the actual SDK result and cleanup.
      trace?.dispose();
    }
  }

  /// 最近一次 outbox 持久化错误（诊断；不阻断发送）。
  Object? outboxError;

  /// 组合根/测试注入的网络状态源。为 null 时回退到进程级
  /// [NetworkStateManager.shared]（纯逻辑测试或组合根尚未接线时为 null）。
  final NetworkStateManager? _injectedNetworkState;

  /// 已挂载恢复监听的网络状态源（[dispose] 时解绑）。
  NetworkStateManager? _recoveryManager;
  bool _recoveryAttached = false;

  /// 因**网络**原因发送失败、等待网络恢复后自动重发的行（txid）。
  /// 只保存本地乐观行，重发复用同一 txid 与捕获的发送回调。
  final _waitingNetworkIds = <String>{};
  bool _drainingWaitingNetwork = false;
  bool _waitingDrainRequested = false;
  bool _reportingNetworkFailure = false;
  int _networkRecoveryRevision = 0;
  final _serverRetryTimers = <String, Timer>{};
  final _serverRetryWakeups = <String, (int, int)>{};
  final _serverRetryAttempts = <String, int>{};

  NetworkStateManager? get _networkState =>
      _injectedNetworkState ?? NetworkStateManager.shared;

  bool get _networkIsUsable {
    final state = _networkState?.current;
    return state == NetworkState.online || state == NetworkState.recovering;
  }

  /// 网络失败判定（SocketException / TimeoutException / HttpException /
  /// ClientException / 5xx）。非网络错误一律不许降级成「等待发送」。
  bool _isNetworkFailure(Object error) =>
      defaultNetworkFailureClassifier(error);

  void _recordFailure(ChatDiagnostics diagnostics, int generation,
      ChatDiagnosticStage stage, Object error, Duration elapsed) {
    if (!identical(diagnostics, ChatDiagnostics.instance) ||
        diagnostics.sessionGeneration != generation) {
      return;
    }
    diagnostics.record(
        stage: stage,
        elapsed: elapsed,
        status: networkFailureHttpStatus(error),
        error: error is TimeoutException
            ? ChatDiagnosticError.timeout
            : networkFailureHttpStatus(error) != null
                ? ChatDiagnosticError.rejected
                : _isNetworkFailure(error)
                    ? ChatDiagnosticError.network
                    : ChatDiagnosticError.unknown);
  }

  /// 挂载一次网络恢复监听：状态进入 online/recovering 时重发所有
  /// `waitingNetwork` 行。只挂一次、不创建任何定时器、[dispose] 时解绑。
  void _attachNetworkRecoveryWatch() {
    if (_disposed || _recoveryAttached) return;
    final manager = _networkState;
    if (manager == null) return;
    _recoveryAttached = true;
    _recoveryManager = manager;
    manager.state.addListener(_handleNetworkStateChanged);
    // 只消费外部恢复通知；失败落盘后由 revision 补偿在途期间的恢复。
  }

  void _handleNetworkStateChanged() {
    if (_disposed || _reportingNetworkFailure || !_networkIsUsable) return;
    _networkRecoveryRevision++;
    _waitingDrainRequested = true;
    unawaited(_drainWaitingNetwork());
  }

  /// 自动重发所有等待网络的消息。
  ///
  /// 幂等：并发排水、重复的恢复通知、手动重试在途都不会二次派发同一行；
  /// 每次派发都复用**同一个** txid（`_senders` 仅在成功后才移除）。
  Future<void> _drainWaitingNetwork() async {
    if (_disposed ||
        _drainingWaitingNetwork ||
        _waitingNetworkIds.isEmpty ||
        !(canSendNow?.call() ?? true)) {
      return;
    }
    _drainingWaitingNetwork = true;
    try {
      do {
        _waitingDrainRequested = false;
        for (final tx in List<String>.of(_waitingNetworkIds)) {
          if (_disposed) return;
          // 重发途中再次掉线：余下的行继续等待，不做无谓的失败派发。
          if (!_networkIsUsable) break;
          if (!_waitingNetworkIds.contains(tx)) continue;
          if (_serverRetryTimers.containsKey(tx)) continue;
          if (_inFlightTxids.contains(tx) || _retrying.contains(tx)) continue;
          // 已经不在本地乐观行里的 txid（例如已被撤回/清空）不再重发。
          if (!_localEchoes.containsKey(tx)) {
            _waitingNetworkIds.remove(tx);
            continue;
          }
          await _retry(tx, rethrowErrors: false);
        }
      } while (_waitingDrainRequested && !_disposed && _networkIsUsable);
    } finally {
      _drainingWaitingNetwork = false;
    }
  }

  /// 记录一次派发失败并返回该行应处的状态。
  ///
  /// 网络失败 → [RoomDeliveryState.waitingNetwork]（并上报给网络状态机，
  /// 便于恢复时自动重发）；服务端拒绝/权限/互动门禁等非网络失败 →
  /// 终局 [RoomDeliveryState.failed]。
  RoomDeliveryState _noteFailure(String tx, Object error,
      {int? attemptRevision}) {
    if (isRetryableServerFailure(error)) {
      final attempt = _serverRetryAttempts[tx] ?? 0;
      final delay = ServerRetryPolicy.delay(attempt, error);
      if (delay == null) {
        _waitingNetworkIds.remove(tx);
        return RoomDeliveryState.failed;
      }
      _serverRetryAttempts[tx] = attempt + 1;
      _waitingNetworkIds.add(tx);
      _serverRetryTimers.remove(tx)?.cancel();
      _serverRetryTimers[tx] = Timer(delay, () {
        _serverRetryTimers.remove(tx);
        if (!_disposed && (_networkState == null || _networkIsUsable)) {
          unawaited(_retry(tx, rethrowErrors: false));
        }
      });
      _attachNetworkRecoveryWatch();
      return RoomDeliveryState.waitingNetwork;
    }
    if (_isNetworkFailure(error)) {
      if (attemptRevision == null ||
          attemptRevision == _networkRecoveryRevision ||
          !_networkIsUsable) {
        _reportingNetworkFailure = true;
        try {
          _networkState?.reportFailure(error);
        } finally {
          _reportingNetworkFailure = false;
        }
      }
      _waitingNetworkIds.add(tx);
      _attachNetworkRecoveryWatch();
      return RoomDeliveryState.waitingNetwork;
    }
    _waitingNetworkIds.remove(tx);
    return RoomDeliveryState.failed;
  }

  void _resumeSettledWaiting(String tx, int attemptRevision) {
    if (_disposed ||
        !_waitingNetworkIds.contains(tx) ||
        !_networkIsUsable ||
        attemptRevision == _networkRecoveryRevision) {
      return;
    }
    _waitingDrainRequested = true;
    unawaited(_drainWaitingNetwork());
  }

  final _mediaEchoes = <String, RoomMessageViewModel>{};
  final _canceledMedia = <String>{};
  final _mediaProjectionIds = <String>{};

  bool hasConfirmedMediaEcho(MediaOutboxTask task) => _sourceSnapshot.any((m) =>
      m.deliveryState == RoomDeliveryState.sent &&
      !m.isSdkLocalEcho &&
      (m.stableId == task.txid ||
          (task.eventId != null && m.id == task.eventId)));

  void clearMediaProjection() {
    if (_disposed) return;
    for (final id in _mediaProjectionIds) {
      _localEchoes.remove(id);
    }
    _mediaEchoes.clear();
    _mediaProjectionIds.clear();
    _echoRevision++;
    unawaited(refresh());
  }

  /// Projects durable media identities without creating another transport.
  void projectMediaTasks(Iterable<MediaOutboxTask> tasks) {
    if (_disposed) return;
    _mediaEchoes.clear();
    for (final task in tasks) {
      if (outboxRoomId != null && task.roomId != outboxRoomId) continue;
      _mediaProjectionIds.add(task.txid);
      if (task.stage == MediaOutboxStage.canceled) {
        _canceledMedia.add(task.txid);
        _localEchoes.remove(task.txid);
        _senders.remove(task.txid);
        _waitingNetworkIds.remove(task.txid);
        continue;
      }
      if (task.eventId != null) _eventTransactions[task.eventId!] = task.txid;
      _mediaEchoes[task.txid] = RoomMessageViewModel(
        id: task.eventId ?? task.txid,
        transactionId: task.txid,
        senderId: '',
        isOwn: true,
        text: task.filename,
        timestamp: _localEchoes[task.txid]?.timestamp ?? task.createdAt,
        mimeType: task.mimeType,
        kind: task.asFile
            ? RoomMessageKind.file
            : task.mimeType.startsWith('image/')
                ? RoomMessageKind.image
                : task.mimeType.startsWith('video/')
                    ? RoomMessageKind.video
                    : task.mimeType.startsWith('audio/')
                        ? RoomMessageKind.voice
                        : RoomMessageKind.file,
        deliveryState: switch (task.stage) {
          MediaOutboxStage.failed => RoomDeliveryState.failed,
          MediaOutboxStage.ackUnknown => RoomDeliveryState.waitingNetwork,
          MediaOutboxStage.sent => RoomDeliveryState.sent,
          _ => RoomDeliveryState.sending,
        },
        imageWidth: task.width,
        imageHeight: task.height,
        videoDuration: task.durationMs == null
            ? null
            : Duration(milliseconds: task.durationMs!),
      );
    }
    _echoRevision++;
    unawaited(refresh());
  }

  /// A gallery video can wait for a cloud original before its coordinator is
  /// admitted. Its stable transaction is already known and is only projected.
  void projectPreparingMedia(
      {required String txid,
      required RoomMessageKind kind,
      required String mimeType}) {
    if (_disposed) return;
    latestLocalSendIntent = txid;
    _mediaProjectionIds.add(txid);
    _restoreLatest();
    _localEchoes[txid] = RoomMessageViewModel(
        id: txid,
        transactionId: txid,
        senderId: '',
        text: kind == RoomMessageKind.video ? '[视频消息]' : '[图片消息]',
        isOwn: true,
        deliveryState: RoomDeliveryState.sending,
        timestamp: _nextLocalTimestamp(),
        kind: kind,
        mimeType: mimeType);
    _echoRevision++;
    unawaited(refresh());
  }

  void discardMediaProjection(String txid) {
    if (_disposed) return;
    _canceledMedia.add(txid);
    _localEchoes.remove(txid);
    _mediaEchoes.remove(txid);
    _echoRevision++;
    unawaited(refresh());
  }

  void failPreparingMedia(String txid) {
    final local = _localEchoes[txid];
    if (_disposed || local == null || _canceledMedia.contains(txid)) return;
    _localEchoes[txid] =
        local.copyWith(deliveryState: RoomDeliveryState.failed);
    _echoRevision++;
    unawaited(refresh());
  }

  List<RoomMessageViewModel> _snapshot() {
    final snapshot = adapter.snapshot();
    // An empty final page can change pending eligibility without changing rows.
    final pendingBounds = _localEchoes.isEmpty && _mediaEchoes.isEmpty
        ? null
        : (
            (_windowSource?.hasEarlierWindow ?? false) ||
                (_windowSource != null &&
                    adapter is RoomHistoryStatus &&
                    (adapter as RoomHistoryStatus).canLoadHistory),
            (_windowSource?.hasLaterWindow ?? false) || hasFutureHistory,
          );
    // Legacy adapters may return fresh models/lists. Compare before allocating
    // merge structures, including when pending sends have not changed.
    var sameSource = snapshot.length == _sourceSnapshot.length;
    if (sameSource) {
      for (var i = 0; i < snapshot.length; i++) {
        if (!_sourceSnapshot[i].samePresentation(snapshot[i])) {
          sameSource = false;
          break;
        }
      }
    }
    if (sameSource &&
        _echoRevision == _projectedEchoRevision &&
        pendingBounds == _projectedPendingBounds) {
      return messages;
    }
    if (!sameSource) _sourceSnapshot = List.unmodifiable(snapshot);
    _projectedEchoRevision = _echoRevision;
    _projectedPendingBounds = pendingBounds;
    final result = <RoomMessageViewModel>[];
    final seen = <String>{};
    final pending = <RoomMessageViewModel>[];
    void add(RoomMessageViewModel message) {
      if (!seen.add(message.stableId)) return;
      final previousIndex = _indexById[message.stableId];
      final previous = previousIndex == null ? null : messages[previousIndex];
      result.add(previous != null && previous.samePresentation(message)
          ? previous
          : message);
    }

    for (var message in snapshot) {
      final alias = _eventTransactions[message.id];
      if (alias != null && alias != message.transactionId) {
        message = message.copyWith(transactionId: alias);
      }
      // A canceled coordinator item may publish a late local failure. Hide
      // that projection while still admitting a real, already-submitted echo.
      if (_canceledMedia.contains(message.stableId) &&
          (message.deliveryState != RoomDeliveryState.sent ||
              message.isSdkLocalEcho)) {
        continue;
      }
      final localKey =
          _localEchoes.containsKey(message.stableId) ? message.stableId : alias;
      final local = _mediaEchoes[message.stableId] ?? _localEchoes[localKey];
      if (local != null) {
        final confirmed = message.deliveryState == RoomDeliveryState.sent &&
            !message.isSdkLocalEcho;
        final transaction = local.transactionId!;
        _eventTransactions[message.id] = transaction;
        message = message.copyWith(
            transactionId: local.transactionId,
            timestamp: confirmed ? message.timestamp : local.timestamp,
            deliveryState:
                confirmed ? RoomDeliveryState.sent : local.deliveryState);
        if (confirmed) {
          _localEchoes.remove(local.transactionId);
          _mediaEchoes.remove(local.transactionId);
        } else {
          pending.add(message);
          continue;
        }
      }
      add(message);
    }
    sortTimelineChronologically(result, (message) => message.timestamp);
    final firstTimestamp = result.firstOrNull?.timestamp;
    final lastTimestamp = result.lastOrNull?.timestamp;
    // Preserve original pending timestamps, but do not splice weeks-old
    // failures into a latest window before intermediate history is visited.
    for (final local in [
      ...pending,
      ...{
        ..._localEchoes,
        ..._mediaEchoes,
      }.values.where((m) => !_canceledMedia.contains(m.stableId))
    ]) {
      if (seen.contains(local.stableId)) continue;
      if (!timelineWindowContains(local.timestamp,
          first: firstTimestamp,
          last: lastTimestamp,
          hasEarlier: pendingBounds?.$1 ?? false,
          hasLater: pendingBounds?.$2 ?? false)) {
        continue;
      }
      final index =
          result.indexWhere((m) => m.timestamp.isAfter(local.timestamp));
      add(local);
      if (index >= 0) result.insert(index, result.removeLast());
    }
    _boundWindow(result);
    if (result.length == messages.length) {
      var same = true;
      for (var i = 0; i < result.length; i++) {
        if (!identical(result[i], messages[i])) {
          same = false;
          break;
        }
      }
      if (same) return messages;
    }
    return List.unmodifiable(result);
  }

  void _boundWindow(List<RoomMessageViewModel> rows) {
    _clippedEarlier = _clippedLater = false;
    if (_windowSource == null || rows.length <= 200) return;
    final excess = rows.length - 200;
    final earlier = _overflowTowardEarlier ??
        ((_windowSource?.hasLaterWindow ?? false) || isViewingHistoryContext);
    var start = earlier ? 0 : excess;
    final anchor = rows.indexWhere((message) =>
        message.id == _retainedWindowEventId ||
        message.stableId == _retainedWindowEventId);
    if (anchor >= 0) {
      start =
          start.clamp((anchor - 199).clamp(0, excess), anchor.clamp(0, excess));
    }
    // Keep one contiguous chronological slice and the actual reading anchor
    // when pending hydration increases a full source window beyond its bound.
    _clippedEarlier = start > 0;
    _clippedLater = start < excess;
    rows.removeRange(start + 200, rows.length);
    if (start > 0) rows.removeRange(0, start);
  }

  // Pending/failed entries have no server timestamp yet. Anchor the insertion
  // after the visible timeline even when the phone clock lags the server.
  // A confirmed event always keeps its authoritative server timestamp.
  DateTime _nextLocalTimestamp() {
    var next = DateTime.now();
    final newest = newestMessage;
    for (final message in [
      if (newest != null) newest,
      ..._localEchoes.values
    ]) {
      if (!next.isAfter(message.timestamp)) {
        next = message.timestamp.add(const Duration(microseconds: 1));
      }
    }
    return next;
  }

  /// 历史消息加载状态（上滑到顶自动加载的 UI 反馈）：
  /// [historyLoading] 为 true 时顶部显示加载图标；
  /// [historyExhausted] 为 true 表示已无更多历史（显示"没有更多了"）。
  Object? _activeHistoryRequest;
  Object? _historyLoadingOwner;
  bool get historyLoading => _historyLoadingOwner != null;
  bool historyExhausted = false;
  int _timelineOperationGeneration = 0;
  int _eventLookupGeneration = 0;

  int? _refreshFrame;
  Timer? _refreshDeadline;
  String? _publishedNewestId;
  bool _publishedHasLater = false;

  /// SDK bursts share one scheduled frame. Background/no-frame delivery still
  /// publishes within 50 ms. Explicit local operations call refresh directly.
  void scheduleRefresh() {
    if (!_sourceActive || _refreshFrame != null) return;
    void flush() {
      final frame = _refreshFrame;
      _refreshFrame = null;
      if (frame != null) {
        SchedulerBinding.instance.cancelFrameCallbackWithId(frame);
      }
      _refreshDeadline?.cancel();
      _refreshDeadline = null;
      if (_sourceActive) unawaited(refresh());
    }

    _refreshFrame =
        SchedulerBinding.instance.scheduleFrameCallback((_) => flush());
    _refreshDeadline = Timer(const Duration(milliseconds: 50), flush);
  }

  final _replyDependencies = <String, RoomMessageViewModel?>{};
  bool _updateReplyDependencies(List<RoomMessageViewModel> active) {
    if (_windowSource == null) return false;
    final ids = {
      for (final m in active)
        if (m.replyToEventId != null) m.replyToEventId!
    };
    var changed = false;
    _replyDependencies.removeWhere((id, _) => !ids.contains(id));
    for (final id in ids) {
      final next = _windowSource!.findMessage(id);
      final before = _replyDependencies[id];
      if (before == null
          ? next != null
          : next == null || !before.samePresentation(next)) {
        changed = true;
      }
      _replyDependencies[id] = next;
    }
    return changed;
  }

  Future<void> refresh() async {
    if (!_sourceActive) return;
    // A direct operation (send acknowledgment, history or navigation) consumes
    // the same latest source as a queued SDK burst. Do not project it again on
    // the next frame; events arriving after this synchronous read can schedule
    // a fresh refresh normally.
    _refreshDeadline?.cancel();
    _refreshDeadline = null;
    final frame = _refreshFrame;
    _refreshFrame = null;
    if (frame != null) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(frame);
    }
    final watch =
        PerformanceMetrics.instance.enabled ? (Stopwatch()..start()) : null;
    final next = _snapshot();
    final newestId = newestMessage?.id;
    final viewingHistory = isViewingHistoryContext;
    final repliesChanged = _updateReplyDependencies(next);
    if (repliesChanged ||
        !identical(next, messages) ||
        newestId != _publishedNewestId ||
        hasLaterWindow != _publishedHasLater ||
        viewingHistory != _publishedViewingHistory) {
      messages = next;
      _publishedNewestId = newestId;
      _publishedHasLater = hasLaterWindow;
      _publishedViewingHistory = viewingHistory;
      _publish();
    }
    if (watch != null) {
      PerformanceMetrics.instance.record(
          PerformanceOperation.timelineRefresh, watch.elapsedMicroseconds);
    }
    onSourceRefreshed?.call();
  }

  /// 重建失败消息的本地发送条目；传输事务 ID 由适配器保留以防重复投递。
  ///
  /// 手动重试：把 `failed` / `waitingNetwork` 行翻回 [RoomDeliveryState.sending]
  /// 并复用捕获的发送回调与同一 txid。
  Future<void> retry(String transactionId) async {
    if (_disposed ||
        _inFlightTxids.contains(transactionId) ||
        _foreignOutboxTransactions.contains(transactionId)) {
      return;
    }
    final journal = _outboxJournal;
    OutboxMessage? retryRow;
    if (journal != null) {
      final row = await journal.findByTxid(transactionId);
      if (row != null && !await journal.resetServerRetry(row.localId)) return;
      retryRow = row;
    }
    _serverRetryTimers.remove(transactionId)?.cancel();
    _serverRetryAttempts.remove(transactionId);
    return _retry(transactionId, rethrowErrors: true, outboxRow: retryRow);
  }

  Future<void> _retry(String transactionId,
      {required bool rethrowErrors, OutboxMessage? outboxRow}) async {
    if (_disposed ||
        _inFlightTxids.contains(transactionId) ||
        !(canDispatchNow?.call() ?? true) ||
        !(canSendNow?.call() ?? true) ||
        _foreignOutboxTransactions.contains(transactionId)) {
      return;
    }
    if (!_retrying.add(transactionId)) return;
    final alias = _eventTransactions[transactionId];
    final tx = _localEchoes.containsKey(transactionId)
        ? transactionId
        : _localEchoes.containsKey(alias)
            ? alias
            : null;
    PerformanceTrace? trace;
    final standaloneRetry = tx == null && outboxRow == null;
    if (tx != null) _waitingNetworkIds.remove(tx);
    _attachNetworkRecoveryWatch();
    final attemptRevision = _networkRecoveryRevision;
    var adapterRetryAttempted = false;
    var adapterRetrySucceeded = false;
    PerformanceResult? adapterRetryFailure;
    try {
      if (tx != null) {
        // A retry is another attempt of the same pending message. Keep its
        // insertion time; dispatch diagnostics track attempt timing separately.
        final fresh = _localEchoes[tx]!
            .copyWith(deliveryState: RoomDeliveryState.sending);
        _echoRevision++;
        _localEchoes[tx] = fresh;
        messages = _snapshot();
        _publish();
        final exists = adapter
            .snapshot()
            .any((m) => m.id == transactionId || m.stableId == tx);
        if ((!exists || _tracksOutbox(fresh)) && _senders.containsKey(tx)) {
          final retainedTrace = _retainedSendTrace(tx);
          trace = retainedTrace ??
              _openSendTrace(tx, outboxRow, fromComposer: false);
          if (retainedTrace?.isRecording ?? false) retainedTrace!.retryCount++;
          await _dispatch(tx, fresh, trace: trace);
          return;
        }
      }
      adapterRetryAttempted = true;
      final retryDiagnostics = adapter;
      if (retryDiagnostics is RoomRetryDiagnostics) {
        await (retryDiagnostics as RoomRetryDiagnostics)
            .retryWithDiagnostics(transactionId, () {
          final key = tx ?? transactionId;
          final retainedTrace = _retainedSendTrace(key);
          final current = retainedTrace ??
              _openSendTrace(key, outboxRow, fromComposer: false);
          // Attempts happen even when the recorder cannot admit a span.
          if (retainedTrace != null || standaloneRetry) current.retryCount++;
          _sendTraceLeases[key]?.sdkInFlight = true;
          trace = current;
          return current;
        });
      } else {
        // A void retry Future may mean queue admission or a no-op. Unknown
        // adapters keep their existing behavior without fabricated SDK data.
        await adapter.retry(transactionId);
      }
      // 保留适配器已有完成语义和 outbox 结算；SDK 诊断仅由实际发送回调确认。
      if (tx != null && _localEchoes.containsKey(tx)) {
        await _persistOutboxOutcome(
            tx, _localEchoes[tx]!, RoomDeliveryState.sent,
            error: null);
      }
      adapterRetrySucceeded = true;
    } catch (error) {
      if (adapterRetryAttempted) {
        trace?.setNetwork(error: _sendPerformanceNetworkError(error));
        adapterRetryFailure = PerformanceResult.failed;
      }
      if (tx != null && _localEchoes.containsKey(tx)) {
        _echoRevision++;
        final state = _noteFailure(tx, error, attemptRevision: attemptRevision);
        adapterRetryFailure = state == RoomDeliveryState.waitingNetwork
            ? PerformanceResult.waitingNetwork
            : PerformanceResult.failed;
        _localEchoes[tx] = _localEchoes[tx]!.copyWith(deliveryState: state);
        // 手动重试同样要把结果写回 outbox，否则重启后状态会漂移。
        await _persistOutboxOutcome(tx, _localEchoes[tx]!, state, error: error);
      }
      if (rethrowErrors) rethrow;
    } finally {
      _retrying.remove(transactionId);
      if (tx != null) _resumeSettledWaiting(tx, attemptRevision);
      var refreshed = false;
      try {
        await refresh();
        refreshed = true;
      } finally {
        final current = trace;
        if (adapterRetryAttempted && current != null) {
          _sendTraceLeases[tx ?? transactionId]?.sdkInFlight = false;
          if (adapterRetrySucceeded) {
            if (refreshed && !_disposed) {
              try {
                current.mark(PerformanceStage.timelinePublished);
              } catch (_) {
                // Observation failure cannot replace the actual SDK result.
              }
            }
            _finishSendTrace(
                tx ?? transactionId, current, PerformanceResult.success);
          } else if (adapterRetryFailure != PerformanceResult.waitingNetwork) {
            _finishSendTrace(
                tx ?? transactionId, current, PerformanceResult.failed,
                retainSdkContext: standaloneRetry);
          }
        }
        if (standaloneRetry && adapterRetrySucceeded) {
          current?.correlationContext.close();
        }
      }
    }
  }

  /// 上滑加载更早的历史消息：进行中/已耗尽时为幂等空操作；
  /// 加载后消息数不增长即判定历史已取尽。
  Future<void> loadHistory() async {
    if (_disposed || _activeHistoryRequest != null || historyExhausted) return;
    final generation = _timelineOperationGeneration;
    final owner = Object();
    final clock = Stopwatch()..start();
    final diagnostics = ChatDiagnostics.instance;
    final diagnosticGeneration = diagnostics.sessionGeneration;
    _activeHistoryRequest = owner;
    _historyLoadingOwner = owner;
    _publish();
    try {
      final before = messages.length;
      await adapter.loadHistory();
      if (_disposed ||
          !identical(_activeHistoryRequest, owner) ||
          generation != _timelineOperationGeneration) {
        return;
      }
      messages = _snapshot();
      historyExhausted = adapter is RoomHistoryStatus
          ? !(adapter as RoomHistoryStatus).canLoadHistory
          : messages.length <= before;
    } catch (error) {
      _recordFailure(diagnostics, diagnosticGeneration,
          ChatDiagnosticStage.historyLoad, error, clock.elapsed);
      rethrow;
    } finally {
      if (clock.elapsed > const Duration(seconds: 2) &&
          identical(diagnostics, ChatDiagnostics.instance) &&
          diagnostics.sessionGeneration == diagnosticGeneration) {
        diagnostics.record(
            stage: ChatDiagnosticStage.historyLoad,
            error: ChatDiagnosticError.slow,
            elapsed: clock.elapsed);
      }
      if (identical(_activeHistoryRequest, owner)) {
        _activeHistoryRequest = null;
        if (identical(_historyLoadingOwner, owner)) {
          _historyLoadingOwner = null;
        }
        if (!_disposed) _publish();
      }
    }
  }

  /// Loads newer remote pages for an anchored context. This is deliberately
  /// distinct from [showLaterWindow], which only shifts already loaded rows.
  Future<void> loadFutureHistory() async {
    if (_disposed || adapter is! RoomFutureHistoryStatus) return;
    final source = adapter as RoomFutureHistoryStatus;
    if (_activeHistoryRequest != null || !source.hasFutureHistory) return;
    final generation = _timelineOperationGeneration;
    final owner = Object();
    _activeHistoryRequest = owner;
    try {
      await source.loadFutureHistory();
      if (_disposed ||
          !identical(_activeHistoryRequest, owner) ||
          generation != _timelineOperationGeneration) {
        return;
      }
      historyExhausted = false;
      await refresh();
    } finally {
      if (identical(_activeHistoryRequest, owner)) {
        _activeHistoryRequest = null;
      }
    }
  }

  Future<void> markRead() => adapter.markRead();

  Iterable<RoomHistoryDayMetadata> get loadedDayMetadata =>
      adapter is RoomHistoryDateCapability
          ? (adapter as RoomHistoryDateCapability).loadedDayMetadata
          : const [];

  bool get isViewingHistoryContext =>
      adapter is RoomHistoryDateCapability &&
      (adapter as RoomHistoryDateCapability).isViewingHistoryContext;

  Future<RoomHistoryDayLocation?> locateDay(DateTime localDay) async {
    if (_disposed || adapter is! RoomHistoryDateCapability) return null;
    final generation = ++_timelineOperationGeneration;
    final wasLoading = historyLoading;
    _activeHistoryRequest = null;
    _historyLoadingOwner = null;
    if (wasLoading) _publish();
    final location =
        await (adapter as RoomHistoryDateCapability).locateDay(localDay);
    if (_disposed ||
        generation != _timelineOperationGeneration ||
        location == null) {
      return null;
    }
    historyExhausted = false;
    await refresh();
    return location;
  }

  /// 日期索引中已知的最早月份（可为 null = 未知，**不得**回退成 1970）。
  CalendarMonth? get earliestMonth => adapter is RoomHistoryDateCapability
      ? (adapter as RoomHistoryDateCapability).earliestMonth
      : null;

  /// 月级 metadata 查询（只读日期状态；不加载正文/媒体）。
  ///
  /// 本地索引优先，覆盖不足时有界探测；过期结果由 capability 的 generation
  /// guard 丢弃，调用方还需用自己的 generation 再次校验。
  Future<RoomHistoryMonthDays> loadMonthDays(CalendarMonth month) {
    if (_disposed || adapter is! RoomHistoryDateCapability) {
      return Future.value(RoomHistoryMonthDays(month: month));
    }
    return (adapter as RoomHistoryDateCapability).loadMonthDays(month);
  }

  void cancelMonthLookup() {
    if (_disposed) return;
    if (adapter is RoomHistoryDateCapability) {
      (adapter as RoomHistoryDateCapability).cancelMonthLookup();
    }
  }

  /// 该日已知 anchor（月 metadata 已给出时跳过重复 timestamp_to_event）。
  String? anchorForDay(DateTime localDay) =>
      adapter is RoomHistoryDateCapability
          ? (adapter as RoomHistoryDateCapability).anchorForDay(localDay)
          : null;

  void cancelPendingDateLookup() {
    if (_disposed) return;
    _timelineOperationGeneration++;
    final wasLoading = historyLoading;
    _activeHistoryRequest = null;
    _historyLoadingOwner = null;
    if (adapter is RoomHistoryDateCapability) {
      (adapter as RoomHistoryDateCapability).cancelPendingDateLookup();
    }
    if (wasLoading) _publish();
  }

  Future<void> selectLatest() => showLatest();

  Future<Uint8List> loadAttachment(String eventId) =>
      adapter.loadAttachment(eventId);

  Future<Uint8List?> loadThumbnail(String eventId) =>
      adapter.loadThumbnail(eventId);

  Future<String> sendRedPacketReference(
    String packetId,
    String greeting, {
    String? mode,
    String? recipientId,
    String? recipientMatrixId,
  }) {
    beginLocalSend();
    return adapter.sendRedPacketReference(packetId, greeting,
        mode: mode,
        recipientId: recipientId,
        recipientMatrixId: recipientMatrixId);
  }

  Future<String> sendTransferReference(
    String transferId,
    String amount,
    String? note, {
    String? receiverId,
    String? receiverMatrixId,
  }) {
    beginLocalSend();
    return adapter.sendTransferReference(transferId, amount, note,
        receiverId: receiverId, receiverMatrixId: receiverMatrixId);
  }

  /// 发送一条文本消息（用户点击发送 / 恢复流程 / 初始 outbox 共用本路径）。
  ///
  /// 顺序**绝不**颠倒：创建乐观行 → **先持久化 outbox 行** → 交给传输层 →
  /// 按结果更新状态。因此进程在任意时刻死掉，消息都还在本地 outbox 里。
  ///
  /// [outboxRow] 由恢复流程传入：复用该行**原有的 txid**（幂等）与状态；
  /// 为空时按当前时间生成新 txid（只在"新建一条消息"时发生一次）。
  ///
  /// 返回服务端 event id（未派发/失败时为 null）。性能契约不变：一条本地
  /// 消息只产生一次可见发布。
  Future<String?> sendText(
    String text, {
    Future<String> Function(String transactionId)? send,
    String? replyToEventId,
    String? replyExcerpt,
    RoomMessageKind kind = RoomMessageKind.text,
    String? mimeType,
    Duration voiceDuration = const Duration(seconds: 1),
    bool isFlashPhoto = false,
    OutboxMessage? outboxRow,
  }) async {
    if (_disposed) return null;
    if (outboxRow != null &&
        outboxRoomId != null &&
        outboxRow.roomId != null &&
        outboxRow.roomId != outboxRoomId) {
      restoreOutboxMessage(outboxRow);
      return null;
    }
    final tx = outboxRow?.txid ??
        'local-${DateTime.now().microsecondsSinceEpoch}-${_sequence++}';
    // 同一 txid 只允许一次在途派发：恢复流程与用户点击可能同时命中同一行。
    if (_inFlightTxids.contains(tx)) {
      // Preserve the original latest-window projection even when a duplicate
      // durable row cannot be dispatched.
      if (outboxRow == null) _restoreLatest();
      messages = _snapshot();
      _reindex();
      return null;
    }
    final existingTrace = _retainedSendTrace(tx);
    final trace = existingTrace ?? _openSendTrace(tx, outboxRow);
    try {
      if (outboxRow == null) _restoreLatest();
      messages = _snapshot();
      _reindex();
    } catch (_) {
      _finishSendTrace(tx, trace, PerformanceResult.failed);
      rethrow;
    }
    final permitted = canSendNow?.call() ?? true;
    replyToEventId ??= outboxRow?.replyToEventId;
    replyExcerpt ??= outboxRow?.replyExcerpt;
    final local = RoomMessageViewModel(
        id: tx,
        transactionId: tx,
        senderId: '',
        text: text,
        isOwn: true,
        timestamp: outboxRow == null
            ? _nextLocalTimestamp()
            : _localTimestampFor(outboxRow.createdAt),
        deliveryState:
            permitted ? RoomDeliveryState.local : RoomDeliveryState.failed,
        replyToEventId: replyToEventId,
        replyExcerpt: replyExcerpt,
        kind: kind,
        mimeType: mimeType,
        voiceDuration: voiceDuration,
        isFlashPhoto: isFlashPhoto);
    final transport = adapter;
    _senders[tx] = () => send != null
        ? send(tx)
        : outboxRow?.hasTextMetadata == true
            ? _sendPersistedText(outboxRow!)
            : transport is RoomOptimisticTextAdapter
                ? (transport as RoomOptimisticTextAdapter)
                    .sendTextWithTransaction(text, tx)
                : adapter.sendText(text);
    _echoRevision++;
    _localEchoes[tx] = local;
    // Recovery and a page timer can revisit an existing durable identity.
    // Keep one visible row so projection indexes never point at a duplicate.
    messages = outboxRow != null
        ? _snapshot()
        : messages.any((message) => message.stableId == tx)
            ? [
                for (final message in messages)
                  message.stableId == tx ? local : message
              ]
            : [...messages, local];
    if (_windowSource != null && messages.length > 200) {
      messages = List.unmodifiable(messages.skip(messages.length - 200));
    }
    if (outboxRow == null) latestLocalSendIntent = tx;
    _publish();
    if (!permitted) {
      await _persistOutboxOutcome(tx, local, RoomDeliveryState.failed,
          error: null, outboxRow: outboxRow);
      _finishSendTrace(tx, trace, PerformanceResult.rejected);
      return null;
    }
    if (identical(trace, existingTrace)) trace.retryCount++;
    return _dispatch(tx, local, outboxRow: outboxRow, trace: trace);
  }

  /// 恢复一条持久化的 outbox 行到时间线，但**不派发**（例如服务端已明确
  /// 拒绝过的 `failed` 行，或还没轮到派发的行）。用户点击重试仍走既有
  /// [retry] 路径，复用同一 txid。
  void restoreOutboxMessage(OutboxMessage row) {
    if (_disposed || row.content.trim().isEmpty) return;
    final tx = row.txid;
    final foreign = outboxRoomId != null &&
        row.roomId != null &&
        row.roomId != outboxRoomId;
    if (foreign) _foreignOutboxTransactions.add(tx);
    if (_localEchoes.containsKey(tx)) return;
    messages = _snapshot();
    _reindex();
    final local = RoomMessageViewModel(
      id: tx,
      transactionId: tx,
      senderId: '',
      text: row.content,
      isOwn: true,
      // BUG 回归（真机）：恢复失败行必须保留原始 createdAt——
      // `_localTimestampFor` 的"钳位到最新之后"只适用于乐观新发送；
      // 失败行被钳位后会退回重进时永远排在最底部。
      timestamp: row.createdAt,
      // Source routing limits retries, not the actual delivery outcome.
      deliveryState: roomDeliveryStateOf(row.status),
      replyToEventId: row.replyToEventId,
      replyExcerpt: row.replyExcerpt,
    );
    final transport = adapter;
    _senders[tx] = () => row.hasTextMetadata
        ? _sendPersistedText(row)
        : transport is RoomOptimisticTextAdapter
            ? (transport as RoomOptimisticTextAdapter)
                .sendTextWithTransaction(row.content, tx)
            : adapter.sendText(row.content);
    _echoRevision++;
    _localEchoes[tx] = local;
    if (!foreign) _armDurableRetry(row);
    // Use the same deduplication, timestamp and window policy as refresh.
    messages = _snapshot();
    _publish();
  }

  /// Refresh only echoes already owned by this page; a background sender may
  /// settle them after canonical routing declined this page's claim.
  Future<void> reconcileOutboxStatuses() async {
    final journal = _outboxJournal;
    if (_disposed || journal == null) return;
    for (final tx in _localEchoes.keys.toList()) {
      final row = await journal.findByTxid(tx);
      if (_disposed) return;
      if (row != null) _reconcileOutboxMessage(row);
    }
  }

  Future<String> _sendPersistedText(OutboxMessage row) {
    final send = sendPersistedText;
    if (send == null) throw StateError('Structured text transport unavailable');
    return send(row);
  }

  void _reconcileOutboxMessage(OutboxMessage row) {
    final tx = row.txid;
    final echo = _localEchoes[tx];
    if (_disposed || echo == null) return;
    if (outboxRoomId != null &&
        row.roomId != null &&
        row.roomId != outboxRoomId) {
      _foreignOutboxTransactions.add(tx);
    }
    _armDurableRetry(row);
    final state = roomDeliveryStateOf(row.status);
    if (state == RoomDeliveryState.sent) {
      _eventTransactions[tx] = tx;
      _senders.remove(tx);
    }
    if (state != RoomDeliveryState.waitingNetwork) {
      _waitingNetworkIds.remove(tx);
    }
    if (echo.deliveryState == state) return;
    _echoRevision++;
    _localEchoes[tx] = echo.copyWith(deliveryState: state);
    messages = _snapshot();
    _publish();
  }

  void _armDurableRetry(OutboxMessage row) {
    if (_disposed || _foreignOutboxTransactions.contains(row.txid)) return;
    final deadline = row.nextServerRetryAt;
    if (!row.status.isAutoDispatchable) {
      _serverRetryTimers.remove(row.txid)?.cancel();
      _serverRetryWakeups.remove(row.txid);
      _waitingNetworkIds.remove(row.txid);
      return;
    }
    _waitingNetworkIds.add(row.txid);
    _attachNetworkRecoveryWatch();
    if (deadline == null) {
      _serverRetryTimers.remove(row.txid)?.cancel();
      _serverRetryWakeups.remove(row.txid);
      return;
    }
    final wakeup = (deadline.millisecondsSinceEpoch, row.retryCount);
    if (_serverRetryWakeups[row.txid] == wakeup) return;
    _serverRetryWakeups[row.txid] = wakeup;
    _serverRetryTimers.remove(row.txid)?.cancel();
    final remaining =
        deadline.difference(_outboxJournal?.now ?? DateTime.now());
    _serverRetryTimers[row.txid] =
        Timer(remaining.isNegative ? Duration.zero : remaining, () {
      _serverRetryTimers.remove(row.txid);
      if (!_disposed && (_networkState == null || _networkIsUsable)) {
        unawaited(_retry(row.txid, rethrowErrors: false, outboxRow: row));
      }
    });
  }

  /// 本地时间戳（恢复行用它保持原始顺序；不早于窗口内最后一条）。
  DateTime _localTimestampFor(DateTime createdAt) {
    final next = createdAt;
    final newest = newestMessage;
    if (newest != null && !next.isAfter(newest.timestamp)) {
      return newest.timestamp.add(const Duration(microseconds: 1));
    }
    return next;
  }

  /// 只有在"文本 + 正文非空 + 有持久化日志"时才进入 outbox。
  ///
  /// 图片/视频/语音/红包/转账各自带带外载荷（媒体字节、业务单号），
  /// 重放正文无法重建，因此不进 outbox；它们继续沿用原来的内存乐观路径。
  bool _tracksOutbox(RoomMessageViewModel local) =>
      _outboxJournal != null &&
      local.kind == RoomMessageKind.text &&
      !local.isFlashPhoto &&
      local.text.trim().isNotEmpty;

  /// 把一次派发结果写回 outbox（状态 + 失败原因）。
  ///
  /// 行还不存在时（例如互动门禁在建行前就拒绝、或纯内存路径早退）按结果
  /// **补建**一行：用户的原文不因为在本地被拒就丢失，重进会话仍能看到
  /// 「发送失败」并可手动重试。
  Future<void> _persistOutboxOutcome(
    String tx,
    RoomMessageViewModel local,
    RoomDeliveryState state, {
    required Object? error,
    OutboxMessage? outboxRow,
  }) async {
    final journal = _outboxJournal;
    if (journal == null || !_tracksOutbox(local)) return;
    try {
      final row = outboxRow ??
          await journal.findByTxid(tx) ??
          await journal.persist(
              txid: tx, content: local.text, status: outboxStatusOf(state));
      if (row == null) return;
      if (state == RoomDeliveryState.sent) {
        await journal.complete(row.localId);
      } else {
        await journal.settle(row.localId, outboxStatusOf(state),
            lastError: error == null ? null : 'send_failed', error: error);
      }
      outboxError = null;
    } catch (persistError) {
      // 持久化故障绝不改变消息的可见结果（可用性优先），但必须可见。
      outboxError = persistError;
    }
  }

  Future<String?> _dispatch(
    String tx,
    RoomMessageViewModel local, {
    OutboxMessage? outboxRow,
    PerformanceTrace? trace,
  }) {
    final diagnostics = ChatDiagnostics.instance;
    final generation = diagnostics.sessionGeneration;
    // The UI budget never releases the transport's txid or durable claim.
    // The original operation persists its eventual ACK/error, even after the
    // page is disposed; retry remains blocked until that operation settles.
    final sending =
        _dispatchSettled(tx, local, outboxRow: outboxRow, trace: trace);
    final settled =
        sending.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    _transportSettlements[tx] = settled;
    unawaited(settled.whenComplete(() {
      if (identical(_transportSettlements[tx], settled)) {
        _transportSettlements.remove(tx);
      }
    }));
    return sending.timeout(sendDispatchTimeout, onTimeout: () {
      // This is only the UI observation budget. The underlying durable send
      // may still ACK later, so its one trace remains open for the real result.
      // Session teardown and the recorder's active cap bound hung operations.
      final error = TimeoutException('消息发送超时', sendDispatchTimeout);
      _recordFailure(diagnostics, generation, ChatDiagnosticStage.matrixSend,
          error, sendDispatchTimeout);
      if (!_disposed && _inFlightTxids.contains(tx)) {
        _waitingNetworkIds.add(tx);
        final echo = _localEchoes[tx];
        if (echo != null) {
          _echoRevision++;
          _localEchoes[tx] =
              echo.copyWith(deliveryState: RoomDeliveryState.waitingNetwork);
          messages = _snapshot();
          _publish();
        }
      }
      return null;
    });
  }

  Future<String?> _dispatchSettled(
    String tx,
    RoomMessageViewModel local, {
    OutboxMessage? outboxRow,
    PerformanceTrace? trace,
  }) async {
    if (!(canDispatchNow?.call() ?? true)) {
      // Hold the txid while persistence completes so a readiness notification
      // cannot race a second dispatch against this queued outcome.
      _inFlightTxids.add(tx);
      try {
        if (_outboxJournal == null || !_tracksOutbox(local)) {
          outboxError = StateError('Durable local outbox is unavailable');
        } else {
          await _persistOutboxOutcome(tx, local, RoomDeliveryState.local,
              error: null, outboxRow: outboxRow);
        }
        if (outboxError != null && !_disposed) {
          _echoRevision++;
          _localEchoes[tx] =
              local.copyWith(deliveryState: RoomDeliveryState.failed);
          messages = _snapshot();
          _publish();
        }
      } finally {
        _inFlightTxids.remove(tx);
        _finishSendTrace(tx, trace, PerformanceResult.cancelled);
      }
      if (!_disposed &&
          outboxError == null &&
          (canDispatchNow?.call() ?? true)) {
        unawaited(resumePendingDispatch());
      }
      return null;
    }
    // 乐观行创建时是 `local`；派发一真正开始就**同步**翻成 `sending`，
    // 行绝不会停在「未派发」外观上（`sendText` 的调用方无需 await 即可看到）。
    // `local` 与 `sending` 的呈现完全一致，因此这次内部迁移不再额外通知：
    // 一条本地消息仍然只产生一次可见发布（性能契约：sendText 只发一次通知）。
    final inFlight = local.deliveryState == RoomDeliveryState.sending
        ? local
        : local.copyWith(deliveryState: RoomDeliveryState.sending);
    if (!identical(inFlight, local) && _localEchoes.containsKey(tx)) {
      _echoRevision++;
      _localEchoes[tx] = inFlight;
      messages = _snapshot();
    }
    _inFlightTxids.add(tx);
    _attachNetworkRecoveryWatch();
    final attemptRevision = _networkRecoveryRevision;
    final journal = _outboxJournal;
    final tracks = _tracksOutbox(inFlight);
    OutboxMessage? row = outboxRow;
    final clock = Stopwatch()..start();
    final diagnostics = ChatDiagnostics.instance;
    final diagnosticGeneration = diagnostics.sessionGeneration;
    var diagnosticStage = ChatDiagnosticStage.sendAdmission;
    var finalResult = PerformanceResult.failed;
    var matrixSendStarted = false;
    var deferredForReadiness = false;
    try {
      // ① 先持久化：没有这一行就绝不派发。
      if (journal != null && tracks) {
        if (row == null) {
          trace?.mark(PerformanceStage.databaseSearchStarted);
          row = await journal.findByTxid(tx);
          trace?.mark(PerformanceStage.databaseSearchDone);
          trace?.setDatabase(
              operation: PerformanceDatabaseOperation.outboxQuery,
              rowCount: row == null ? 0 : 1);
        }
        row ??= await journal.persist(
            txid: tx, content: inFlight.text, status: OutboxStatus.queued);
        if (outboxRow == null && row != null) {
          trace?.mark(PerformanceStage.outboxPersist);
        }
        if (row != null && trace != null) {
          onOutboxCorrelation?.call(row.localId, trace.correlationContext);
        }
        if (row != null) {
          // ② 原子认领：认领失败 = 这一行已被（别的派发者）认领或已送达，
          //    本次绝不再发一遍。
          final claimed = await journal.claim(row.localId);
          if (!claimed) {
            final current = await journal.findByTxid(tx);
            if (current != null) _reconcileOutboxMessage(current);
            _finishSendTrace(tx, trace, PerformanceResult.cancelled);
            return null;
          }
        }
      }
      // ③ 派发前快速失败（2026-09-19 房间瘫痪修复）：网络状态机已明确离线
      //    时不进入传输层空等——弱网黑洞连接会让 SDK 房间发送队列的队首
      //    永久卡死，该房间后续消息全部排队。抛网络类错误 → waitingNetwork，
      //    恢复后 `_drainWaitingNetwork` 用同一 txid 自动重发。
      final networkNow = _networkState?.current;
      if (networkNow == NetworkState.offline) {
        throw const SocketException('设备当前离线，消息暂缓派发');
      }
      final sender = _senders[tx];
      if (sender == null) {
        _finishSendTrace(tx, trace, PerformanceResult.cancelled);
        return null;
      }
      // Admission may await storage and canonical-room verification. Check the
      // live gate again after those awaits, immediately before transport.
      if (_disposed || !(canDispatchNow?.call() ?? true)) {
        deferredForReadiness = true;
        if (journal == null || !tracks || row == null) {
          outboxError = StateError('Durable local outbox is unavailable');
        } else {
          await _persistOutboxOutcome(tx, local, RoomDeliveryState.local,
              error: null, outboxRow: row);
        }
        if (!_disposed) {
          _echoRevision++;
          _localEchoes[tx] = local.copyWith(
              deliveryState: outboxError == null
                  ? RoomDeliveryState.local
                  : RoomDeliveryState.failed);
          messages = _snapshot();
          _publish();
        }
        _finishSendTrace(tx, trace, PerformanceResult.cancelled);
        return null;
      }
      trace?.mark(PerformanceStage.sendAdmission);
      diagnosticStage = ChatDiagnosticStage.matrixSend;
      trace?.mark(PerformanceStage.matrixSendStart);
      matrixSendStarted = true;
      final eventId = await sender();
      trace?.mark(PerformanceStage.matrixSendFinish);
      matrixSendStarted = false;
      // The account-scoped journal outlives this page. A room switch must not
      // discard a transport result or leave an acknowledged row in sending.
      await _persistOutboxOutcome(tx, inFlight, RoomDeliveryState.sent,
          error: null, outboxRow: row);
      trace?.mark(PerformanceStage.ack);
      if (_disposed) {
        _finishSendTrace(tx, trace, PerformanceResult.success);
        return eventId;
      }
      _echoRevision++;
      _eventTransactions[eventId] = tx;
      if (_localEchoes.containsKey(tx)) {
        _localEchoes[tx] = inFlight.copyWith(
            id: eventId, deliveryState: RoomDeliveryState.sent);
      }
      _waitingNetworkIds.remove(tx);
      _senders.remove(tx);
      _serverRetryTimers.remove(tx)?.cancel();
      _serverRetryAttempts.remove(tx);
      NotificationFeedback.shared.play(SoundType.messageSent);
      messages = _snapshot();
      _publish();
      trace?.mark(PerformanceStage.timelinePublished);
      _finishSendTrace(tx, trace, PerformanceResult.success);
      return eventId;
    } catch (error) {
      if (matrixSendStarted) trace?.mark(PerformanceStage.matrixSendFinish);
      trace?.setNetwork(error: _sendPerformanceNetworkError(error));
      // Preserve real failures after disposal without reattaching page listeners.
      _recordFailure(diagnostics, diagnosticGeneration, diagnosticStage, error,
          clock.elapsed);
      final durableServerFailure = journal != null &&
          row != null &&
          tracks &&
          isRetryableServerFailure(error);
      var state = _disposed || durableServerFailure
          ? (_isNetworkFailure(error)
              ? RoomDeliveryState.waitingNetwork
              : RoomDeliveryState.failed)
          : _noteFailure(tx, error, attemptRevision: attemptRevision);
      await _persistOutboxOutcome(tx, inFlight, state,
          error: error, outboxRow: row);
      if (journal != null && row != null && tracks) {
        final settled = await journal.findByTxid(tx);
        if (settled != null) {
          state = roomDeliveryStateOf(settled.status);
          if (!_disposed) _armDurableRetry(settled);
        }
      }
      finalResult = state == RoomDeliveryState.waitingNetwork
          ? PerformanceResult.waitingNetwork
          : PerformanceResult.failed;
      if (_disposed) {
        _finishSendTrace(tx, trace, finalResult);
        return null;
      }
      _echoRevision++;
      _localEchoes[tx] = inFlight.copyWith(deliveryState: state);
    } finally {
      _inFlightTxids.remove(tx);
      if (clock.elapsed > const Duration(seconds: 2) &&
          identical(diagnostics, ChatDiagnostics.instance) &&
          diagnostics.sessionGeneration == diagnosticGeneration) {
        diagnostics.record(
            stage: diagnosticStage,
            error: ChatDiagnosticError.slow,
            elapsed: clock.elapsed);
      }
      _resumeSettledWaiting(tx, attemptRevision);
      if (deferredForReadiness &&
          !_disposed &&
          outboxError == null &&
          (canDispatchNow?.call() ?? true)) {
        // Run after any enclosing retry releases its txid ownership.
        unawaited(Future<void>(() => resumePendingDispatch()));
      }
    }
    messages = _snapshot();
    _publish();
    // A failed local echo is visible, but it is not the acknowledged message.
    // Keep this stage for the eventual sent projection after a retry.
    if (finalResult != PerformanceResult.waitingNetwork) {
      _finishSendTrace(tx, trace, finalResult);
    }
    return null;
  }

  @override
  void dispose() {
    _disposed = true;
    // An in-flight transport may still ACK after this page is gone. Retain only
    // those leases until ACK or the central observation deadline.
    for (final entry in _sendTraceLeases.entries.toList(growable: false)) {
      if (_inFlightTxids.contains(entry.key) || entry.value.sdkInFlight) {
        continue;
      }
      _finishSendTrace(
          entry.key,
          entry.value.trace,
          _waitingNetworkIds.contains(entry.key)
              ? PerformanceResult.waitingNetwork
              : PerformanceResult.cancelled);
    }
    for (final timer in _serverRetryTimers.values) {
      timer.cancel();
    }
    _serverRetryTimers.clear();
    _serverRetryWakeups.clear();
    _serverRetryAttempts.clear();
    _inFlightTxids.clear();
    _recoveryManager?.state.removeListener(_handleNetworkStateChanged);
    _recoveryManager = null;
    _refreshDeadline?.cancel();
    if (_refreshFrame != null) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(_refreshFrame!);
    }
    adapter.dispose();
    super.dispose();
  }
}
