import '../../core/permissions/blocked_contacts.dart';
import 'dart:async';

import 'package:matrix/matrix.dart';
import 'package:flutter/widgets.dart';

import '../../core/notification/badge_service.dart'
    show ConversationUnreadSnapshot, UnreadSnapshotSource;
import '../../core/notification/notification_coordinator.dart';
import '../../core/chat_diagnostics.dart';
import '../../core/delivery_delay.dart';
import '../../core/notification/notification_diagnostics.dart';
import '../../core/notification/notification_event.dart';
import '../contacts/user_display_name_resolver.dart';
import 'conversation_preferences.dart';
import 'group_announcement_service.dart';

import 'conversation_presentation.dart';
import 'avatar_url_resolver.dart';
import 'conversation_read_state.dart';
import 'matrix_room_timeline_adapter.dart'
    show
        changliaoCallMessageType,
        changliaoRedPacketMessageType,
        changliaoTransferMessageType;
import 'mute_exception_policy.dart';
import 'nudge_service.dart' show changliaoNudgeEventType;

bool notificationSourceIsForeground() {
  try {
    final state = WidgetsBinding.instance.lifecycleState;
    return state == null || state == AppLifecycleState.resumed;
  } catch (_) {
    return true;
  } // Pure SDK source tests may have no UI binding.
}

// Only an already-decrypted document can enable the announcement exception.
bool isGroupAnnouncementNotification(Event? event) =>
    event?.originalSource?.type == EventTypes.Encrypted &&
    event?.messageType == groupAnnouncementMessageType;

/// Matrix 同步 → 通知事件源（PRD §22）。
///
/// 订阅 [Client.onSync]（SDK 在发出前已将事件合入房间内存，lastEvent
/// 为本地解密后的版本）。E2EE 明文只在设备本地使用，绝不外发
/// （apps/mobile_flutter/AGENTS.md）。
final class MatrixNotificationEventSource implements NotificationEventSource {
  MatrixNotificationEventSource({
    required this.client,
    ConversationReadState? readState,
    UserDisplayNameResolver? displayNameResolver,
    NotificationDiagnostics? diagnostics,
    DateTime Function()? now,
    bool Function()? isForeground,
  })  : readState = readState ?? ConversationReadState.shared(),
        displayNameResolver = displayNameResolver ??
            ContactBackedUserDisplayNameResolver(contactFor: (_) => null),
        diagnostics = diagnostics ?? NotificationDiagnostics.shared,
        now = now ?? DateTime.now,
        isForeground = isForeground ?? notificationSourceIsForeground;

  final Client client;
  final ConversationReadState readState;

  /// 规格#2：通知标题统一走 好友备注>昵称>Matrix名>username>MatrixID。
  final UserDisplayNameResolver displayNameResolver;
  final NotificationDiagnostics diagnostics;
  final DateTime Function() now;
  final bool Function() isForeground;

  final _controller = StreamController<
      ({
        int generation,
        bool hadCursor,
        IncomingNotification notification
      })>.broadcast();
  StreamSubscription<SyncUpdate>? _subscription;
  StreamSubscription<bool>? _cacheSubscription;
  int _cacheGeneration = 0;

  /// 陈旧事件保护：初始增量同步中很久以前的消息不提醒。
  static const _staleWindow = Duration(minutes: 5);

  @override
  Stream<IncomingNotification> get events {
    final owner = client.userID;
    // Account handover can happen after add() and before broadcast delivery.
    return _controller.stream
        .where((entry) =>
            entry.generation == _cacheGeneration &&
            _currentAccount(owner) &&
            // The SDK clears prevBatch before awaiting disk and signaling the reset.
            (!entry.hadCursor || client.prevBatch != null))
        .map((entry) => entry.notification);
  }

  bool _currentAccount(String? owner) {
    final readOwner = readState.accountId;
    return owner != null &&
        client.userID == owner &&
        (readOwner == null || readOwner == owner);
  }

  Future<void> start() async {
    if (_subscription != null) return;
    final owner = client.userID;
    final cursorAtStart = client.prevBatch;
    String? lastServerBatch;
    var awaitingFullSnapshot = false;
    // clearCache() resets the cursor on this same client before restarting /sync.
    _cacheSubscription = client.onCacheCleared.stream.listen((_) {
      _cacheGeneration++;
      lastServerBatch = null;
      awaitingFullSnapshot = true;
    });
    _subscription = client.onSync.stream.listen((sync) {
      if (owner == null || !_currentAccount(owner)) {
        return;
      }
      final next = sync.nextBatch;
      var notify = false;
      // Local echoes and history updates have no server cursor.
      if (next.isNotEmpty) {
        if (awaitingFullSnapshot) {
          awaitingFullSnapshot = false;
        } else if (lastServerBatch != null) {
          notify = next != lastServerBatch;
        } else {
          // The SDK restores its cursor asynchronously and may advance it
          // before the onSync broadcast is delivered.
          final current = client.prevBatch;
          final previous = current == next ? cursorAtStart : current;
          notify = isForeground() &&
              previous?.isNotEmpty == true &&
              next != previous &&
              next != cursorAtStart;
        }
        lastServerBatch = next;
      }
      if (_controller.hasListener) _handleSync(sync, owner, notify: notify);
    });
  }

  Future<void> stop() async {
    _cacheGeneration++;
    await Future.wait<void>([
      if (_subscription != null) _subscription!.cancel(),
      if (_cacheSubscription != null) _cacheSubscription!.cancel(),
    ]);
    _subscription = null;
    _cacheSubscription = null;
  }

  void _handleSync(SyncUpdate sync, String currentUserId,
      {required bool notify}) {
    if (!notify) {
      sync.rooms?.join?.forEach((roomId, update) {
        readState.observeTimeline(
            roomId,
            (update.timeline?.events ?? <MatrixEvent>[])
                .map((event) => event.eventId),
            viewing: isForeground());
        final marker = client.getRoomById(roomId)?.fullyRead;
        if (marker != null && marker.isNotEmpty) {
          readState.markCleared(roomId,
              eventId: marker, updateUnreadMarker: false);
        }
      });
      return;
    }
    final joins = sync.rooms?.join;
    if (joins == null || joins.isEmpty) return;

    final cutoff = now().subtract(_staleWindow);
    final delay = DeliveryDelay();
    var notifiableRooms = 0;
    joins.forEach((roomId, update) {
      final events = update.timeline?.events;
      if (events == null || events.isEmpty) return;
      // PRD §15/§42：同一会话一次同步聚合为一个通知，取最后一条
      // 他人消息事件。
      readState.observeTimeline(roomId, events.map((event) => event.eventId),
          viewing: isForeground());
      final marker = client.getRoomById(roomId)?.fullyRead;
      if (marker != null && marker.isNotEmpty) {
        readState.markCleared(roomId,
            eventId: marker, updateUnreadMarker: false);
      }
      MatrixEvent? lastIncoming;
      DateTime? oldestIncoming;
      for (final event in events) {
        if (event.senderId == currentUserId) continue;
        // Count delayed incremental envelopes even in an open chat or when
        // too old to notify. Ignore full snapshots, echoes and repeated cursors.
        if ((event.type == EventTypes.Message ||
                event.type == EventTypes.Encrypted) &&
            (oldestIncoming == null ||
                event.originServerTs.isBefore(oldestIncoming))) {
          oldestIncoming = event.originServerTs;
        }
        if (readState.wasViewed(roomId, event.eventId)) continue;
        if (!_isNotifiableMessage(event, roomId)) continue;
        if (event.originServerTs.isBefore(cutoff)) continue;
        lastIncoming = event;
      }
      if (oldestIncoming != null && delay.current) {
        final room = client.getRoomById(roomId);
        if (room != null) {
          delay.arrival(
              room.isDirectChat
                  ? ChatDiagnosticStage.matrixDirectArrival
                  : ChatDiagnosticStage.matrixGroupArrival,
              oldestIncoming);
        }
      }
      final incoming = lastIncoming;
      if (incoming == null) return;
      final notification = _build(roomId, incoming, currentUserId);
      if (notification != null) {
        notifiableRooms++;
        _controller.add((
          generation: _cacheGeneration,
          hadCursor: client.prevBatch != null,
          notification: notification
        ));
      }
    });
    // sync 到达诊断（仅在有可通知事件时记录，避免每次心跳刷屏）。
    if (notifiableRooms > 0) {
      diagnostics.record(
          NotificationDiagStage.syncArrived, 'rooms=$notifiableRooms');
    }
  }

  /// 只通知消息类事件；通话信令（m.call.*）由通话状态机处理，
  /// 避免 P0 双重来电路径（PRD §9/§11）。
  bool _isNotifiableMessage(MatrixEvent event, String roomId) {
    final resolved = client.getRoomById(roomId)?.lastEvent;
    // Sync carries the encrypted envelope even when the SDK has already
    // resolved its local type. Filter before aggregation so a call following
    // a real message does not discard that message's notification.
    final type =
        resolved?.eventId == event.eventId ? resolved!.type : event.type;
    // BUG-11 回归：黑名单用户的消息不提醒（入站抑制）。
    if (blockedContacts.isMatrixIdBlocked(event.senderId)) return false;
    return type == EventTypes.Message ||
        type == EventTypes.Encrypted ||
        type == changliaoNudgeEventType;
  }

  IncomingNotification? _build(
    String roomId,
    MatrixEvent raw,
    String currentUserId,
  ) {
    final room = client.getRoomById(roomId);
    if (room == null) return null;

    // 预览与提及检测优先使用 SDK 本地解密后的 lastEvent；ids 不一致
    // （其后又跟了自己/其他事件）时退回通用摘要，绝不为通知阻塞解密。
    final lastEvent = room.lastEvent;
    final Event? decrypted =
        lastEvent != null && lastEvent.eventId == raw.eventId
            ? lastEvent
            : null;

    final isMention = _mentionsCurrentUser(decrypted, currentUserId);
    final preference = preferenceForRoom(room);
    final muteDecision = evaluateMuteNotification(
      MuteExceptionSettings(
        muted: preference.muted,
        notifyMentionMe: preference.notifyMentionMe,
        notifyMentionAll: preference.notifyMentionAll,
        notifyAnnouncement: preference.notifyAnnouncement,
        followedMemberIds: preference.followedMemberIds,
      ),
      MuteEventFacts(
        senderId: raw.senderId,
        mentionsMe: isMention,
        mentionsAll: _mentionsAll(decrypted),
        isAnnouncement: isGroupAnnouncementNotification(decrypted),
      ),
    );

    final user = room.unsafeGetUserFromMemoryOrFallback(raw.senderId);
    final matrixDisplayName = user.calcDisplayname();
    // 规格#1/#2：标题=好友备注（解析器优先级链），绝不裸 Matrix ID。
    final resolvedName = displayNameResolver.resolveSync(
      raw.senderId,
      matrixDisplayName: matrixDisplayName.isEmpty ? null : matrixDisplayName,
    );
    final senderName = resolvedName;
    final preview = _preview(room, decrypted, raw, senderName);
    final avatarUri = room.isDirectChat
        ? Uri.tryParse(displayNameResolver.avatarUrlFor(raw.senderId) ?? '') ??
            user.avatarUrl
        : room.avatar;
    final avatar = MatrixAvatarUrlResolver.resolveImmediately(
        avatarUri: avatarUri?.hasScheme == true
            ? avatarUri
            : (room.isDirectChat ? user.avatarUrl : room.avatar),
        homeserver: client.homeserver,
        accessToken: client.accessToken,
        size: 96);
    final avatarSeed =
        'identity:${Uri.encodeComponent(currentUserId)}:${room.isDirectChat ? raw.senderId : roomId}';

    return IncomingNotification(
      event: NotificationEvent(
        eventId: raw.eventId,
        conversationId: roomId,
        senderId: raw.senderId,
        senderName: senderName,
        conversationName:
            room.isDirectChat ? senderName : room.getLocalizedDisplayname(),
        messageKind: _messageKind(decrypted, raw),
        messagePreview: preview,
        isMention: isMention,
        avatarUrl: avatar?.url,
        avatarHeaders: avatar?.headers ?? const {},
        avatarSeed: avatarSeed,
        groupAvatarMembers: !room.isDirectChat && avatar == null
            ? _groupAvatarMembers(room, preference, currentUserId)
            : const [],
        timestamp: raw.originServerTs,
      ),
      isOwnMessage: false,
      isCurrentConversation: readState.isRoomOpen(roomId),
      muteDecision: muteDecision,
      isAttention: preference.attention && !preference.muted,
    );
  }

  List<NotificationAvatarMember> _groupAvatarMembers(
      Room room, ConversationPreference preference, String account) {
    final members = {
      for (final member in room.getParticipants([Membership.join]))
        member.id: member
    };
    return [
      for (final id
          in reconcileMemberOrder(preference.memberOrderIds, members.keys)
              .take(9))
        _avatarMember(members[id]!, account),
    ];
  }

  NotificationAvatarMember _avatarMember(User member, String account) {
    final name = member.calcDisplayname();
    final identity = displayNameResolver.identityForMember(member.id, name);
    final profileUrl = identity == null
        ? displayNameResolver.avatarUrlFor(member.id)
        : identity.avatarUrl;
    final avatar = MatrixAvatarUrlResolver.resolveImmediately(
      avatarUri: (profileUrl == null ? null : Uri.tryParse(profileUrl)) ??
          (identity?.avatarIsKnown == true ? null : member.avatarUrl),
      homeserver: client.homeserver,
      accessToken: client.accessToken,
      size: 96,
    );
    return (
      name: identity?.displayName ??
          displayNameResolver.resolveSync(member.id, matrixDisplayName: name),
      seed: identity?.cacheKey ??
          'identity:${Uri.encodeComponent('matrix:$account')}:${Uri.encodeComponent(member.id)}',
      url: avatar?.url,
      headers: avatar?.headers ?? const {}
    );
  }

  /// MSC3952 m.mentions.user_ids 优先；兼容正文包含用户 ID/@localpart。
  bool _mentionsCurrentUser(Event? decrypted, String currentUserId) {
    if (decrypted == null) return false;
    final mentions = decrypted.content['m.mentions'];
    if (mentions is Map) {
      final userIds = mentions['user_ids'];
      if (userIds is List && userIds.contains(currentUserId)) return true;
    }
    final body = decrypted.text;
    if (body.contains(currentUserId)) return true;
    final localpart = currentUserId.startsWith('@')
        ? currentUserId.substring(1).split(':').first
        : currentUserId;
    return localpart.isNotEmpty && body.contains('@$localpart');
  }

  bool _mentionsAll(Event? decrypted) {
    if (decrypted == null) return false;
    final mentions = decrypted.content['m.mentions'];
    if (mentions is Map && mentions['room'] == true) return true;
    return decrypted.text.contains('@room');
  }

  NotificationMessageKind _messageKind(Event? decrypted, MatrixEvent raw) {
    final type = decrypted?.type ?? raw.type;
    if (type == changliaoNudgeEventType) {
      return NotificationMessageKind.nudge;
    }
    final messageType = decrypted?.messageType ?? '';
    switch (messageType) {
      case MessageTypes.Image:
        return NotificationMessageKind.image;
      case MessageTypes.Video:
        return NotificationMessageKind.video;
      case MessageTypes.Audio:
        return NotificationMessageKind.voice;
      case MessageTypes.File:
        return NotificationMessageKind.file;
      case changliaoRedPacketMessageType:
        return NotificationMessageKind.redPacket;
      case changliaoTransferMessageType:
        return NotificationMessageKind.transfer;
      case changliaoCallMessageType:
        return NotificationMessageKind.callSummary;
      default:
        return NotificationMessageKind.text;
    }
  }

  /// PRD §8：媒体/红包/转账用固定标签；群聊加"发送者："前缀；
  /// 未解密时不显示正文（隐私优先）。
  String _preview(
      Room room, Event? decrypted, MatrixEvent raw, String senderName) {
    String content;
    if (decrypted != null) {
      final mediaSummary = conversationEventSummaryLabel(
        messageType: decrypted.messageType,
        content: decrypted.content,
        eventType: decrypted.type,
      );
      content = (mediaSummary ?? decrypted.text);
      if (content.isEmpty) content = '[新消息]';
    } else {
      final mediaSummary = conversationEventSummaryLabel(
        messageType: raw.type == EventTypes.Encrypted
            ? ''
            : (raw.content['msgtype']?.toString() ?? ''),
        content: const {},
        eventType: raw.type,
      );
      content = mediaSummary ?? '[新消息]';
    }
    if (room.isDirectChat) return content;
    final sender = senderName.isEmpty ? '好友' : senderName;
    return '$sender：$content';
  }
}

/// 桌面角标未读快照源（PRD §36：服务器计数为事实来源）。
final class MatrixUnreadSnapshotSource implements UnreadSnapshotSource {
  MatrixUnreadSnapshotSource({
    required this.client,
    ConversationReadState? readState,
  }) : readState = readState ?? ConversationReadState.shared();

  final Client client;
  final ConversationReadState readState;

  @override
  Future<List<ConversationUnreadSnapshot>> load() async {
    final currentUserId = client.userID;
    if (currentUserId == null) return const [];
    return [
      for (final room in client.rooms)
        ConversationUnreadSnapshot(
          roomId: room.id,
          unread: readState.unreadCount(
            roomId: room.id,
            serverUnreadCount: room.notificationCount,
            lastEventId: room.lastEvent?.eventId,
            lastEventSenderId: room.lastEvent?.senderId,
            currentUserId: currentUserId,
            manualUnread: preferenceForRoom(room).manualUnread,
          ),
          isMuted: preferenceForRoom(room).muted,
          manualUnread: preferenceForRoom(room).manualUnread,
        ),
    ];
  }
}
