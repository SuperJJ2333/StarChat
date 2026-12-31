import '../../core/maintenance_activity.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart' show RenderPadding;
import 'logical_conversation_timeline.dart';
import 'room_navigation_coordinator.dart';
import '../settings/voice_auto_play_preferences.dart';
import 'coordinated_direct_chat.dart';
import 'conversation_focus_scope.dart';
import 'timeline_scroll_anchor.dart';
import 'bounded_history_search.dart';
import 'room_route_frame_probe.dart';
import 'room_keyboard_transition_probe.dart';
import 'local_room_history_search.dart';
import 'room_search_visibility.dart';
import 'search_media_resolver.dart';
import '../../core/chat_diagnostics.dart';
import '../../core/chat_diagnostic_operation.dart';
import 'nudge_rate_limiter.dart';
// 会话聊天页（RoomPage）：私聊与群聊共用的消息时间线与交互。
// 自 matrix_home_page.dart 拆分（巨石文件治理）。
import 'dart:async';
import 'package:uuid/uuid.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:matrix/matrix.dart'
    show
        MatrixException,
        MatrixSearchSnapshotBudget,
        SyncStatus,
        SyncStatusUpdate;

import 'room_draft_store.dart';
import 'direct_peer_confirmation.dart';
import 'media_load_scheduler.dart';
import 'media_memory_budget.dart';

import 'package:flutter/cupertino.dart';
import 'package:flutter/scheduler.dart';
import '../../ui/chat/group_avatar_mosaic.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/business_api_client.dart';
import '../../core/outbox/outbox_message.dart';
import '../../core/outbox/media_outbox_store.dart';
import '../../core/outbox/media_outbox_recovery_service.dart';
import 'media_outbox_timeline.dart';
import 'media_transfer_budget.dart';
import '../../core/outbox/outbox_room_sender_registry.dart';
import '../../core/outbox/persistent_outbox_manager.dart';
import '../../core/permissions/blocked_contacts.dart';
import '../../core/support_identity_repository.dart';
import '../../ui/chat/flash_photo.dart';
import '../../core/performance_metrics.dart';
import '../../core/performance_trace.dart';
import '../../core/chat_payment_intent.dart';
import 'chat_payment_flow.dart';
import '../contacts/contact_models.dart';
import '../contacts/contact_profile_sections.dart';
import '../contacts/add_friend_profile_page.dart';
import '../contacts/contacts_page.dart';
import '../profile/profile_controller.dart';
import '../../ui/chat/chat_composer_bar.dart';
import '../../ui/chat/wechat_composer.dart' show chatComposerPanelGroupId;
import '../../ui/chat/chat_composer_state.dart';
import '../../ui/chat/chat_emoji_panel.dart';
import '../../ui/chat/chat_more_panel.dart';
import 'package:flutter/services.dart';

import '../../ui/chat/message_action.dart';
import '../../ui/chat/message_bubble_menu.dart';
import '../../ui/chat/message_menu_placement.dart';
import '../../ui/chat/emoji_text_controller.dart';
import '../../ui/chat/message_highlight_pulse.dart';
import '../../ui/components/wechat_toast.dart';
import '../../ui/chat/message_text_selection.dart';
import '../../ui/chat/quote_preview_card.dart';
import '../../ui/chat/quote_return_banner.dart';
import 'reply_message_resolution.dart';
import '../../features/emoji/emoji_shortcode.dart';
import '../../ui/chat/chat_forward_picker_page.dart';
import 'recent_forward_store.dart';
import 'gif_image_policy.dart';
import 'chat_image_preview.dart';
import 'emoji_preview_cache.dart';
import '../../ui/chat/message_scroll_locator.dart';
import '../../ui/chat/latest_message_anchor.dart';
import 'room_image_preview_cache.dart';
import 'group_announcement_page.dart';
import 'video_transcode.dart';
import '../../ui/chat/message_action_sheet.dart' show MessageSelectionBar;
import '../../ui/chat/wechat_attachment_tile.dart';
import '../../ui/chat/wechat_mention_panel.dart';
import '../../ui/chat/wechat_message_bubble.dart';
import '../../ui/chat/wechat_nudge_notice.dart';
import '../../ui/chat/wechat_voice_bubble.dart';
import '../../ui/chat/wechat_call_bubble.dart';
import '../../ui/chat/wechat_video_message.dart';
import '../../ui/chat/account_tools_panel.dart';
import '../../ui/chat/chat_tools.dart';
import '../../ui/components/wechat_scaffold.dart';
import '../../ui/components/modern_action_button.dart';
import '../../ui/components/wechat_nav_title.dart';
import '../../ui/finance/wechat_red_packet_card.dart';
import '../../ui/finance/wechat_transfer_card.dart';
import '../../ui/foundation/changliao_icons.dart';
import '../../ui/foundation/wechat_tokens.dart';
import '../transfer/chat_transfer_adapters.dart';
import '../transfer/chat_transfer_controller.dart';
import '../transfer/chat_transfer_sheet.dart';
import 'matrix_e2ee_client.dart';
import 'matrix_outgoing_work_coordinator.dart';
import 'image_picker_page.dart';
import 'gallery_media_payload.dart';
import 'voice_recording_controller.dart';
import 'call_ui_manager.dart' show callAudioActivity;
import 'voice_playback_controller.dart' hide VoicePlaybackState;
import 'voice_transcriber.dart';
import '../../ui/chat/wechat_hold_to_talk.dart';
import '../../ui/chat/voice_recording_overlay.dart';
import '../../features/emoji/fluent_emoji_catalog.dart';
import '../../ui/chat/emoji_text.dart';
import '../../ui/chat/contain_image_bubble.dart';
import '../../ui/chat/super_emoji_message.dart';
import '../statistics/statistics_tool.dart';
import 'media_cache.dart';
import 'content_addressed_media.dart';
import 'matrix_user_avatar.dart';
import 'profile_repository.dart';
import 'matrix_room_timeline_adapter.dart';
import 'chat_red_packet_adapters.dart';
import 'chat_red_packet_controller.dart';
import 'chat_red_packet_sheet.dart';
import 'group_member_picker.dart';
import 'group_chat_info_controller.dart';
import 'group_chat_info_page.dart';
import '../contacts/member_directory_service.dart';
import '../../ui/chat/chat_search_page.dart';
import 'unread_mention_tracker.dart';
import 'room_mention_store.dart';
import '../../ui/chat/conversation_mention_banner.dart';
import 'video_poster_session_cache.dart';
import 'video_poster_disk_store.dart';
import 'video_poster_diagnostics.dart';
import 'video_poster_pipeline.dart';
import 'chat_search_query_controller.dart'
    show ChatSearchFilters, ChatSearchCursor, ChatSearchSlice;
import 'conversation_preferences.dart';
import '../../core/permissions/interaction_permission.dart';
import 'conversation_presentation.dart';
import 'conversation_read_state.dart';
import 'direct_chat_info_page.dart';
import 'matrix_emoji_vault.dart';
import 'media_message_service.dart';
import 'message_reminder_service.dart';
import 'mention_composer_model.dart';
import 'message_interaction_service.dart';
import 'nudge_service.dart';
import 'local_hidden_events.dart';
import 'room_timeline_controller.dart';
import 'room_outbox_sender.dart';
import 'room_paged_history_source.dart';
import 'sent_video_local_registry.dart';
import 'room_history_date_capability.dart';
import '../../ui/chat/room_image_gallery.dart';
import '../contacts/contact_actions.dart';
import '../finance/finance_card_store.dart';
import '../finance/finance_message_entry.dart';
import '../finance/finance_message_presentation.dart';
import 'media_message_access_policy.dart';
import 'room_media_gallery_projection.dart';
import '../search/local_message_search_repository.dart';
import '../search/room_search_index_pump.dart';
import '../../ui/motion/motion_page_route.dart';

/// Counts the authoritative joined snapshot exactly once per Matrix member.
/// The local account must be present in that snapshot; callers must not infer
/// membership from a stale room object.
int redPacketJoinedMemberCount(
    Iterable<MatrixRoomMemberSnapshot> members, String? selfId) {
  final ids = <String>{
    for (final member in members)
      if (member.isJoined) member.id,
  };
  if (selfId == null || selfId.isEmpty || !ids.contains(selfId)) {
    throw StateError('群成员状态已失效');
  }
  return ids.length;
}

/// A single route's local timeline, prepared while the previous page remains
/// interactive. The route adopts it once; abandoned navigation disposes it.
final class PreparedRoomPageEntry {
  PreparedRoomPageEntry._(this.lease, this.hiddenEvents);
  final MatrixRoomLease lease;
  final LocalHiddenEvents hiddenEvents;
  late final RoomTimelineCapability timeline;
  VoidCallback? _onUpdate;
  bool _adopted = false;
  bool _disposed = false;

  static Future<PreparedRoomPageEntry> prepare(MatrixRoomLease lease,
          {String? anchorRoomId, String? anchorEventId}) async =>
      (await _prepare(lease,
          anchorRoomId: anchorRoomId, anchorEventId: anchorEventId))!;

  static Future<PreparedRoomPageEntry?> prepareCached(MatrixRoomLease lease,
          {String? anchorRoomId, String? anchorEventId}) =>
      _prepare(lease,
          anchorRoomId: anchorRoomId,
          anchorEventId: anchorEventId,
          cachedOnly: true);

  static Future<PreparedRoomPageEntry?> _prepare(MatrixRoomLease lease,
      {String? anchorRoomId,
      String? anchorEventId,
      bool cachedOnly = false}) async {
    final account = lease.roomInfo.currentUserId;
    if (account == null || lease.canceled) {
      throw StateError('Room entry owner unavailable');
    }
    final preferences = await SharedPreferences.getInstance();
    if (lease.canceled) throw StateError('Room entry owner retired');
    // No await between this check and openLogicalRoomTimeline's synchronous
    // head selection. A revoked head falls back to preparation inside RoomPage.
    if (cachedOnly && !lease.owner.hasCachedRoomDisplay(lease.roomInfo.id)) {
      return null;
    }
    final entry = PreparedRoomPageEntry._(
        lease,
        SharedPreferencesLocalHiddenEvents(
            mutationGuard: lease.runLocalHistoryMutation,
            preferences: preferences,
            accountId: account));
    entry.timeline = await lease.openLogicalRoomTimeline(
        cachedFirst: true,
        anchorRoomId: anchorRoomId,
        anchorEventId: anchorEventId,
        onUpdate: () => entry._onUpdate?.call());
    if (lease.canceled) {
      entry.dispose();
      throw StateError('Room entry owner retired');
    }
    return entry;
  }

  RoomTimelineCapability adopt(
      MatrixRoomLease expected, VoidCallback onUpdate) {
    if (_disposed ||
        _adopted ||
        !identical(lease, expected) ||
        lease.canceled) {
      throw StateError('Room entry cannot be adopted');
    }
    _adopted = true;
    _onUpdate = onUpdate;
    return timeline;
  }

  void dispose() {
    if (_disposed || _adopted) return;
    _disposed = true;
    _onUpdate = null;
    timeline.dispose();
  }
}

class RoomPage extends StatefulWidget {
  const RoomPage({
    super.key,
    this.voiceTranscriber,
    required this.api,
    this.performanceTrace,
    this.roomRouteProbe,
    this.interactionRecorder,
    this.onPerformanceContentReady,
    this.remoteSyncStatus,
    this.remoteSyncAlreadyReady = false,
    required this.roomName,
    required this.roomLease,
    this.preparedEntry,
    this.pendingOutbox,
    this.pendingMediaOutbox,
    this.pendingIdentityCache,
    this.mediaSenderFactory,
    this.initialContact,
    this.initialAnchorEventId,
    required this.onCreateGroup,
    this.onCreateGroupWithPeer,
    this.reminderService,
    this.onMessage,
    this.onVoice,
    this.onVideo,
    this.initialIdentityCache,
    this.initialOutbox = const <String>[],
    this.outbox,
    this.readOnly = false,
    this.dispatchReady,
    this.initialAnchorRoomId,
    this.navigationRequests,
    this.requestOutboxDrain,
    this.onOutboxCorrelation,
    this.outboxCorrelationFor,
    this.resolveDirectSendTarget,
    this.onDirectTargetChanged,
    this.initialOutboxLocalIds = const <String>[],
  });

  final BusinessApiClient api;
  final void Function(String localId, PerformanceCorrelationContext context)?
      onOutboxCorrelation;
  final PerformanceCorrelationContext? Function(String localId)?
      outboxCorrelationFor;
  final PerformanceTrace? performanceTrace;
  final RoomRouteFrameProbe? roomRouteProbe;
  final PerformanceTraceRecorder? interactionRecorder;
  final VoidCallback? onPerformanceContentReady;
  final Stream<SyncStatusUpdate>? remoteSyncStatus;
  final bool remoteSyncAlreadyReady;
  final String roomName;
  final MatrixRoomLease roomLease;
  final PreparedRoomPageEntry? preparedEntry;
  final RoomPickedMediaSender Function(MatrixEncryptedMediaGateway gateway)?
      mediaSenderFactory;
  final ContactDetails? initialContact;
  final VoidCallback onCreateGroup;

  /// BUG-16：携带当前会话对端发起群聊（进入发起页即默认选中该对端，
  /// 可取消）；为 null 的入口保持原 [onCreateGroup] 行为。
  final ValueChanged<String?>? onCreateGroupWithPeer;
  final MessageReminderService? reminderService;
  final ContactAction? onMessage;
  final ContactAction? onVoice;
  final ContactAction? onVideo;
  final ProfileRepository? initialIdentityCache;
  final Future<ProfileRepository>? pendingIdentityCache;

  /// 语音转文字实现（可注入；默认系统语音识别）。
  final VoiceTranscriber? voiceTranscriber;

  /// 正式的房间导航契约：全局搜索/深链可携带 anchorEventId 打开房间，
  /// 进入后定位并高亮该消息（不使用全局变量或 SharedPreferences 传参）。
  final String? initialAnchorEventId;

  /// 只读打开（缺陷 0919 项 3）：历史孤儿房间经搜索/通知定位时为 true，
  /// 隐藏输入区与面板——保留查看与定位能力，但不提供任何发送入口。
  final bool readOnly;

  /// Local account access permits durable queueing while live authorization
  /// recovers. Dispatch still goes through the existing lease permission gates.
  final ValueListenable<bool>? dispatchReady;

  final String? initialAnchorRoomId;
  final ValueListenable<RoomOpenRequest>? navigationRequests;
  final VoidCallback? requestOutboxDrain;
  final Future<String> Function(String matrixPeer)? resolveDirectSendTarget;
  final void Function(String roomId)? onDirectTargetChanged;
  final List<String> initialOutboxLocalIds;

  /// Offline First：pending conversation 期间输入、尚未发送的文本。
  /// 页面首次加载完成后按顺序自动发送（弱网/无网时由消息状态机进入
  /// “等待发送”并在网络恢复后重试）。
  ///
  /// 注意：这些原文**只在没有对应持久化 outbox 行时**才会走"新建发送"，
  /// 已落盘的行由 `outbox`（同一 txid）派发，避免同一条消息发两次。
  final List<String> initialOutbox;

  /// 持久化出站消息管理器；为空时回退 [PersistentOutboxManager.shared]。
  final PersistentOutboxManager? outbox;
  final Future<PersistentOutboxManager?>? pendingOutbox;
  final Future<MediaOutboxRecoveryService?> Function()? pendingMediaOutbox;

  @override
  State<RoomPage> createState() => _RoomPageState();
}

/// BUG 2 群成员点击分流：好友 → "好友资料"页；非好友 → 按 Matrix ID
/// 反查业务资料后进"用户资料"页（可"添加到通讯录"）；自己不可点。
/// 反查失败（不存在/拉黑）提示后返回，不再静默无响应。
Future<void> openGroupMemberProfile(
  BuildContext context, {
  required AddFriendGateway api,
  required Future<Map<String, dynamic>> Function(String matrixUserId)
      lookupByMatrixId,
  required GroupChatMember member,
  String? selfMatrixUserId,
  ProfileRepository? identityCache,
  ContactActions? contactActions,
  ContactDetails? friendContact,
  void Function(ContactDetails contact)? onOpenFriendContact,
}) async {
  if (member.matrixUserId == selfMatrixUserId) return;
  if (friendContact != null) {
    onOpenFriendContact?.call(friendContact);
    return;
  }
  try {
    final profile = await lookupByMatrixId(member.matrixUserId);
    if (!context.mounted) return;
    await Navigator.of(context, rootNavigator: true).push(
      MotionPageRoute(
        builder: (_) => AddFriendProfilePage(
          api: api,
          identityCache: identityCache,
          contactActions: contactActions,
          userId: profile['user_id']?.toString() ?? '',
          username: profile['username']?.toString() ?? member.matrixUserId,
          nickname: (profile['nickname']?.toString() ?? '').isNotEmpty
              ? profile['nickname'].toString()
              : member.displayName,
          relationshipState:
              profile['relationship_state']?.toString() ?? 'NONE',
          avatarUrl: profile['avatar_url']?.toString(),
        ),
      ),
    );
  } catch (_) {
    if (!context.mounted) return;
    await showCupertinoDialog<void>(
      context: context,
      builder: (dialogContext) => CupertinoAlertDialog(
        title: const Text('无法获取用户资料'),
        content: const Text('该用户不存在或暂时不可添加。'),
        actions: [
          CupertinoDialogAction(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }
}

/// The first observed sync cycle may start before this route subscribes.
/// Keep partial timings honest and never join phases across an error/retry.
enum _ConversationSyncPhase { unseen, waiting, processing, cleaning, invalid }

class _RoomPageState extends State<RoomPage> with WidgetsBindingObserver {
  RoomKeyboardTransitionProbe? _keyboardProbe;
  ui.FlutterView? _roomFlutterView;

  void _onComposerFocusChanged() {
    _keyboardProbe?.request(inputFocusNode.hasFocus
        ? PerformanceKeyboardDirection.show
        : PerformanceKeyboardDirection.hide);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _roomFlutterView = View.of(context);
    if (_keyboardProbe == null) {
      _keyboardProbe = RoomKeyboardTransitionProbe(
        recorder:
            widget.interactionRecorder ?? PerformanceTraceRecorder.instance,
        bottomInset: () {
          final view = _roomFlutterView;
          if (view == null) return double.nan;
          return view.viewInsets.bottom / view.devicePixelRatio;
        },
        afterFrame: (callback) {
          WidgetsBinding.instance.addPostFrameCallback((_) => callback());
          WidgetsBinding.instance.scheduleFrame();
        },
      );
      inputFocusNode.addListener(_onComposerFocusChanged);
    }
  }

  String _maintenanceReason(String name) =>
      'room-${identityHashCode(this)}-$name';
  @override
  void didChangeMetrics() {
    MaintenanceActivity.instance.pulse(_maintenanceReason('keyboard'));
    _keyboardProbe?.onMetricsChanged();
  }

  StreamSubscription<SyncStatusUpdate>? _performanceSyncSubscription;
  Timer? _performanceSyncDeadline;
  bool _performanceLocalReady = false;
  bool _performanceRemoteSeen = false;
  bool _performanceFirstFrameSeen = false;
  _ConversationSyncPhase _performanceSyncPhase = _ConversationSyncPhase.unseen;

  void _observePerformanceSyncPhase(SyncStatus status) {
    final trace = widget.performanceTrace;
    if (trace == null ||
        !trace.isRecording ||
        _performanceRemoteSeen ||
        _performanceSyncPhase == _ConversationSyncPhase.invalid) {
      return;
    }
    switch (status) {
      case SyncStatus.waitingForResponse:
        if (_performanceSyncPhase == _ConversationSyncPhase.unseen) {
          trace.mark(PerformanceStage.syncResponseWaitStarted);
          _performanceSyncPhase = _ConversationSyncPhase.waiting;
        } else if (_performanceSyncPhase != _ConversationSyncPhase.waiting) {
          _performanceSyncPhase = _ConversationSyncPhase.invalid;
        }
      case SyncStatus.processing:
        if (_performanceSyncPhase == _ConversationSyncPhase.unseen ||
            _performanceSyncPhase == _ConversationSyncPhase.waiting) {
          trace.mark(PerformanceStage.syncResponseReceived);
          _performanceSyncPhase = _ConversationSyncPhase.processing;
        } else if (_performanceSyncPhase != _ConversationSyncPhase.processing) {
          _performanceSyncPhase = _ConversationSyncPhase.invalid;
        }
      case SyncStatus.cleaningUp:
        if (_performanceSyncPhase == _ConversationSyncPhase.processing) {
          trace.mark(PerformanceStage.syncProcessingDone);
          _performanceSyncPhase = _ConversationSyncPhase.cleaning;
        } else if (_performanceSyncPhase != _ConversationSyncPhase.cleaning) {
          _performanceSyncPhase = _ConversationSyncPhase.invalid;
        }
      case SyncStatus.finished:
        if (_performanceSyncPhase == _ConversationSyncPhase.cleaning) {
          trace.mark(PerformanceStage.syncCleanupDone);
        }
      case SyncStatus.error:
        if (_performanceSyncPhase != _ConversationSyncPhase.unseen) {
          _performanceSyncPhase = _ConversationSyncPhase.invalid;
        }
    }
  }

  void _completeConversationOpenIfReady() {
    final trace = widget.performanceTrace;
    if (trace == null ||
        trace.isFinished ||
        !_performanceLocalReady ||
        !_performanceFirstFrameSeen) {
      return;
    }
    if (_performanceRemoteSeen || widget.remoteSyncStatus == null) {
      trace.finish();
      _performanceSyncDeadline?.cancel();
      unawaited(_performanceSyncSubscription?.cancel());
    }
  }

  void _markLocalTimelineReady() {
    _performanceLocalReady = true;
    widget.onPerformanceContentReady?.call();
    final trace = widget.performanceTrace;
    if (trace == null || trace.isFinished) return;
    trace.mark(PerformanceStage.localTimelineReady);
    trace.mark(PerformanceStage.contentReady);
    if (_performanceRemoteSeen || widget.remoteSyncStatus == null) {
      _completeConversationOpenIfReady();
    } else {
      _performanceSyncDeadline =
          Timer(PerformanceThresholds.remoteSyncObservationWindow, () {
        if (!trace.isFinished) {
          trace.finish(result: PerformanceResult.waitingNetwork);
        }
        unawaited(_performanceSyncSubscription?.cancel());
      });
    }
  }

  bool _paymentEntryBusy = false;

  Future<ChatPaymentIntent?> _preparePayment() async {
    if (!_canDispatch || _paymentEntryBusy) return null;
    _paymentEntryBusy = true;
    try {
      return await prepareChatPayment(context, api: widget.api,
          recipient: (payload) {
        final id = payload['receiver_id'] ?? payload['recipient_id'];
        if (id != null) {
          for (final contact in contactsByMatrixId.values) {
            if (contact.userId == id || contact.matrixUserId == id) {
              return contact.displayName;
            }
          }
          return id.toString();
        }
        return roomInfo.name;
      });
    } on BusinessApiException catch (error) {
      if (mounted) await _showError(error.message);
      return null;
    } catch (_) {
      if (mounted) await _showError('支付设置暂时无法加载，请稍后重试');
      return null;
    } finally {
      _paymentEntryBusy = false;
    }
  }

  late MatrixRoomInfoSnapshot roomInfo;
  final Completer<void> _disposed = Completer<void>();
  final Set<Future<void>> _pendingMatrixOperations = {};
  List<MatrixRoomMemberSnapshot> get _joinedMembers {
    final members = {
      for (final member in roomInfo.members)
        if (member.isJoined) member.id: member,
    };
    return [
      for (final id in reconcileMemberOrder(
        roomInfo.preference.memberOrderIds,
        members.keys,
      ))
        members[id]!,
    ];
  }

  MatrixRoomMemberSnapshot _member(String id) => roomInfo.members.firstWhere(
        (member) => member.id == id,
        orElse: () => MatrixRoomMemberSnapshot(
          id: id,
          displayName: localPart(id),
          avatarUri: null,
          isJoined: false,
        ),
      );
  Future<void> _trackMatrixOperation(Future<void> operation) async {
    _pendingMatrixOperations.add(operation);
    try {
      await operation;
    } finally {
      _pendingMatrixOperations.remove(operation);
    }
  }

  Future<void> _trackAction(FutureOr<void> Function() action) =>
      _trackMatrixOperation(Future<void>.sync(action));
  Future<void> _drainMatrixOperations() async {
    await _disposed.future;
    await _outgoingMediaQueue;
    while (_pendingMatrixOperations.isNotEmpty) {
      await Future.wait(_pendingMatrixOperations.toList(growable: false));
    }
  }

  late final _draftKey = RoomDraftStore.key(
    '${roomInfo.homeserver}',
    roomInfo.currentUserId ?? '',
    roomInfo.id,
  );
  int _draftRevision = 0;

  void _saveDraft() {
    _draftRevision++;
    RoomDraftStore.shared
        .save(_draftKey, RoomDraft(input.text, tokens: mentionComposer.tokens));
    // BUG-20：同步登记列表草稿预览（空文本即清除）。
    RoomDraftStore.shared.recordDraftPreview(roomInfo.id, input.text);
  }

  Future<void> _restoreDraft() async {
    // 草稿恢复绝不阻断会话进入：损坏/异常时丢弃草稿（输入框为空），
    // 页面照常打开。此前 emoji 草稿场景出现过进入失败的报告。
    try {
      final draft = await RoomDraftStore.shared.read(_draftKey);
      if (!mounted || _draftRevision != 0 || draft == null) return;
      mentionComposer.tokens
        ..clear()
        ..addAll(draft.tokens);
      _setComposerText(draft.text, draft.text.length);
    } catch (error) {
      if (!mounted) return;
      // 丢弃无法恢复的草稿，避免同一条坏数据反复阻断进入。
      try {
        await RoomDraftStore.shared.flush(_draftKey);
      } catch (_) {}
      RoomDraftStore.shared.save(_draftKey, const RoomDraft(''));
      unawaited(RoomDraftStore.shared.flush(_draftKey));
    }
  }

  bool _refreshRelationshipOnResume = false;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) _refreshRelationshipOnResume = true;
    if (state != AppLifecycleState.resumed) {
      _keyboardProbe?.pause();
      _readReceiptDebounce?.cancel();
      unawaited(RoomDraftStore.shared.flush(_draftKey));
    } else {
      _keyboardProbe?.resume();
      _syncReadReceiptWhileViewing();
      if (_readReceiptDirty) _scheduleReadReceipt(Duration.zero);
      final cache = _identityCache;
      final directId = _directInteractionPeerId;
      // Admin policy changes have no local friend-request callback. Refresh
      // both positive and negative cached decisions after a background stay.
      final refreshRelationship = _refreshRelationshipOnResume;
      _refreshRelationshipOnResume = false;
      if (refreshRelationship &&
          directId != null &&
          _roomOwnerActive() &&
          _canDispatch &&
          !blockedContacts.isMatrixIdBlocked(directId) &&
          (cache.contactsByMatrixId.containsKey(directId) ||
              _isDefinitiveNotFriend(cache, directId))) {
        unawaited(cache.refreshContactsQuietly(minInterval: Duration.zero));
      }
      if (directId != null &&
          !cache.contactsByMatrixId.containsKey(directId) &&
          !blockedContacts.isMatrixIdBlocked(directId) &&
          !_isDefinitiveNotFriend(cache, directId)) {
        // A background directory refresh or authoritative confirm may have
        // failed while hidden; resume re-arms the attempt immediately.
        _identityRetryTimer?.cancel();
        _identityRetryTimer = null;
        _startLiveRoomWork();
      }
      if (_performanceLocalReady) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && ModalRoute.of(context)?.isCurrent == true) {
            widget.onPerformanceContentReady?.call();
          }
        });
      }
    }
  }

  bool _disposing = false;
  // 输入框控制器：表情目录内 emoji 以彩色/动态字形渲染（与气泡一致），
  // 修复老系统字体缺字导致的空白/方框；光标、选区、IME 行为不变。
  final input = EmojiEditingController();
  final inputFocusNode = FocusNode();
  final messageScrollController = ScrollController();
  late final latestMessageAnchor = LatestMessageAnchor(messageScrollController);
  final messageListScrolling = ValueNotifier<bool>(false);
  final _stableMessageKeys = <String, GlobalKey>{};
  // 文本消息渲染对象的 key：长按选择（规格 #5）用它定位选区/手柄。
  final _messageTextKeys = <String, GlobalKey>{};
  late final roomImagePreviewCache = RoomImagePreviewCache.forRoomSession(
      accountId: '${roomInfo.homeserver}|${roomInfo.currentUserId}',
      memoryNamespace: roomInfo.currentUserId ?? '',
      roomId: roomInfo.id);
  bool _locatingMessage = false;
  bool _userTimelineDragActive = false;
  bool? _pendingEarlierWindow;
  double? _lastTimelineScrollOffset;
  int _timelineScrollGeneration = 0;
  ScrollPosition? _observedTimelineScrollPosition;
  VoicePlaybackController? _voicePlayback;
  VoicePlaybackController get voicePlayback =>
      _voicePlayback ??= VoicePlaybackController(
        canPlay: () => _canPlayVoice,
        // 语音附件经本地缓存：首次解密下载，重播直接读缓存（无重复网络）。
        loadAttachment: (eventId) => controller!.loadAttachment(eventId),
        // BUG-40（D7 默认开）：同会话连播——上一条自然播完后自动播下一条未读语音。
        autoPlayNextVoiceEnabled: () => voiceAutoPlayPreferences.autoPlayNext,
        nextAutoPlayVoice: _nextUnreadVoiceAfter,
      );

  /// BUG-40：同会话内 [eventId] 之后最近的一条**未播过**的非本人语音。
  Future<RoomMessageViewModel?> _nextUnreadVoiceAfter(String eventId) async {
    final timeline = controller;
    if (timeline == null) return null;
    final current = timeline.findMessage(eventId);
    if (current == null) return null;
    final playback = voicePlayback;
    final generation = playback.playbackGeneration;
    bool active() =>
        mounted &&
        !_disposing &&
        identical(controller, timeline) &&
        identical(_voicePlayback, playback) &&
        playback.playbackGeneration == generation &&
        voiceAutoPlayPreferences.autoPlayNext &&
        _canPlayVoice;
    RoomMessageViewModel? best;
    void consider(RoomMessageViewModel message) {
      if (message.isOwn || message.kind != RoomMessageKind.voice) return;
      if (playback.isPlayed(message.id)) return;
      if (!message.timestamp.isAfter(current.timestamp)) return;
      if (best == null || message.timestamp.isBefore(best!.timestamp)) {
        best = message;
      }
    }

    if (timeline.supportsPagedHistory) {
      return nextUnreadVoiceFromHistory(
          source: timeline,
          completed: current,
          isActive: active,
          isPlayed: playback.isPlayed);
    } else {
      for (final message in timeline.allMessages) {
        consider(message);
      }
    }
    return best;
  }

  final messageKeys = <String, GlobalKey>{};
  final recalledDrafts = <String, String>{};
  final selection = MessageSelectionController();
  // 会话级图片内存缓存：滚动往复时同步命中，杜绝重复解密与布局抖动。
  late final imageMemoryCache = MediaMemoryCache(
      budget: sharedMediaMemoryBudget,
      accountNamespace: roomInfo.currentUserId ?? '');

  // 缩略图独立缓存（键前缀 thumb:）：消息气泡优先渲染发送端压缩演绎版，
  // 与原图、视频和房间预览共享编码字节预算。
  late final thumbnailMemoryCache = MediaMemoryCache(
      budget: sharedMediaMemoryBudget,
      accountNamespace: roomInfo.currentUserId ?? '');

  final _posterDisk = VideoPosterDiskStore();
  final Map<String, String> _posterKeys = {};

  /// Each room owns its encrypted temporary files and in-flight work; only
  /// completed small posters survive a same-account room reentry in memory.
  late final VideoPosterSessionCache videoPosterCache =
      VideoPosterSessionCache.forRoomSession(
    diskRead: _posterDisk.read,
    diskWrite: _posterDisk.write,
    diskDelete: _posterDisk.delete,
    diskListKeys: _posterDisk.keys,
  );

  /// 视频封面脱敏诊断（只记加盐哈希 ID + 来源 + 耗时/字节数）。
  late final videoPosterDiagnostics = VideoPosterDiagnostics(
    salt: roomInfo.currentUserId ?? '',
  );

  /// Phase 1 视频封面流水线：**没有任何视频下载入口**。
  late final VideoPosterPipeline videoPosterPipeline = VideoPosterPipeline(
    accountId: roomInfo.currentUserId ?? '',
    roomId: roomInfo.id,
    memory: videoPosterCache,
    loadServerPoster: _loadServerVideoPoster,
    readCachedPoster: _readCachedVideoPoster,
    writeCachedPoster: _writeCachedVideoPoster,
    findLocalVideoFile: _findLocalVideoFile,
    diagnostics: videoPosterDiagnostics,
  );

  /// 封面仍缺失的视频消息（播放完成后尝试补生成，避免无意义刷新）。
  final Set<String> _posterMissing = <String>{};

  /// 封面补生成信号（`message.id` → revision），驱动卡片重新解析。
  final Map<String, int> _posterRevisions = <String, int>{};

  /// R4：未读 @ 跟踪器（账号隔离；会话实例生命周期）。
  UnreadMentionTracker? unreadMentions;
  Timer? _mentionVisibilityTimer;
  final _mentionVisibleSince = <String, DateTime>{};
  final _timelineViewportKey = GlobalKey();

  final _mentionRevision = ValueNotifier<int>(0);
  void _mentionStateChanged() {
    if (mounted) _mentionRevision.value++;
  }

  final Set<String> _visibleReadIds = {};
  final Set<String> _queuedMediaPreviews = {};
  Timer? _mediaPreviewPaintTimer;

  void _scheduleMediaPreviewPaint() {
    _mediaPreviewPaintTimer ??= Timer(const Duration(milliseconds: 16), () {
      _mediaPreviewPaintTimer = null;
      if (mounted && !_disposing) {
        _rowCache.removeWhere((_, entry) =>
            entry.$1.kind == RoomMessageKind.image ||
            entry.$1.kind == RoomMessageKind.video);
        _timelineRevision.value++;
      }
    });
  }

  // Test seam for the toast/pending-paint race; no production caller.
  void debugScheduleMediaPreviewPaint() => _scheduleMediaPreviewPaint();
  bool get debugMediaPreviewPaintScheduled =>
      _mediaPreviewPaintTimer?.isActive ?? false;

  void debugWarmVisibleMediaPreviews() {
    _queuedMediaPreviews.clear();
    _warmVisibleMediaPreviews();
  }

  /// Only the built rows intersecting the viewport and existing poster warm
  /// margin are eligible. These probes read local caches first; flash media
  /// never enters either ordinary preview path.
  void _warmVisibleMediaPreviews() {
    if (!mounted ||
        !context.mounted ||
        _disposing ||
        widget.roomLease.canceled ||
        (WidgetsBinding.instance.lifecycleState != null &&
            WidgetsBinding.instance.lifecycleState !=
                AppLifecycleState.resumed) ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    final viewport = _timelineViewportKey.currentContext?.findRenderObject();
    if (viewport is! RenderBox || !viewport.hasSize) return;
    final bounds = viewport.localToGlobal(Offset.zero) & viewport.size;
    final warmBounds = Rect.fromLTRB(
        bounds.left,
        bounds.top - kVideoPosterWarmExtent,
        bounds.right,
        bounds.bottom + kVideoPosterWarmExtent);
    var scheduled = 0;
    for (final entry in messageKeys.entries) {
      if (scheduled >= 8) break;
      final message = controller?.findMessage(entry.key);
      if (message == null ||
          _mediaPolicyFor(message).requiresDedicatedSecureViewer ||
          (message.kind != RoomMessageKind.image &&
              message.kind != RoomMessageKind.video)) {
        continue;
      }
      if (message.kind == RoomMessageKind.image &&
          (!_isAnimatedImage(message) &&
              _mediaHashes(message.id)?.thumbnailSha256 == null)) {
        continue;
      }
      final key = '${message.kind}:${message.stableId}';
      if (_queuedMediaPreviews.contains(key)) continue;
      final rowContext = entry.value.currentContext;
      if (rowContext == null || !rowContext.mounted) continue;
      final RenderObject? rendered;
      try {
        rendered = rowContext.findRenderObject();
      } catch (_) {
        continue;
      }
      if (rendered is! RenderBox || !rendered.hasSize) continue;
      final rowBounds = rendered.localToGlobal(Offset.zero) & rendered.size;
      if (!rowBounds.overlaps(warmBounds)) continue;
      if (!_queuedMediaPreviews.add(key)) continue;
      while (_queuedMediaPreviews.length > 256) {
        _queuedMediaPreviews.remove(_queuedMediaPreviews.first);
      }
      scheduled++;
      if (message.kind == RoomMessageKind.image) {
        if (_cachedImagePreview(message) != null) continue;
        unawaited(prewarmDeclaredImagePreview(
          // Animated messages probe only our derived static-frame namespace.
          hasDeclaredThumbnail: true,
          animated: false,
          readCached: (maxBytes) =>
              _readCachedImagePreview(message, maxBytes: maxBytes),
        ).then((bytes) {
          if (bytes != null) _scheduleMediaPreviewPaint();
        }, onError: (Object _) {}));
      } else {
        if (_peekVideoPoster(message.id) != null) continue;
        unawaited(_loadVideoPoster(message.id).then((bytes) {
          if (bytes != null) _scheduleMediaPreviewPaint();
        }, onError: (Object _) {}));
      }
    }
  }

  // E1：搜索索引增量调度与突发去抖。
  RoomSearchIndexPump? _searchIndexPump;
  final Set<String> _acknowledgedVisibleIds = {};
  bool _immediateVisibleReceipt = false;

  Rect? _messageBodyBounds(RenderObject? rendered) {
    // The anchor key measures the whole padded row. Read/mention visibility
    // continues to measure only its message body, as before that key moved.
    final body = rendered is RenderPadding ? rendered.child : rendered;
    if (body is! RenderBox || !body.hasSize) return null;
    return body.localToGlobal(Offset.zero) & body.size;
  }

  void _observeVisibleReadReceipts() {
    // E1：滑动加载历史时元素会经历 deactivated 窗口，此时任何
    // findRenderObject/ModalRoute.of 都会抛断言（debug 红框）。整体跳过。
    if (!mounted || !context.mounted) return;
    if (!_canSyncReadReceipt ||
        _logicalTimeline is! RoomVisibleReadCapability ||
        ModalRoute.of(context)?.isCurrent != true ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.paused) {
      return;
    }
    final viewport = _timelineViewportKey.currentContext?.findRenderObject();
    if (viewport is! RenderBox || !viewport.hasSize) return;
    final bounds = viewport.localToGlobal(Offset.zero) & viewport.size;
    var changed = false;
    for (final entry in messageKeys.entries) {
      final ctx = entry.value.currentContext;
      if (ctx == null || !ctx.mounted) continue;
      final RenderObject? ro;
      try {
        ro = ctx.findRenderObject();
      } catch (_) {
        continue; // 元素正处于 deactivate/activate 过渡，跳过本轮。
      }
      final rect = _messageBodyBounds(ro);
      if (rect == null) continue;
      if (!_acknowledgedVisibleIds.contains(entry.key) &&
          rect.overlaps(bounds) &&
          !rect.intersect(bounds).isEmpty) {
        changed = _visibleReadIds.add(entry.key) || changed;
      }
    }
    if (changed) {
      _readReceiptDirty = true;
      if (_immediateVisibleReceipt) {
        _immediateVisibleReceipt = false;
        unawaited(_trackMatrixOperation(_sendReadReceipt()));
      } else {
        _scheduleReadReceipt(const Duration(milliseconds: 800));
      }
    }
  }

  void _observeVisibleMentions() {
    if (!mounted || !context.mounted) return;
    _observeVisibleReadReceipts();
    _warmVisibleMediaPreviews();
    final state = unreadMentions;
    if (state == null || !state.hasPending) return;
    if (WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
        ModalRoute.of(context)?.isCurrent != true) {
      _mentionVisibleSince.clear();
      return;
    }
    final viewport = _timelineViewportKey.currentContext?.findRenderObject();
    if (viewport is! RenderBox || !viewport.hasSize) return;
    final bounds = viewport.localToGlobal(Offset.zero) & viewport.size;
    final now = DateTime.now();
    var changed = false;
    for (final id in state.pendingEventIdsNewestFirst()) {
      final rect = _messageBodyBounds(
          messageKeys[id]?.currentContext?.findRenderObject());
      if (rect == null) {
        _mentionVisibleSince.remove(id);
        continue;
      }
      final intersection = rect.intersect(bounds);
      final visible = !intersection.isEmpty &&
          rect.height > 0 &&
          intersection.height >=
              mentionVisibleHeightThreshold(rect.height, bounds.height);
      if (!visible) {
        _mentionVisibleSince.remove(id);
        continue;
      }
      final since = _mentionVisibleSince.putIfAbsent(id, () => now);
      if (now.difference(since) >= const Duration(milliseconds: 500)) {
        changed = state.markViewed(id) || changed;
      }
    }
    if (changed) {
      unawaited(widget.roomLease.saveMentions());
      _mentionRevision.value++;
    }
  }

  Future<void> _ingestMentions() async {
    if (!isGroup || widget.roomLease.canceled) return;
    await widget.roomLease.ingestMentions();
  }

  bool _mentionRestoreActive = false;
  Future<void> _restoreMentionsAfterTimeline() async {
    if (!isGroup ||
        !mounted ||
        _disposing ||
        widget.roomLease.canceled ||
        unreadMentions != null ||
        _mentionRestoreActive) {
      return;
    }
    _mentionRestoreActive = true;
    try {
      final restored = await widget.roomLease.openMentions();
      if (!mounted || _disposing || widget.roomLease.canceled) return;
      unreadMentions = restored;
      RoomMentionStore.shared.addListener(_mentionStateChanged);
      _mentionRevision.value++;
      await _ingestMentions();
      if (!mounted || _disposing || widget.roomLease.canceled) return;
      await widget.roomLease.scanMentions();
    } catch (_) {
      // Optional mention metadata can retry on subsequent room updates.
      // Cached conversation content remains usable if persistence is delayed.
    } finally {
      _mentionRestoreActive = false;
    }
  }

  late final VoiceTranscriber voiceTranscriber =
      widget.voiceTranscriber ?? SpeechToTextVoiceTranscriber();
  // 语音模式：按住说话录音状态机 + 60 秒上限自动发送。
  final voiceRecording = VoiceRecordingController();
  MediaMessageService? voiceService;
  Timer? _voiceMaxTimer;
  Timer? _voiceTicker;
  DateTime? _voiceStartedAt;
  Duration _voiceElapsed = Duration.zero;
  RoomTimelineController? controller;
  int _loadGeneration = 0;

  LocalHiddenEvents? hiddenEvents;
  final Set<String> _openNotificationRooms = {};
  String? _notificationAccount;
  final mentionDraft = MentionDraft();

  /// 规格#3：统一提及模型（范围式 token 替换，修复双 @）。
  /// mentionDraft 仅保留给既有测试路径兼容，发送侧以本模型为准。
  final mentionComposer = MentionComposerModel();
  String _lastComposerText = '';
  final menuLinks = <String, LayerLink>{};
  final menuAnchorKeys = <String, GlobalKey>{};
  OverlayEntry? actionMenuEntry;
  RoomMessageViewModel? replyingTo;
  String? _selectedReplyExcerpt;
  MatrixEmojiVault? emojiVault;
  List<CustomEmojiItem> customEmojiItems = const [];
  MessageReminderService? reminderService;
  String nudgeSuffix = '';
  Map<String, ContactDetails> contactsByMatrixId = const {};
  ProfileData? ownProfile;
  late ProfileRepository _identityCache =
      widget.initialIdentityCache ?? ProfileRepository(widget.api);

  /// Offline First：本房间的持久化出站队列（可注入；组合根写入 shared）。
  PersistentOutboxManager? _readyOutbox;
  bool _queueOpenFailed = false;
  static const _queueOpenError = '本机发送队列无法读取，请重启应用重试';
  bool get _queueReady => widget.pendingOutbox == null || _readyOutbox != null;
  bool get _textQueueReady =>
      _roomOwnerActive() &&
      _outbox != null &&
      !_outbox!.isDisposed &&
      _outbox!.accountId == roomInfo.currentUserId;
  bool Function() _roomOwnerActive = () => false;
  bool _persistingText = false;
  (String, String)? _retryTextWrite;
  final _earlyTextRows = <String, OutboxMessage>{};
  final _earlyPhotos = <String, RoomMessageViewModel>{};
  final _earlyPhotoTasks = <String, MediaOutboxTask>{};
  bool get _canQueueContent =>
      _roomOwnerActive() &&
      !widget.readOnly &&
      !roomInfo.directIdentityConflict &&
      !blockedContacts.isMatrixIdBlocked(_directInteractionPeerId) &&
      widget.roomLease.canQueueLocalText &&
      InteractionPermission.resolve(
        isFriend: _peerIsFriend(),
        isBlocked: blockedContacts.isBlocked(_peerUserId()),
      ).canSendMessage();
  bool get _canTapSend =>
      !_persistingText && (_textQueueReady || !_queueReady) && _canQueueContent;
  PersistentOutboxManager? get _outbox =>
      _readyOutbox ??
      (widget.pendingOutbox != null
          ? null
          : widget.outbox ?? PersistentOutboxManager.shared);

  /// 本房间的发送日志（房间号 + 接收方在这里绑定一次）。
  late OutboxJournal? _outboxJournal = _buildOutboxJournal();

  /// 注册到发送句柄注册表，供调度器在网络恢复时把持久化行交回本会话发送。
  RoomOutboxSender? _outboxSender;
  PersistentOutboxManager? _observedOutbox;

  MediaOutboxTimeline? _mediaTimeline;

  void _bindMediaTimeline() {
    final service = MediaOutboxRecoveryService.shared;
    if (identical(_mediaTimeline?.service, service) &&
        identical(_mediaTimeline?.controller, controller) &&
        _mediaTimeline != null) {
      return;
    }
    _mediaTimeline?.dispose();
    _mediaTimeline = null;
    controller?.clearMediaProjection();
    if (service == null ||
        !service.active ||
        controller == null ||
        service.store.owner.accountId != roomInfo.currentUserId) {
      return;
    }
    final lease = widget.roomLease;
    _mediaTimeline = MediaOutboxTimeline(
        service: service,
        roomId: roomInfo.id,
        controller: controller!,
        isCurrent: () =>
            mounted &&
            !_disposing &&
            !lease.canceled &&
            identical(widget.roomLease, lease) &&
            identical(MediaOutboxRecoveryService.shared, service))
      ..addListener(_mediaTimelineChanged);
    // These may already be acknowledged and therefore absent from pending().
    // Seed the first reload so it also reconciles their terminal state by ID.
    if (_earlyPhotoTasks.isNotEmpty) {
      _mediaTimeline!.tasks = {
        for (final task in _earlyPhotoTasks.values)
          if (task.ownerScope == service.store.owner.scope &&
              task.roomId == roomInfo.id)
            task.txid: task,
      };
      _earlyPhotoTasks.clear();
    }
  }

  void _mediaTimelineChanged() {
    if (!_roomOwnerActive() || _mediaTimeline?.current != true) return;
    _timelineRevision.value++;
    if (_mediaTimeline?.error != null) {
      _showMediaMessage('附件记录暂不可读取，请稍后重试');
    }
  }

  void _outboxChanged() {
    if (!mounted || _disposing || widget.roomLease.canceled) return;
    // Capture ACK evidence synchronously, before a slow read or another room's
    // backlog can evict the manager's bounded evidence. Sent is monotonic.
    final manager = _outbox;
    var acknowledged = false;
    for (final entry in _earlyTextRows.entries.toList()) {
      if (entry.value.status != OutboxStatus.sent &&
          manager?.wasAcknowledged(entry.value.localId) == true) {
        _earlyTextRows[entry.key] =
            entry.value.copyWith(status: OutboxStatus.sent);
        acknowledged = true;
      }
    }
    if (acknowledged) _timelineRevision.value++;
    unawaited(controller?.reconcileOutboxStatuses().catchError((Object _) {}));
    unawaited(_refreshEarlyTextRows());
  }

  Future<void> _refreshEarlyTextRows() async {
    final manager = _outbox;
    if (manager == null || !_roomOwnerActive()) return;
    for (final tx in _earlyTextRows.keys.toList()) {
      final row = await manager.byTxid(tx);
      if (!_roomOwnerActive() || !identical(_outbox, manager)) return;
      final previous = _earlyTextRows[tx];
      if (previous != null) {
        _earlyTextRows[tx] = previous.status == OutboxStatus.sent ||
                manager.wasAcknowledged(previous.localId)
            ? previous.copyWith(status: OutboxStatus.sent)
            : row ?? previous;
      }
    }
    if (_earlyTextRows.isNotEmpty) _timelineRevision.value++;
  }

  // Queue readiness belongs to the account/lease, not to a history load attempt.
  void _bindLocalTextOutbox() {
    final lease = widget.roomLease;
    final owner = lease.owner;
    final identity = owner.sendPreparationIdentity;
    final account = roomInfo.currentUserId;
    final api = widget.api;
    final epoch = api.sessionEpoch;
    _roomOwnerActive = () =>
        mounted &&
        !_disposing &&
        identical(widget.roomLease, lease) &&
        lease.isCurrentLocalOwner &&
        owner.sendPreparationIdentity == identity &&
        account != null &&
        owner.userId == account &&
        identical(widget.api, api) &&
        api.sessionEpoch == epoch;
    void attach(PersistentOutboxManager? manager) {
      if (!_roomOwnerActive() ||
          manager == null ||
          manager.isDisposed ||
          manager.accountId != account) {
        return;
      }
      _readyOutbox = manager;
      _outboxJournal = _buildOutboxJournal();
      controller?.attachOutboxJournal(_outboxJournal!);
      _observedOutbox?.removeListener(_outboxChanged);
      _observedOutbox = manager;
      manager.addListener(_outboxChanged);
      setState(() {});
    }

    void reportOpenFailure() {
      if (!_roomOwnerActive()) return;
      _queueOpenFailed = true;
      _showMediaMessage(_queueOpenError);
    }

    final pending = widget.pendingOutbox;
    if (pending == null) {
      attach(_outbox);
    } else {
      unawaited(pending.then((manager) {
        if (manager == null ||
            !identical(manager, PersistentOutboxManager.shared) ||
            manager.isDisposed ||
            manager.accountId != account) {
          reportOpenFailure();
          return;
        }
        attach(manager);
      }).catchError((Object _) {
        reportOpenFailure();
      }));
    }
  }

  OutboxJournal? _buildOutboxJournal() {
    final outbox = _outbox;
    if (outbox == null) return null;
    if (_outboxReceiverId == roomInfo.id) {
      return outbox.journalFor(
          roomId: roomInfo.id, receiverId: _outboxReceiverId);
    }
    return RoomOutboxJournal(
        manager: outbox,
        roomId: null,
        receiverId: _outboxReceiverId,
        beforeClaim: (localId) async {
          var row = await outbox.store.byLocalId(localId);
          if (row == null || !mounted || _disposing) return false;
          if (row.roomId == null) {
            final contact =
                _identityCache.contactsByMatrixId[_outboxReceiverId] ??
                    widget.initialContact;
            final resolver = widget.resolveDirectSendTarget;
            if (resolver == null && contact == null) {
              throw StateError('当前不可发送消息');
            }
            final String canonical;
            try {
              canonical = await traceChatOperation(
                  stage: ChatDiagnosticStage.sendAdmission,
                  operation: () async => resolver != null
                      ? await resolver(_outboxReceiverId)
                      : await widget.api
                              .canonicalDirectRoomId(contact!.userId) ??
                          await widget.api.registerDirectConversation(
                              contact.userId, roomInfo.id));
            } on DirectRoomPendingException {
              await outbox.updateStatus(localId, OutboxStatus.waitingNetwork,
                  lastError: 'conversation_recovery_pending');
              widget.requestOutboxDrain?.call();
              return false;
            }
            if (!mounted || _disposing || widget.roomLease.canceled) {
              return false;
            }
            await outbox.bindRoomForReceiver(_outboxReceiverId, canonical,
                localIds: [localId]);
            row = await outbox.store.byLocalId(localId);
            if (canonical != roomInfo.id) {
              widget.onDirectTargetChanged?.call(canonical);
            }
          }
          if (row?.roomId != roomInfo.id) {
            widget.requestOutboxDrain?.call();
            return false;
          }
          return true;
        });
  }

  Future<bool> _prepareNewDirectOperation() async {
    if (roomInfo.directIdentityConflict) return false;
    if (isGroup || widget.resolveDirectSendTarget == null) return true;
    try {
      final target = await traceChatOperation(
          stage: ChatDiagnosticStage.sendAdmission,
          operation: () => widget.resolveDirectSendTarget!(_outboxReceiverId));
      if (!mounted || _disposing || widget.roomLease.canceled) return false;
      if (target == roomInfo.id) return true;
      widget.onDirectTargetChanged?.call(target);
      _showMediaMessage('连接已恢复，请重试刚才的操作');
    } catch (_) {
      if (mounted && !_disposing) _showMediaMessage('会话暂时无法发送，请稍后重试');
    }
    return false;
  }

  /// 接收方：单聊取对端 Matrix 用户 ID（房间信息 → 身份缓存 → 入口联系人），
  /// 群聊取房间 ID。入口联系人兜底保证 pending conversation 绑定过的行一定
  /// 能被本房间认领。
  String get _outboxReceiverId => roomInfo.directIdentityConflict
      ? roomInfo.id
      : roomInfo.directPeerId ??
          peer?.matrixUserId ??
          widget.initialContact?.matrixUserId ??
          roomInfo.id;
  late SupportIdentityRepository _supportIdentities;

  /// E2：金融卡片缓存提升到会话级（进程共享、会话失效才重建），
  /// 每次进入房间不再清零重拉——气泡状态稳定不闪烁（微信式机制）。
  late final FinanceCardStore _financeCardStore =
      sessionFinanceCardStore(() => BusinessFinanceCardGateway(widget.api));
  ContactDetails? peer;

  // Camera capture and automatic video preparation state.
  bool _capturingVideo = false;

  /// 视频发送阶段（转码→加密→上传→发送事件；转码有真实进度，
  /// 其余阶段按 SDK 上传伪事件状态显示）。
  ComposerPanel composerPanel = ComposerPanel.none;
  String? errorMessage;
  String? mediaMessage;
  Timer? mediaMessageTimer;
  OverlayEntry? _nudgeToast;
  Timer? _nudgeToastTimer;
  FlashPhotoViewedStore? _flashViewed;
  bool mediaMessageVisible = false;

  /// 「拍摄」自动发送时的暂存缩略图（200px），随发送横幅一并展示。
  late int joinedMemberCount;
  late final announcementService = widget.roomLease.openAnnouncementService();
  String? highlightedMessageId;

  /// “回到引用位置”弹窗目标：引用发起消息的事件 ID。
  /// 点击引用跳转成功后置位；点击弹窗返回发起消息并清空。
  String? quoteReturnMessageId;

  bool get isGroup => !roomInfo.isDirect;

  @override
  void initState() {
    super.initState();
    roomInfo = widget.roomLease.roomInfo;
    widget.dispatchReady?.addListener(_dispatchReadinessChanged);
    MediaOutboxRecoveryService.current.addListener(_bindMediaTimeline);
    MaintenanceActivity.instance.install();
    MaintenanceActivity.instance.pulse(_maintenanceReason('entry'));
    voiceRecording.addListener(_onMaintenanceRecordingChanged);
    _performanceRemoteSeen = widget.remoteSyncAlreadyReady;
    if (_performanceRemoteSeen) {
      widget.performanceTrace?.mark(PerformanceStage.remoteSyncReady);
      widget.performanceTrace
          ?.setNetwork(matrixConnection: PerformanceMatrixState.connected);
    }
    if (!_performanceRemoteSeen) {
      _performanceSyncSubscription = widget.remoteSyncStatus?.listen((update) {
        // Synthetic history/local echo room work publishes progress on this
        // same stream. It does not establish a received /sync response.
        if (update.status == SyncStatus.processing && update.progress != null) {
          return;
        }
        _observePerformanceSyncPhase(update.status);
        if (update.status == SyncStatus.finished) {
          _performanceRemoteSeen = true;
          widget.performanceTrace?.mark(PerformanceStage.remoteSyncReady);
          widget.performanceTrace
              ?.setNetwork(matrixConnection: PerformanceMatrixState.connected);
          _completeConversationOpenIfReady();
        } else if (update.status == SyncStatus.error) {
          widget.performanceTrace?.setNetwork(
              matrixConnection: PerformanceMatrixState.disconnected);
        }
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _performanceFirstFrameSeen = true;
        widget.performanceTrace?.mark(PerformanceStage.firstFrameRendered);
        widget.roomRouteProbe?.onRoomFirstFrame();
        _completeConversationOpenIfReady();
      }
    });
    MessageTextSelectionSession.dismissActive();
    callAudioActivity.addListener(_handleCallAudioActivity);
    _handleCallAudioActivity();
    widget.roomLease.bindOwnerDrain(_drainMatrixOperations);
    widget.navigationRequests?.addListener(_onNavigationRequest);
    _supportIdentities = widget.api.supportIdentities;
    peer = widget.initialContact;
    joinedMemberCount = _joinedMembers.length;
    ownProfile = _identityCache.profile;
    contactsByMatrixId = _identityCache.contactsByMatrixId;
    _identityCache.addListener(_identityChanged);
    final pendingIdentity = widget.pendingIdentityCache;
    if (pendingIdentity != null) {
      final owner = widget.roomLease.owner.sendPreparationIdentity;
      final epoch = widget.api.sessionEpoch;
      unawaited(pendingIdentity.then((cache) {
        if (!mounted ||
            _disposing ||
            widget.roomLease.canceled ||
            widget.roomLease.owner.sendPreparationIdentity != owner ||
            widget.api.sessionEpoch != epoch ||
            identical(cache, _identityCache)) {
          return;
        }
        _identityCache.removeListener(_identityChanged);
        _identityCache = cache;
        cache.addListener(_identityChanged);
        _identityChanged();
        _startLiveRoomWork();
      }).catchError((Object _) {}));
    }
    input.addListener(_handleComposerChanged);
    WidgetsBinding.instance.addObserver(this);
    unawaited(_restoreDraft());
    // 上滑接近顶部时自动加载更早的历史消息（顶部有加载/结束提示）。
    messageScrollController.addListener(_onMessageScroll);
    // 未读状态机（BUG 5）：本房间进入"查看中"，收到新消息不计未读。
    _notificationAccount = roomInfo.currentUserId;
    _syncOpenNotificationRooms();
    unawaited(
        FlashPhotoViewedStore.load('matrix:${roomInfo.currentUserId ?? ''}')
            .then((store) {
      if (!mounted) return;
      setState(() => _flashViewed = store);
    }));
    _bindLocalTextOutbox();
    _startLiveRoomWork();
    unawaited(_trackMatrixOperation(_load()));
  }

  @override
  void didUpdateWidget(covariant RoomPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.dispatchReady, widget.dispatchReady)) {
      oldWidget.dispatchReady?.removeListener(_dispatchReadinessChanged);
      widget.dispatchReady?.addListener(_dispatchReadinessChanged);
      _dispatchReadinessChanged();
    }
    if (!identical(oldWidget.api, widget.api)) {
      _supportIdentities = widget.api.supportIdentities;
      if (_canDispatch && !isGroup && roomInfo.directPeerId != null) {
        unawaited(_supportIdentities.warm([roomInfo.directPeerId]));
      }
    }
  }

  /// WeChat opens the 「选择提醒的人」 panel when a group message ends with a
  /// freshly typed "@" and closes it again as soon as the text moves on.
  void _handleComposerChanged() {
    // R3 修复：程序化更新（_insertMention/appendMentionDraft）期间跳过——
    // 它们已同步模型与 _lastComposerText，此处再差分会把同次编辑应用两次。
    if (_programmaticComposerEdit) return;
    // 规格#3：差分同步 + 新 @ 触发记录。
    final next = input.text;
    if (next != _lastComposerText) {
      final (start, removed, inserted) = MentionComposerModel.diffEdit(
        _lastComposerText,
        next,
      );
      mentionComposer.text = next;
      mentionComposer.applyEdit(
        start: start,
        removed: removed,
        inserted: inserted,
      );
      final cursor = input.selection.baseOffset;
      if (inserted > 0 && cursor > 0 && cursor <= next.length) {
        final insertedEnd = start + inserted;
        if (insertedEnd == cursor &&
            next.codeUnitAt(cursor - 1) == 0x40 /* @ */) {
          mentionComposer.triggerAt(cursor - 1);
        }
      }
      _lastComposerText = next;
      _saveDraft();
    }
    // 光标范围检查移到文本差分**之外**：仅移动光标（文本不变）时
    // 监听器仍触发（selection 通知），面板应正确关闭（R6 三审修复）。
    {
      final cursor = input.selection.baseOffset;
      final trigger = mentionComposer.pendingTriggerStart;
      if (trigger != null && cursor >= 0) {
        final inQueryRange = cursor > trigger && cursor <= next.length;
        if (!inQueryRange) {
          mentionComposer.pendingTriggerStart = null;
        }
      }
    }
    final shouldShow = isGroup && mentionComposer.pendingTriggerStart != null;
    if (mounted && shouldShow != (composerPanel == ComposerPanel.mention)) {
      setState(() {
        composerPanel = shouldShow ? ComposerPanel.mention : ComposerPanel.none;
      });
    }
  }

  /// R3 修复：程序化更新输入框期间置 true，监听器跳过差分。
  bool _programmaticComposerEdit = false;

  /// 程序化更新输入框（面板选中/长按头像）：同步模型、token、
  /// _lastComposerText 与 TextEditingController，不经过监听器差分。
  void _setComposerText(String text, int caret) {
    _programmaticComposerEdit = true;
    try {
      input
        ..text = text
        ..selection = TextSelection.collapsed(offset: caret);
      _lastComposerText = text;
      mentionComposer.text = text;
    } finally {
      _programmaticComposerEdit = false;
    }
    _saveDraft();
  }

  List<MentionOption> _mentionMembers() {
    final selfId = roomInfo.currentUserId;
    final options = <MentionOption>[];
    for (final member in _joinedMembers) {
      if (member.id == selfId) continue;
      final identity = _identityCache.resolveIdentity(
          matrixUserId: member.id, displayName: member.displayName);
      final nickname = identity.publicDisplayName;
      final remark = contactsByMatrixId[member.id]?.remark?.trim() ?? '';
      options.add(MentionOption(
        id: member.id,
        primaryName: identity.displayName,
        nickname: nickname,
        hasRemark: remark.isNotEmpty,
      ));
    }
    return options;
  }

  /// 「@所有人」 is pinned for the group owner and administrators only,
  /// mirroring the group-info role resolution (custom account data first,
  /// then the room creation event).
  bool get _canMentionAll {
    if (!isGroup) return false;
    final myId = roomInfo.currentUserId;
    if (myId == null) return false;
    return roomInfo.canMentionAll;
  }

  void _insertMention(MentionOption option) {
    // 规格#3：替换触发范围为一个 token（不再追加双 @）。
    final cursor = input.selection.baseOffset;
    final caret = option.isAll
        ? mentionComposer.replaceTrigger(
            displayName: option.publicName,
            userId: '@all',
            cursor: cursor < 0 ? null : cursor,
            mentionAllUserIds: [
              for (final member in _joinedMembers)
                if (member.id != roomInfo.currentUserId) member.id,
            ],
          )
        : mentionComposer.replaceTrigger(
            displayName: option.publicName,
            userId: option.id,
            cursor: cursor < 0 ? null : cursor,
          );
    // R3 修复：经统一程序化更新（不走监听器差分，防同次编辑二次应用）。
    _setComposerText(mentionComposer.text, caret);
    setState(() {
      composerPanel = ComposerPanel.none;
    });
  }

  Future<void> _refreshJoinedMemberCount() async {
    if (!isGroup) return;
    try {
      final refreshed = await widget.roomLease.refreshRoomInfo();
      if (!mounted) return;
      roomInfo = refreshed;
      _rowPresentationRevision++;
      final count = _joinedMembers.length;
      if (mounted) setState(() => joinedMemberCount = count);
    } catch (_) {
      // Preserve the synchronized local count if a transient member request
      // fails; the next room sync refreshes the title.
    }
  }

  Future<int> _refreshJoinedMemberCountForRedPacket() async {
    final epoch = widget.api.sessionEpoch;
    final refreshed = await widget.roomLease.refreshRoomInfo();
    if (!mounted ||
        widget.roomLease.canceled ||
        widget.api.sessionEpoch != epoch) {
      throw StateError('群成员状态已失效');
    }
    final count =
        redPacketJoinedMemberCount(refreshed.members, refreshed.currentUserId);
    roomInfo = refreshed;
    _rowPresentationRevision++;
    if (mounted) setState(() => joinedMemberCount = count);
    return count;
  }

  /// 群聊收款人/专属红包成员：实时拉取当前房间已加入成员。
  ///
  /// 只包含本会话成员，绝不含通讯录好友；好友备注与业务身份来自身份缓存，
  /// Matrix 头像与业务头像分别保留，供两种头像解析路径使用。
  Future<List<GroupMemberIdentity>> _liveGroupMemberIdentities() async {
    final epoch = widget.api.sessionEpoch;
    final refreshed = await widget.roomLease.refreshRoomInfo();
    if (!mounted ||
        widget.roomLease.canceled ||
        widget.api.sessionEpoch != epoch) {
      throw StateError('群成员状态已失效');
    }
    roomInfo = refreshed;
    _rowPresentationRevision++;
    final identity = _identityCache;
    return [
      for (final member in refreshed.members)
        if (member.isJoined && member.id != refreshed.currentUserId)
          _groupMemberIdentity(member, identity),
    ];
  }

  GroupMemberIdentity _groupMemberIdentity(
    MatrixRoomMemberSnapshot member,
    ProfileRepository identity,
  ) {
    final contact = identity.contactsByMatrixId[member.id];
    return GroupMemberIdentity(
      matrixUserId: member.id,
      displayName: identity
          .resolveIdentity(
            matrixUserId: member.id,
            displayName: member.displayName,
          )
          .displayName,
      matrixAvatarUri: member.avatarUri,
      businessUserId: contact?.userId,
      businessAvatarUrl: contact?.avatarUrl,
    );
  }

  String get _navigationTitle => isGroup
      ? (joinedMemberCount > 0
          ? groupRoomNavigationTitle(roomInfo.name, joinedMemberCount)
          : (roomInfo.name.trim().isEmpty ? '群聊' : roomInfo.name.trim()))
      : directRoomNavigationTitle(
          peerMatrixUserId: roomInfo.directPeerId,
          contactsByMatrixId: contactsByMatrixId,
          fallbackRoomName: widget.roomName,
        );

  void _identityChanged() {
    if (!mounted) return;
    final mapped = _identityCache.contactsByMatrixId;
    setState(() {
      _rowPresentationRevision++;
      contactsByMatrixId = mapped;
      ownProfile = _identityCache.profile ?? ownProfile;
      final peerId = roomInfo.directPeerId;
      // A repository notification is an updated contact snapshot. Retaining
      // initialContact here would keep deleted-friend actions reachable.
      if (!isGroup && peerId != null) peer = mapped[peerId];
    });
  }

  RoomTimelineCapability? _logicalTimeline;
  bool _preparedEntryConsumed = false;
  bool get _canDispatch =>
      (widget.dispatchReady?.value ?? true) &&
      !widget.roomLease.canceled &&
      !roomInfo.directIdentityConflict;

  bool _liveRoomWorkStarted = false;
  // In-flight dedupe only: one identity attempt runs at a time. After an
  // attempt leaves the peer still missing, a bounded backoff timer owns the
  // next schedule, so repeated _startLiveRoomWork calls never burst the
  // rate-limited authoritative lookup endpoint.
  (ProfileRepository, String?)? _identityLookup;
  Timer? _identityRetryTimer;
  int _identityRetryAttempt = 0;
  ProfileRepository? _definitiveNotFriendCache;
  String? _definitiveNotFriendPeer;

  bool _isDefinitiveNotFriend(ProfileRepository cache, String directId) =>
      identical(_definitiveNotFriendCache, cache) &&
      _definitiveNotFriendPeer == directId;

  // A blocked peer never receives an authoritative verdict, so once its
  // directory refresh has settled without admission, further attempts are
  // pointless churn. Cleared when the peer is unblocked again.
  ProfileRepository? _settledBlockedCache;
  String? _settledBlockedPeer;

  bool _isSettledBlocked(ProfileRepository cache, String directId) =>
      identical(_settledBlockedCache, cache) && _settledBlockedPeer == directId;

  void _startLiveRoomWork() {
    if (!_canDispatch || !_roomOwnerActive()) return;
    final cache = _identityCache;
    final directId = _directInteractionPeerId;
    // A newly auto-added friend can be resolved while local history is still
    // loading. An already loaded peer needs no early business request.
    if (controller != null ||
        directId != null && !cache.contactsByMatrixId.containsKey(directId)) {
      _scheduleIdentityWork(cache, directId);
    }
    if (_liveRoomWorkStarted || controller == null) return;
    _liveRoomWorkStarted = true;
    final supportPeerId = roomInfo.directPeerId ?? peer?.matrixUserId;
    if (!isGroup && supportPeerId != null) {
      unawaited(_supportIdentities.warm([supportPeerId]));
    }
    unawaited(_trackMatrixOperation(_refreshJoinedMemberCount()));
    _syncReadReceiptWhileViewing(immediate: true);
    unawaited(_trackMatrixOperation(_loadEmojiVault()));
    unawaited(_trackMatrixOperation(_loadReminderService()));
  }

  /// Directory refresh → authoritative confirm → bounded retry. The retry
  /// gives up only on a definitive non-friend verdict; transient failures
  /// back off [3s, 10s, 30s, 60s] and then once per minute.
  void _scheduleIdentityWork(ProfileRepository cache, String? directId) {
    if (directId == null || _identityLookup != null) return;
    if (!cache.contactsByMatrixId.containsKey(directId)) {
      if (_isDefinitiveNotFriend(cache, directId)) return;
      if (_isSettledBlocked(cache, directId)) {
        if (blockedContacts.isMatrixIdBlocked(directId)) return;
        // The peer was unblocked: re-admit through the authoritative confirm.
        _settledBlockedCache = null;
        _settledBlockedPeer = null;
      }
      if (_identityRetryTimer != null) return;
    }
    _identityLookup = (cache, directId);
    _identityRetryTimer?.cancel();
    _identityRetryTimer = null;
    unawaited(_loadIdentities(cache, directId));
  }

  void _settleIdentityAttempt(ProfileRepository cache, String? directId) {
    if (!mounted || _disposing) return;
    // A blocked peer never gets a definitive verdict (the authoritative
    // confirm is skipped on purpose), so retries would be pointless churn.
    if (directId != null && blockedContacts.isMatrixIdBlocked(directId)) {
      _settledBlockedCache = cache;
      _settledBlockedPeer = directId;
      return;
    }
    if (directId != null &&
        (cache.contactsByMatrixId.containsKey(directId) ||
            _isDefinitiveNotFriend(cache, directId))) {
      _identityRetryAttempt = 0;
      return;
    }
    if (directId == null) return;
    if (!_canDispatch || !_roomOwnerActive()) return;
    if (!identical(cache, _identityCache) ||
        directId != _directInteractionPeerId) {
      // The interaction peer changed mid-flight; run the pending peer next
      // (it has had no attempt of its own yet).
      _scheduleIdentityWork(_identityCache, _directInteractionPeerId);
      return;
    }
    _identityRetryAttempt++;
    const delays = [3, 10, 30, 60];
    final seconds =
        delays[(_identityRetryAttempt - 1).clamp(0, delays.length - 1)];
    _identityRetryTimer?.cancel();
    _identityRetryTimer = Timer(Duration(seconds: seconds), () {
      _identityRetryTimer = null;
      if (!mounted ||
          _disposing ||
          !_canDispatch ||
          !_roomOwnerActive() ||
          !identical(cache, _identityCache) ||
          directId != _directInteractionPeerId) {
        return;
      }
      _scheduleIdentityWork(cache, directId);
    });
  }

  void _dispatchReadinessChanged() {
    if (!mounted || _disposing) return;
    void applyReadiness() {
      if (!mounted || _disposing) return;
      setState(() {
        if (!_canDispatch) composerPanel = ComposerPanel.none;
      });
      if (!_canDispatch) return;
      _startLiveRoomWork();
      unawaited(controller?.resumePendingDispatch());
      final service = MediaOutboxRecoveryService.shared;
      if (_roomOwnerActive() &&
          service != null &&
          service.active &&
          service.store.owner.accountId == roomInfo.currentUserId) {
        unawaited(service.recover().catchError((Object _) {}));
      }
      widget.requestOutboxDrain?.call();
    }

    // AppHome upgrades during its parent's build while this pushed route is a
    // Navigator sibling. Transport closes synchronously; notifying timeline
    // models and chrome waits until that frame ends.
    if (WidgetsBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback((_) => applyReadiness());
    } else {
      applyReadiness();
    }
  }

  void _onNavigationRequest() {
    final request = widget.navigationRequests?.value;
    final event = request?.anchorEventId;
    if (event != null && controller != null) {
      unawaited(_navigateToLogicalAnchor(event, request!.anchorRoomId));
    }
  }

  Future<void> _navigateToLogicalAnchor(String event, String? source) async {
    try {
      if (source != null) {
        await widget.roomLease.hintLogicalEventSource(event, source);
      }
      if (!mounted || _disposing) return;
      await _scrollToMessage(event);
    } catch (_) {
      if (mounted && !_disposing) {
        await _showError('消息暂时无法定位');
      }
    }
  }

  Future<void> _load() async {
    final lease = widget.roomLease;
    final generation = ++_loadGeneration;
    final owner = lease.owner;
    final identity = owner.sendPreparationIdentity;
    final accountId = roomInfo.currentUserId;
    final api = widget.api;
    final businessEpoch = api.sessionEpoch;
    bool sourceActive() =>
        mounted &&
        !_disposing &&
        generation == _loadGeneration &&
        identical(widget.roomLease, lease) &&
        lease.isCurrentLocalOwner &&
        identical(lease.owner, owner) &&
        owner.sendPreparationIdentity == identity &&
        owner.userId == accountId &&
        identical(widget.api, api) &&
        api.sessionEpoch == businessEpoch;
    try {
      widget.performanceTrace?.mark(PerformanceStage.timelineLocalStarted);
      if (accountId == null) throw StateError('Matrix 账号尚未登录');
      void onTimelineUpdate() {
        if (!sourceActive()) return;
        _scheduleRoomMetadataRefresh();
        controller?.setHiddenFilter(hiddenEvents?.readFilter(roomInfo.id));
        controller?.scheduleRefresh();
      }

      final prepared = _preparedEntryConsumed ? null : widget.preparedEntry;
      late final RoomTimelineCapability timeline;
      if (prepared != null) {
        _preparedEntryConsumed = true;
        hiddenEvents = prepared.hiddenEvents;
        timeline = prepared.adopt(lease, onTimelineUpdate);
      } else {
        final preferences = await SharedPreferences.getInstance();
        if (!sourceActive()) return;
        hiddenEvents = SharedPreferencesLocalHiddenEvents(
          mutationGuard: lease.runLocalHistoryMutation,
          preferences: preferences,
          accountId: accountId,
        );
        timeline =
            // Timeline 分页策略（优化 4）：初始窗口直读 Matrix 本地 DB
            // （不等待服务器）；历史分页 requestHistory 默认 30 条/页
            // （Room.defaultHistoryCount，处于 30~50 规范区间），
            // 由上滑接近顶部时按页追加（见 _onMessageScroll）。
            await lease.openLogicalRoomTimeline(
          cachedFirst: true,
          anchorRoomId: widget.navigationRequests?.value.anchorRoomId ??
              widget.initialAnchorRoomId,
          anchorEventId: widget.navigationRequests?.value.anchorEventId ??
              widget.initialAnchorEventId,
          onUpdate: onTimelineUpdate,
        );
      }
      if (!sourceActive()) {
        timeline.dispose();
        return;
      }
      _logicalTimeline = timeline;
      final loadedController = RoomTimelineController(
        onSourceRefreshed: _recordGlobalSearchIndex,
        isSourceActive: sourceActive,
        windowed: true,
        // 规格§二：服务层权威权限门（UI 之外的第二道，删除好友/拉黑后
        // 发送必失败，消息进入本地 failed 状态）。拉黑状态取自业务 API
        // 投影（GET /blocks + 本地立即更新），不做写死放行。
        canSendNow: () =>
            !widget.readOnly &&
            sourceActive() &&
            _queueReady &&
            widget.roomLease.canQueueLocalText &&
            InteractionPermission.resolve(
              isFriend: _peerIsFriend(),
              isBlocked: blockedContacts.isBlocked(_peerUserId()),
            ).canSendMessage(),
        // Offline First：发送前先落盘；重试/重启复用同一 txid。
        canDispatchNow: () => sourceActive() && _canDispatch,
        outboxJournal: _outboxJournal,
        outboxRoomId: roomInfo.id,
        sendPersistedText: (row) =>
            lease.sendMessageContent(row.textEventContent, txid: row.txid),
        onOutboxCorrelation: widget.onOutboxCorrelation,
        outboxCorrelationFor: widget.outboxCorrelationFor,
        MatrixRoomTimelineAdapter(timeline),
      );
      loadedController.setHiddenFilter(hiddenEvents?.readFilter(roomInfo.id));
      loadedController.addListener(_changed);
      controller = loadedController;
      _bindMediaTimeline();
      for (final row in _earlyTextRows.values) {
        loadedController.restoreOutboxMessage(row);
      }
      _earlyTextRows.clear();
      for (final row in _earlyPhotos.values) {
        loadedController.projectPreparingMedia(
            txid: row.id, kind: row.kind, mimeType: row.mimeType!);
        if (row.deliveryState == RoomDeliveryState.failed) {
          loadedController.failPreparingMedia(row.id);
        }
      }
      _earlyPhotos.clear();
      final revisionBeforeInitialRefresh = _timelineRevision.value;
      await loadedController.refresh();
      if (!sourceActive()) {
        if (mounted && !_disposing && identical(controller, loadedController)) {
          _observedOutbox?.removeListener(_outboxChanged);
          _observedOutbox = null;
          _mediaTimeline?.dispose();
          _mediaTimeline = null;
          loadedController.removeListener(_changed);
          loadedController.dispose();
          controller = null;
          _logicalTimeline = null;
          timeline.dispose();
        }
        return;
      }
      // No sender is registered until the first async refresh still belongs
      // to this exact lease, account and business epoch.
      final sender = RoomOutboxSender(
        roomId: roomInfo.id,
        controller: () => controller,
        canSend: () =>
            !widget.readOnly &&
            _canDispatch &&
            sourceActive() &&
            identical(controller, loadedController),
      );
      _outboxSender = sender;
      OutboxRoomSenderRegistry.shared.register(sender);
      replyResolver?.dispose();
      replyResolver = ReplyMessageResolver(
        lookup: (eventId) =>
            controller?.lookupReplyMessage(eventId) ?? Future.value(null),
        onChanged: _replyResolutionChanged,
      );
      // The constructor already owns its initial snapshot. An unchanged first
      // refresh need not publish, but the page must replace its empty subtree.
      if (_timelineRevision.value == revisionBeforeInitialRefresh) {
        _timelineRevision.value++;
      }
      // The route may already have painted with no controller. Publish local
      // readiness even for genuinely empty history, enabling its composer.
      setState(() {});
      // A cached initial snapshot may not emit a controller change.
      // Apply the route anchor once the first projection is ready.
      _applyInitialAnchorIfNeeded();
      _markLocalTimelineReady();
      unawaited(_trackMatrixOperation(_restoreMentionsAfterTimeline()));
      _mentionVisibilityTimer = Timer.periodic(
        const Duration(milliseconds: 100),
        (_) {
          // context.mounted 覆盖 deactivated 窗口（mounted 在此期间仍为
          // true）：快速进出会话时停用→销毁可滞后数秒，期间访问
          // ModalRoute.of/RenderObject 会在低端机上以 100ms 一次的频率
          // 抛异常，UI 线程被异常处理淹没 = 卡死。
          if (!mounted || !context.mounted || _disposing) return;
          _observeVisibleMentions();
        },
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!sourceActive()) return;
        _warmVisibleMediaPreviews();
        _prefetchHistory();
      });
    } catch (_) {
      if (!sourceActive()) return;
      widget.performanceTrace?.finish(result: PerformanceResult.failed);
      if (mounted) {
        setState(() {
          errorMessage = '本机消息暂时无法读取';
        });
      }
      return;
    }
    // The SDK's local timeline and privacy gates are ready. Optional network
    // work must neither hide that history nor serialize unrelated features.
    if (!sourceActive()) return;
    _startLiveRoomWork();
    unawaited(_flushInitialOutbox());
  }

  /// Offline First：把 pending conversation 期间排队 / 上次进程遗留的消息
  /// 按顺序重新接回发送路径。
  ///
  /// 两点必须同时成立：
  /// 1. **持久化行优先**：房间号已绑定的 `queued` / `waitingNetwork` 行用
  ///    行内 txid 派发（幂等，绝不重新生成 txid）；
  /// 2. **原文兜底且不重复**：`initialOutbox` 里没有对应持久化行的文本
  ///    （持久层不可用等降级路径）才走"新建发送"，按内容多重集逐个抵扣，
  ///    不会把同一条消息发两次。
  ///
  /// 服务端明确拒绝过的 `failed` 行只恢复展示（红色感叹号 + 点击重试），
  /// 绝不自动重发。
  Future<void> _flushInitialOutbox() async {
    if (widget.readOnly) return;
    final outbox = _outbox;
    final controller = this.controller;
    if (controller == null) return;
    if (outbox == null) {
      await _sendRawOutboxTexts(controller, _trimmedInitialOutbox());
      return;
    }
    // 1) 先把本会话接收方还没有房间号的行绑定到本房间（幂等）：用户可能在
    //    pending conversation 里离线输入后杀掉进程，重开时由这里接手。
    // New direct messages bind only after canonical verification in the journal.
    if (!mounted || widget.roomLease.canceled) return;
    // 2) 读取本房间所有未送达行（queued / waitingNetwork / failed）。
    var rows = <OutboxMessage>[];
    try {
      final sources = widget.roomLease.owner
          .logicalRoomSourcesSync(roomInfo.id)
          .toSet()
        ..add(roomInfo.id);
      for (final source in sources) {
        rows.addAll(await outbox.store.query(
            unsent: true,
            roomId: source,
            accountId: outbox.accountId.isEmpty ? null : outbox.accountId));
      }
      if (_outboxReceiverId != roomInfo.id) {
        rows.addAll((await outbox.store.query(
                unsent: true,
                receiverId: _outboxReceiverId,
                accountId: outbox.accountId.isEmpty ? null : outbox.accountId))
            .where((row) => row.roomId == null));
      }
      rows.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    } catch (_) {
      rows = const <OutboxMessage>[];
    }
    if (!mounted || widget.roomLease.canceled) return;
    // 3) 原文兜底：抵扣掉已经由持久化行拥有的内容。
    final orphaned = textsWithoutOutboxRows(
        texts: widget.initialOutboxLocalIds.isEmpty
            ? widget.initialOutbox
            : const [],
        rows: rows);
    await _sendRawOutboxTexts(controller, orphaned);
    if (!mounted || widget.roomLease.canceled) return;
    // 4) 持久化行：失败的只恢复展示，其余用原 txid 派发。
    for (final row in rows) {
      if (!mounted || widget.roomLease.canceled) return;
      if ((row.roomId != null && row.roomId != roomInfo.id) ||
          row.status == OutboxStatus.failed) {
        controller.restoreOutboxMessage(row);
        continue;
      }
      try {
        await _trackMatrixOperation(
          controller.sendText(row.content, outboxRow: row),
        );
      } catch (_) {
        // 发送失败由气泡状态呈现（等待发送/失败 + 重试），这里不吞掉信息。
      }
    }
  }

  List<String> _trimmedInitialOutbox() => <String>[
        for (final text in widget.initialOutbox)
          if (text.trim().isNotEmpty) text.trim(),
      ];

  /// 认领本会话接收方"还没有房间号"的持久化行（幂等）。
  /// 降级路径：没有持久化行的原文按顺序新建发送。
  Future<void> _sendRawOutboxTexts(
      RoomTimelineController controller, List<String> texts) async {
    for (final text in texts) {
      if (!mounted || widget.roomLease.canceled) return;
      try {
        await _trackMatrixOperation(controller.sendText(text));
      } catch (_) {
        // 同上：状态由气泡呈现。
      }
    }
  }

  Future<void> _loadIdentities(
      ProfileRepository cache, String? directId) async {
    try {
      bool current() =>
          _roomOwnerActive() &&
          _canDispatch &&
          identical(cache, _identityCache) &&
          directId == _directInteractionPeerId;
      try {
        await cache.preload();
      } catch (_) {
        // A failed directory load must not block the authoritative peer
        // confirm below; the encrypted timeline stays usable meanwhile.
      }
      if (!current()) return;
      if (directId != null && !cache.contactsByMatrixId.containsKey(directId)) {
        // The business may have auto-added this friend since the account's
        // startup preload: the composer unlocks once the directory or the
        // authoritative relationship admits the peer.
        await cache.refreshContactsQuietly(minInterval: Duration.zero);
        if (!current()) return;
        if (!cache.contactsByMatrixId.containsKey(directId) &&
            !blockedContacts.isMatrixIdBlocked(directId)) {
          // Server-created friendships (e.g. the auto-added support agent)
          // have no client accept step: confirm against the authoritative
          // relationship. This repairs the local directory projection only;
          // sending still goes through the existing authorization gates.
          final outcome = await confirmDirectPeer(
            cache: cache,
            matrixUserId: directId,
            lookup: widget.api.lookupUserByMatrixId,
            isBlocked: blockedContacts.isBlocked,
          );
          if (!current()) return;
          if (outcome == DirectPeerConfirmation.notFriend) {
            _definitiveNotFriendCache = cache;
            _definitiveNotFriendPeer = directId;
          }
        }
      }
      final contacts = cache.contacts;
      final profile = cache.profile;
      final mapped = cache.contactsByMatrixId;
      final participantIds = roomInfo.members
          .map((participant) => participant.id)
          .where((id) => id != roomInfo.currentUserId)
          .toSet();
      ContactDetails? resolvedPeer;
      for (final contact in contacts) {
        if (participantIds.contains(contact.matrixUserId)) {
          resolvedPeer = contact.toDetails();
          break;
        }
      }
      if (!mounted) return;
      setState(() {
        contactsByMatrixId = mapped;
        ownProfile = profile ?? ownProfile;
        peer ??= resolvedPeer;
      });
    } catch (_) {
      // The encrypted timeline remains usable when optional profile metadata
      // is temporarily unavailable. Avatar and name fallbacks stay local.
    } finally {
      final attempt = (cache, directId);
      if (_identityLookup == attempt) {
        _identityLookup = null;
        _settleIdentityAttempt(cache, directId);
      }
    }
  }

  Future<void> _loadEmojiVault() async {
    try {
      final session = await MatrixEmojiVault.open(
        await widget.roomLease.openEmojiVaultBackend(),
      );
      final items = <CustomEmojiItem>[];
      for (final item in session.vault.items) {
        items.add(
          CustomEmojiItem(
            id: item.id,
            loadPreview: () => session.loadPreview(item),
            isAnimated: item.isAnimated,
            mimeType: item.mimeType,
          ),
        );
      }
      if (!mounted) return;
      setState(() {
        emojiVault = session;
        customEmojiItems = items;
      });
      unawaited(_refreshEmojiVault(session));
    } catch (_) {
      if (mounted) setState(() => mediaMessage = '我的表情同步失败，可稍后重试');
    }
  }

  Future<void> _refreshEmojiVault(MatrixEmojiVault session) async {
    try {
      await session.refresh(force: false);
      if (!mounted || !identical(emojiVault, session)) return;
      setState(() => customEmojiItems = [
            for (final item in session.vault.items)
              CustomEmojiItem(
                  id: item.id,
                  isAnimated: item.isAnimated,
                  mimeType: item.mimeType,
                  loadPreview: () => session.loadPreview(item)),
          ]);
    } catch (_) {
      // Keep the cached favorites usable when background metadata sync fails.
    }
  }

  Future<void> _loadReminderService() async {
    reminderService = widget.reminderService;
  }

  Future<void> _addMessageToEmoji(RoomMessageViewModel message) async {
    final session = emojiVault;
    final timeline = controller;
    if (session == null || timeline == null) {
      setState(() => mediaMessage = '表情仓库尚未就绪');
      return;
    }
    try {
      final bytes = await timeline.loadAttachment(message.id);
      final item = await session.vault.add(
        bytes,
        mimeType: message.mimeType ?? 'image/png',
      );
      final custom = CustomEmojiItem(
        id: item.id,
        loadPreview: () => session.loadPreview(item),
        isAnimated: item.isAnimated,
        mimeType: item.mimeType,
      );
      if (!mounted) return;
      setState(() {
        customEmojiItems = [
          custom,
          ...customEmojiItems.where((existing) => existing.id != item.id),
        ];
        mediaMessage = '已添加到我的表情';
      });
    } catch (_) {
      if (mounted) setState(() => mediaMessage = '添加表情失败，请重试');
    }
  }

  Future<void> _sendCustomEmoji(CustomEmojiItem item) async {
    if (!await _prepareNewDirectOperation()) return;
    final session = emojiVault;
    final timeline = controller;
    if (session == null || timeline == null) return;
    setState(() => composerPanel = ComposerPanel.none);
    final matrix = widget.roomLease;
    await timeline.sendText(
      '[表情消息]',
      kind: RoomMessageKind.image,
      mimeType: item.mimeType,
      send: (txid) => _enqueueMedia(() async {
        final original =
            session.vault.items.firstWhere((entry) => entry.id == item.id);
        final bytes = await session.loadBytes(original);
        validateGifStructureForSend(bytes);
        roomImagePreviewCache.seed(txid, bytes);
        final result = await _cacheSentImage(
            bytes,
            matrix.sendEncryptedMedia(roomInfo.id, bytes,
                isGifBytes(bytes) ? 'image/gif' : item.mimeType,
                txid: txid,
                filename: item.isAnimated ? '畅聊表情.gif' : '畅聊表情.png'));
        unawaited(session.vault.markRecent(item.id).catchError((_) {}));
        return result;
      }),
    );
  }

  Future<void> _removeCustomEmoji(CustomEmojiItem item) async {
    final session = emojiVault;
    if (session == null) throw StateError('Emoji vault unavailable');
    await session.removeItem(item.id);
    if (mounted) {
      setState(() {
        customEmojiItems =
            customEmojiItems.where((entry) => entry.id != item.id).toList();
      });
    }
  }

  Future<void> _sendNudge(
    RoomMessageViewModel message,
    String targetDisplayName,
  ) async {
    final sender = ownProfile;
    final senderId = roomInfo.currentUserId;
    final sessionEpoch = widget.api.sessionEpoch;
    if (sender == null || senderId == null) return;
    final reservation = NudgeRateLimiter.shared
        .reserve(senderId: senderId, roomId: roomInfo.id);
    if (reservation == null) {
      _showNudgeToast('拍一拍太频繁，请稍后再试');
      return;
    }
    controller?.beginLocalSend();
    try {
      // The profile service is authoritative for a sender's nudge suffix.
      // Refresh it at send time so a just-saved profile setting is used by
      // already-open conversations as well.
      final latestProfile = await widget.api.loadProfile();
      if (!mounted ||
          widget.roomLease.canceled ||
          widget.api.sessionEpoch != sessionEpoch ||
          roomInfo.currentUserId != senderId) {
        NudgeRateLimiter.shared.release(reservation);
        return;
      }
      if (mounted) {
        setState(() {
          ownProfile = latestProfile;
          nudgeSuffix = latestProfile.nudgeSuffix ?? '';
        });
      }
      await NudgeService(
        backend: widget.roomLease,
        roomId: roomInfo.id,
        senderId: senderId,
        senderDisplayName: sender.nickname,
      ).send(
        targetUserId: message.senderId,
        targetDisplayName: targetDisplayName,
        suffix: message.senderId == senderId
            ? (latestProfile.nudgeSuffix ?? '')
            : (contactsByMatrixId[message.senderId]?.nudgeSuffix ?? ''),
      );
    } catch (_) {
      NudgeRateLimiter.shared.release(reservation);
      _showNudgeToast('拍一拍发送失败，请重试');
    }
  }

  void _showNudgeToast(String message) {
    if (!mounted) return;
    _nudgeToastTimer?.cancel();
    _nudgeToast?.remove();
    final overlay = Overlay.of(context, rootOverlay: true);
    _nudgeToast = OverlayEntry(
      builder: (_) => Positioned(
        left: 24,
        right: 24,
        bottom: 96,
        child: IgnorePointer(
            child: Center(
                child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: WeChatToast(
              key: const Key('room-nudge-toast'),
              message: message,
              semanticType: WeChatToastSemanticType.error),
        ))),
      ),
    );
    overlay.insert(_nudgeToast!);
    _nudgeToastTimer = Timer(const Duration(seconds: 3), () {
      _nudgeToast?.remove();
      _nudgeToast = null;
    });
  }

  Future<void> _showReminderPicker(RoomMessageViewModel message) async {
    final service = reminderService;
    if (service == null) {
      setState(() => mediaMessage = '提醒同步尚未就绪，请稍后重试');
      return;
    }
    var selected = DateTime.now().add(const Duration(hours: 1));
    await showCupertinoModalPopup<void>(
      context: context,
      builder: (sheetContext) => Container(
        height: 360,
        color: CupertinoTheme.of(context).scaffoldBackgroundColor,
        child: SafeArea(
          top: false,
          child: Column(
            children: [
              SizedBox(
                height: 52,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    CupertinoButton(
                      onPressed: () => Navigator.pop(sheetContext),
                      child: const Text('取消'),
                    ),
                    const Text(
                      '选择提醒时间',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    CupertinoButton(
                      key: const Key('reminder-confirm'),
                      onPressed: () async {
                        try {
                          await service.create(
                            roomId: roomInfo.id,
                            eventId: message.id,
                            dueAt: selected,
                          );
                          if (!sheetContext.mounted) return;
                          Navigator.pop(sheetContext);
                          if (mounted) setState(() => mediaMessage = '提醒已设置');
                        } catch (_) {
                          if (mounted) {
                            setState(() => mediaMessage = '提醒设置失败，请重试');
                          }
                        }
                      },
                      child: const Text('完成'),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: CupertinoDatePicker(
                  mode: CupertinoDatePickerMode.dateAndTime,
                  initialDateTime: selected,
                  minimumDate: DateTime.now(),
                  use24hFormat: true,
                  onDateTimeChanged: (value) => selected = value,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  bool _metadataRefreshScheduled = false;
  void _scheduleRoomMetadataRefresh() {
    if (_metadataRefreshScheduled || _disposing) return;
    _metadataRefreshScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _metadataRefreshScheduled = false;
      if (!mounted || _disposing || widget.roomLease.canceled) return;
      final next = widget.roomLease.roomInfo;
      final directIdentityChanged = next.isDirect != roomInfo.isDirect ||
          next.directPeerId != roomInfo.directPeerId ||
          next.directIdentityConflict != roomInfo.directIdentityConflict;
      var changed = directIdentityChanged ||
          next.name != roomInfo.name ||
          next.canMentionAll != roomInfo.canMentionAll ||
          next.members.length != roomInfo.members.length;
      if (!changed && !identical(next.members, roomInfo.members)) {
        for (var i = 0; i < next.members.length; i++) {
          final a = next.members[i];
          final b = roomInfo.members[i];
          if (a.id != b.id ||
              a.displayName != b.displayName ||
              a.avatarUri != b.avatarUri ||
              a.isJoined != b.isJoined ||
              a.powerLevel != b.powerLevel) {
            changed = true;
            break;
          }
        }
      }
      roomInfo = next;
      if (changed) {
        setState(() {
          _rowPresentationRevision++;
          joinedMemberCount = _joinedMembers.length;
        });
        if (directIdentityChanged && next.isDirect && _canDispatch) {
          _startLiveRoomWork();
        }
      }
    });
  }

  void _syncOpenNotificationRooms() {
    final reads = ConversationReadState.shared();
    if (widget.roomLease.canceled || reads.accountId != _notificationAccount) {
      return;
    }
    final next = widget.roomLease.notificationRoomIds.toSet();
    for (final id in _openNotificationRooms.difference(next)) {
      reads.setRoomOpen(id, open: false);
    }
    for (final id in next.difference(_openNotificationRooms)) {
      reads.setRoomOpen(id, open: true);
    }
    _openNotificationRooms
      ..clear()
      ..addAll(next);
  }

  void _changed() {
    if (_disposing || !mounted) return;
    _syncOpenNotificationRooms();
    if (unreadMentions == null) {
      unawaited(_trackMatrixOperation(_restoreMentionsAfterTimeline()));
    } else {
      unawaited(_ingestMentions());
    }
    _applyInitialAnchorIfNeeded();
    final timeline = controller;
    // Sending switches to the latest window and publishes a local bubble before
    // SDK acknowledgment. Scroll to that bubble even while transport is pending.
    // Read receipts below continue to use the authoritative SDK newest message.
    latestMessageAnchor.update(timeline?.latestLocalSendIntent,
        outgoing: true, newSend: true);
    final checkedReplies = <String>{};
    for (final message in controller?.messages ?? <RoomMessageViewModel>[]) {
      final target = message.replyToEventId;
      if (target != null &&
          checkedReplies.add(target) &&
          replyResolver?.stateOf(target)?.isLoaded == true &&
          timeline?.findMessage(target) == null) {
        replyResolver?.forget(target);
      }
      if (message.isRecalled) {
        // A retained poster can be found before the async loader registers a
        // key (or before this room has built the video row at all).
        final registeredKey = _posterKeys.remove(message.id);
        final key = registeredKey ?? videoPosterPipeline.keyFor(message.id);
        if (!videoPosterCache.isEvicted(key) &&
            (registeredKey != null || videoPosterCache.peek(key) != null)) {
          unawaited(videoPosterCache.evict(key));
        }
        // 撤回：同时丢弃流水线的来源归属/冷却状态，避免残留影响诊断与重试。
        videoPosterPipeline.forget(message.id);
      }
    }
    _timelineRevision.value++;
    _syncReadReceiptWhileViewing();
  }

  Future<void> _retryMessage(RoomMessageViewModel message) async {
    final timeline = controller;
    if (timeline == null) return;
    try {
      final media = _mediaTimeline;
      if (media?.tasks.containsKey(message.stableId) == true) {
        await media!.retry(message.stableId);
      } else {
        await timeline.retry(message.id);
      }
    } catch (_) {
      _showMediaMessage('重发失败，请稍后再试');
    }
  }

  Future<void> _sendDynamicEmoji(String text) async {
    final emoji = fluentEmojisInMessage(text);
    final timeline = controller;
    if (emoji.length != 1 ||
        timeline == null ||
        !mounted ||
        _disposing ||
        widget.roomLease.canceled) {
      return;
    }
    // Separate selection never consumes the composer's reply, mentions or edit value.
    MessageTextSelectionSession.dismissActive();
    await timeline.sendText(emoji.single.char);
  }

  Future<void> _send() async {
    if (!_canTapSend) return;
    final text = input.text.trim();
    if (text.isEmpty) return;
    if (_queueOpenFailed) {
      _showMediaMessage(_queueOpenError);
      return;
    }
    final submittedValue = input.value;
    // R2 修复：先取得正文/回复关系/收件人的**不可变快照**，再清空输入。
    // （input.clear() 同步触发监听器→applyEdit 移除全部 token→
    // recipientUserIds 已空——旧顺序丢失 m.mentions。）
    final reply = replyingTo;
    final replyExcerpt = replyingTo == null ? null : _selectedReplyExcerpt;
    final mentions = mentionComposer.recipientUserIds();
    // Capture the exact tap before SQLite opens. Do not read a later draft
    // or reuse another account's queue if the route changes during startup.
    if (!_queueReady) {
      setState(() => _persistingText = true);
      try {
        await Future.any<void>([
          widget.pendingOutbox!.then<void>((_) {}),
          _disposed.future,
        ]);
      } catch (_) {
        return; // _bindLocalTextOutbox reports storage failures.
      } finally {
        if (mounted && !_disposing) setState(() => _persistingText = false);
      }
      if (!_roomOwnerActive() || !_textQueueReady || !_canQueueContent) return;
    }
    final manager = _outbox;
    if (_outboxJournal == null || manager == null) return;
    controller?.beginLocalSend();
    final signature = jsonEncode([text, reply?.id, replyExcerpt, mentions]);
    final previousWrite = _retryTextWrite;
    final txid =
        previousWrite?.$1 == signature ? previousWrite!.$2 : manager.newTxid();
    _retryTextWrite = (signature, txid);
    OutboxMessage? row;
    setState(() => _persistingText = true);
    try {
      row = await manager.save(
          receiverId: _outboxReceiverId,
          roomId: _outboxReceiverId == roomInfo.id ? roomInfo.id : null,
          txid: txid,
          content: text,
          replyToEventId: reply?.id,
          replyExcerpt: replyExcerpt,
          mentionedUserIds: mentions);
    } catch (_) {
      // Never expose raw storage exceptions (paths or message content).
    } finally {
      if (mounted && !_disposing) setState(() => _persistingText = false);
    }
    if (!_roomOwnerActive() || !identical(manager, _outbox)) return;
    if (row == null) {
      _showMediaMessage('消息无法保存到本机，请检查存储空间后重试；输入已保留');
      return;
    }
    _retryTextWrite = null;
    // 规格取消场景：发送消息即取消文本选区与菜单（若处于选择模式）。
    MessageTextSelectionSession.dismissActive();
    // Editing remains usable during disk I/O. Clear only the submitted value.
    if (input.text == submittedValue.text) {
      _programmaticComposerEdit = true;
      try {
        input.clear();
        _lastComposerText = '';
        // R6：clearAfterSend 同时清触发状态（未选联系人的 @兄 残留
        // 不再导致下一条普通输入弹面板）。
        mentionComposer.clearAfterSend();
      } finally {
        _programmaticComposerEdit = false;
      }
      if (mounted &&
          identical(replyingTo, reply) &&
          _selectedReplyExcerpt == replyExcerpt) {
        setState(() {
          replyingTo = null;
          _selectedReplyExcerpt = null;
        });
      }
      _saveDraft();
      unawaited(RoomDraftStore.shared.flush(_draftKey));
      mentionDraft.clear();
    }
    final timeline = controller;
    if (timeline == null) {
      _earlyTextRows[row.txid] = row;
      while (_earlyTextRows.length > 200) {
        _earlyTextRows.remove(_earlyTextRows.keys.first);
      }
      _timelineRevision.value++;
      unawaited(_refreshEarlyTextRows());
      widget.requestOutboxDrain?.call();
      return;
    }
    await timeline.sendText(
      text,
      outboxRow: row,
      replyToEventId: reply?.id,
      replyExcerpt: replyExcerpt,
      send: reply == null && mentions.isEmpty
          ? null
          : (transactionId) async => await widget.roomLease.sendMessageContent({
                'msgtype': 'm.text',
                'body': text,
                if (reply != null)
                  'm.relates_to': {
                    'm.in_reply_to': {'event_id': reply.id},
                  },
                if (replyExcerpt != null)
                  'io.changliao.selected_quote': replyExcerpt,
                if (mentions.isNotEmpty) 'm.mentions': {'user_ids': mentions},
              }, txid: transactionId),
    );
  }

  /// 「拍摄」入口：拍摄成功即**自动加密发送**（不进入“查看照片”页）；
  /// 发送期间优先解码 200px 缩略图作为暂存内容先展示，提升发送体验。
  Future<void> _captureAndSendImage() async {
    final local = !_canDispatch || controller == null;
    if (local && !_canQueueContent) return;
    final matrix = widget.roomLease;
    final targetRoomId = roomInfo.id;
    final timeline = controller;
    final service = MediaMessageService(matrix, isGroup: isGroup);
    try {
      final captured = await service.captureToFile();
      if (captured == null ||
          !mounted ||
          _disposing ||
          !identical(widget.roomLease, matrix)) {
        return;
      }
      if (local || timeline == null || !_canDispatch) {
        await _queueColdPhoto(camera: File(captured));
        return;
      }
      if (!await _prepareNewDirectOperation()) return;
      await timeline.sendText('[图片消息]',
          kind: RoomMessageKind.image,
          mimeType: 'image/jpeg',
          send: (txid) => _sendDurableFile(txid, File(captured),
              targetRoomId: targetRoomId,
              mimeType: 'image/jpeg',
              filename: '拍摄.jpg'));
    } on SystemCameraException catch (error) {
      if (mounted &&
          !_disposing &&
          identical(widget.roomLease, matrix) &&
          !matrix.canceled) {
        _showMediaMessage(error.userMessage);
      }
    } catch (_) {
      if (mounted &&
          !_disposing &&
          identical(widget.roomLease, matrix) &&
          !matrix.canceled) {
        _showMediaMessage('拍摄失败，请重试');
      }
    } finally {
      await service.dispose();
    }
  }

  Future<void> _sendMedia({required bool image}) async {
    if (image && widget.mediaSenderFactory == null) {
      await _pickAndSendImages();
      return;
    }
    if (!_canDispatch) return;
    if (!await _prepareNewDirectOperation()) return;
    final matrix = widget.roomLease;
    final targetRoomId = roomInfo.id;
    final factory = widget.mediaSenderFactory;
    if (factory != null) {
      final sender = factory(matrix);
      try {
        if (image) {
          await sender.sendImage(targetRoomId);
        } else {
          await sender.sendFile(targetRoomId);
        }
      } finally {
        await sender.dispose();
      }
      return;
    }
    final timeline = controller;
    if (timeline == null) return;
    final service = MediaMessageService(matrix, isGroup: isGroup);
    PerformanceTrace? videoTrace;
    try {
      final file = await service.pickFileForSend();
      if (file == null ||
          !mounted ||
          _disposing ||
          !identical(widget.roomLease, matrix)) {
        return;
      }
      final mime =
          file.mimeType == null || file.mimeType == 'application/octet-stream'
              ? mimeFromFileName(file.name)
              : file.mimeType!;
      if (mime.startsWith('video/') &&
          PerformanceTraceRecorder.instance.diagnosticsEnabled) {
        videoTrace = PerformanceTrace.start(
            operation: PerformanceOperationType.videoPrepare)
          ..mark(PerformanceStage.videoSelected);
      }
      await service.validateSelectedFile(file);
      if (mime.startsWith('video/')) {
        timeline.beginLocalSend();
        await matrix.enqueueVideoFile(
          jobId: 'file-video-${DateTime.now().microsecondsSinceEpoch}',
          video: MatrixOutgoingVideoFile(
            id: file.path,
            source: File(file.path),
            filename: file.name,
            body: '[视频消息]',
            deleteSourceWhenDone: false,
            performanceTrace: videoTrace,
          ),
          targetRoomIds: [targetRoomId],
        );
        if (mounted && !_disposing && identical(widget.roomLease, matrix)) {
          _showMediaMessage('正在发送');
        }
        return;
      }
      await timeline.sendText(
        file.name,
        kind: mime.startsWith('image/')
            ? RoomMessageKind.image
            : RoomMessageKind.file,
        mimeType: mime,
        send: (txid) => _sendDurableFile(txid, File(file.path),
            targetRoomId: targetRoomId, mimeType: mime, filename: file.name),
      );
    } on GroupVideoTooLargeException catch (error) {
      videoTrace?.finish(result: PerformanceResult.rejected);
      if (mounted) _showMediaMessage(error.toString());
    } on MediaTransferLimitException catch (error) {
      videoTrace?.finish(result: PerformanceResult.rejected);
      if (mounted) _showMediaMessage(error.toString());
    } catch (_) {
      videoTrace?.finish(result: PerformanceResult.failed);
      if (mounted) _showMediaMessage('文件选择失败，请重试');
    } finally {
      await service.dispose();
    }
  }

  /// 全屏播放视频消息：磁盘缓存优先（二次打开零下载），
  /// 在途去重防双击双载；播放器直接使用缓存文件。
  /// 对端是否仍是好友（身份缓存权威；群聊不适用此门）。
  bool _peerIsFriend() => isGroup || _peerUserId() != null;

  String? get _directInteractionPeerId {
    if (isGroup || roomInfo.directIdentityConflict) return null;
    return roomInfo.directPeerId ??
        roomInfo.members
            .where((m) => m.id != roomInfo.currentUserId)
            .singleOrNull
            ?.id;
  }

  /// 单聊对端的业务 userId（拉黑状态以业务 userId 为键；群聊返回 null）。
  String? _peerUserId() =>
      _identityCache.contactsByMatrixId[_directInteractionPeerId]?.userId;

  /// 规格§八：聊天详情页头像 → APP 自己的好友/用户资料页（禁止打开
  /// Matrix Profile）。好友直开；非好友走业务检索（同一 APP 页面）。
  Future<void> _openPeerProfile(String matrixUserId) {
    if (!isGroup) {
      if (!_roomOwnerActive()) return Future<void>.value();
      final contact = _directDetailsContact;
      if (contact != null && contact.matrixUserId == matrixUserId) {
        return _openContact(contact);
      }
    }
    if (!_canDispatch) return Future<void>.value();
    final member = _member(matrixUserId);
    return openGroupMemberProfile(
      context,
      api: widget.api,
      lookupByMatrixId: widget.api.lookupUserByMatrixId,
      identityCache: _identityCache,
      contactActions: ContactActions(
        onMessage: widget.onMessage,
        onVoice: widget.onVoice,
        onVideo: widget.onVideo,
      ),
      member: GroupChatMember(
        matrixUserId: matrixUserId,
        displayName: member.displayName,
      ),
      selfMatrixUserId: roomInfo.currentUserId,
      friendContact: _identityCache.contactsByMatrixId[matrixUserId],
      onOpenFriendContact: _openContact,
    );
  }

  Future<void> _openVideoViewer(RoomMessageViewModel message,
      {bool Function()? searchAccess}) async {
    if (!_canDispatch) return;
    if (searchAccess != null && !searchAccess()) return;
    final localSent = SentVideoLocalRegistry.shared
        .findByTransactionId(message.transactionId);
    // Phase 2：播放期间 pin 本地播放文件——配额淘汰与 GC 都不得删除
    // 正在播放的对象；路由返回后统一释放。
    final pins = <MediaCachePin>[];
    Future<File> loadPlaybackFile() async {
      if (searchAccess != null && !searchAccess()) {
        throw StateError('Search media unavailable');
      }
      final file = localSent ??
          await resolveCachedVideoFile(
            loaderCachesContent: true,
            key: _mediaKey(message.id),
            decrypt: () => _downloadMedia(message.id),
          );
      if (searchAccess != null && !searchAccess()) {
        throw StateError('Search media unavailable');
      }
      pins.add(MediaCache.pinPath(file.path));
      return file;
    }

    try {
      await Navigator.of(context, rootNavigator: true).push(
        MotionPageRoute(
          fullscreenDialog: true,
          builder: (_) => VideoViewerPage(
            loadFile: loadPlaybackFile,
            initialDuration: message.videoDuration,
            onForward: () {
              if (searchAccess != null && !searchAccess()) {
                return Future<void>.value();
              }
              return _forwardMessages([message]);
            },
          ),
        ),
      );
    } finally {
      for (final pin in pins) {
        pin.release();
      }
    }
    // 播放后本地已有该视频文件：为之前拿不到封面的消息补一次生成
    // （「后台生成 poster → 生成后更新缓存」）。
    if (!mounted || message.kind != RoomMessageKind.video) return;
    if (!_posterMissing.contains(message.id)) return;
    _posterRevisions[message.id] = (_posterRevisions[message.id] ?? 0) + 1;
    _rowCache.remove(message.stableId);
    _timelineRevision.value++;
  }

  /// First-frame cache hits still need a key for recall eviction.
  Uint8List? _peekVideoPoster(String messageId) {
    final message = controller?.findMessage(messageId);
    final outgoing =
        message?.isOwn == true ? _outgoingPreview(message!.stableId) : null;
    final bytes = outgoing ?? videoPosterPipeline.peek(messageId);
    if (bytes != null) {
      _posterKeys.putIfAbsent(
          messageId, () => videoPosterPipeline.keyFor(messageId));
    }
    return bytes;
  }

  /// 视频消息封面帧（Phase 1：**绝不为了封面下载整段视频**）。
  ///
  /// 旧实现：事件没有可用缩略图时会 `resolveCachedVideoFile` 把整段视频
  /// 下载+解密到磁盘再抽帧——首屏慢、流量浪费、低端机卡顿。
  /// 新实现全部交给 [VideoPosterPipeline]：
  /// 内存 → 会话磁盘 → 服务端 poster（小图附件）→ 本机持久封面缓存
  /// → 本地已存在视频文件的抽帧 → 占位图。
  Future<Uint8List?> _loadVideoPoster(String messageId) async {
    if (!mounted || widget.roomLease.canceled) return null;
    final message = controller?.findMessage(messageId);
    if (message?.isOwn == true) {
      final outgoing = _outgoingPreview(message!.stableId) ??
          await _readOutgoingPreview(message.stableId);
      if (outgoing != null) return outgoing;
    }
    // 会话缓存键沿用既有键形状（账号|房间|媒体|版本|规格）。
    _posterKeys.putIfAbsent(
        messageId, () => videoPosterPipeline.keyFor(messageId));
    final outcome = await videoPosterPipeline.resolve(messageId);
    if (!mounted) return null;
    if (outcome.hasPoster) {
      _posterMissing.remove(messageId);
    } else {
      _posterMissing.add(messageId);
    }
    return outcome.bytes;
  }

  /// 服务端已有 poster：消息事件自带的加密缩略图附件（≤480px 小图）。
  ///
  /// SDK 在事件确实没有缩略图时直接返回 null（不产生网络请求）；
  /// 事件不在当前 timeline 窗口时抛 StateError，由流水线降级为占位。
  Future<Uint8List?> _loadServerVideoPoster(String messageId) async {
    final timeline = controller;
    if (timeline == null || !mounted) return null;
    return timeline.loadThumbnail(messageId);
  }

  /// 本机持久封面缓存（复用 MediaCache：账号命名空间 + 内容寻址 + 配额 LRU）。
  Future<Uint8List?> _readCachedVideoPoster(String messageId) async {
    final file = await MediaCache.cached(
      roomInfo.id,
      videoPosterCacheRefId(messageId),
      accountId: roomInfo.currentUserId ?? '',
    );
    if (file == null) return null;
    try {
      final bytes = await file.readAsBytes();
      return bytes.length <= 512 * 1024 ? bytes : null;
    } on FileSystemException {
      return null;
    }
  }

  Future<void> _writeCachedVideoPoster(
      String messageId, Uint8List bytes) async {
    if (bytes.isEmpty) return;
    await MediaCache.store(
      roomInfo.id,
      videoPosterCacheRefId(messageId),
      bytes,
      accountId: roomInfo.currentUserId ?? '',
    );
  }

  /// 本地已存在的视频文件（**只探测，绝不下载**）：
  /// ① 发送方本机产物（相册原片，仅当确实存在）；
  /// ② MediaCache 中已落盘的视频对象（离线缓存 / 此前播放已缓存）。
  Future<File?> _findLocalVideoFile(String messageId) async {
    // O(1) 索引查找：绝不遍历 allMessages（大房间会退化成全量扫描）。
    final transactionId = controller?.findMessage(messageId)?.transactionId;
    final sent =
        SentVideoLocalRegistry.shared.findByTransactionId(transactionId);
    if (sent != null) return sent;
    final trusted = _mediaHashes(messageId);
    // 廉价存在性探测：不重算大文件哈希。
    return MediaCache.probeCachedObject(
      roomInfo.id,
      messageId,
      accountId: roomInfo.currentUserId ?? '',
      contentSha256: trusted?.contentSha256,
    );
  }

  bool _isAnimatedImage(RoomMessageViewModel message) =>
      message.mimeType?.toLowerCase().split(';').first.trim() == 'image/gif' ||
      message.text.toLowerCase().endsWith('.gif') ||
      isGifBytes(
          imageMemoryCache.get(_mediaKey(message.id).cacheId) ?? Uint8List(0));

  TrustedMediaHashes? _mediaHashes(String eventId) =>
      widget.roomLease.leaseForEvent(eventId).mediaHashes(eventId);

  MediaCacheKey _mediaKey(String eventId, {bool thumbnail = false}) =>
      widget.roomLease
          .leaseForEvent(eventId)
          .mediaCacheKey(eventId, thumbnail: thumbnail);

  Future<Uint8List> _downloadMedia(String eventId) =>
      controller!.loadAttachment(eventId);

  MediaCacheKey _previewKey(RoomMessageViewModel message) {
    final hashes = _mediaHashes(message.id);
    return _mediaKey(message.id, thumbnail: hashes?.thumbnailSha256 != null);
  }

  // Include the verified source identity so a changed event digest cannot
  // reuse an older derived preview. Local txid seeds keep their existing IDs.
  String _firstFramePreviewId(RoomMessageViewModel message) =>
      '${_mediaKey(message.id).cacheId}:first-frame-160-v1';

  Uint8List? _cachedOriginal(RoomMessageViewModel message, Object identity) {
    _mediaPolicyFor(message)
        .assertOrdinaryMediaAllowed('gallery.cachedOriginal');
    if (widget.roomLease.canceled) return null;
    final key = _mediaKey(message.id);
    if (key.identity != identity) return null;
    return contentMediaMemoryCache.get(key.cacheId) ??
        imageMemoryCache.get(key.cacheId);
  }

  Future<Uint8List?> _readCachedOriginal(
      RoomMessageViewModel message, Object identity) async {
    final warm = _cachedOriginal(message, identity);
    if (warm != null) return warm;
    if (widget.roomLease.canceled) return null;
    final key = _mediaKey(message.id);
    if (key.identity != identity) return null;
    return readCachedImageOriginal(
      key: key,
      isCurrent: () =>
          mounted &&
          !widget.roomLease.canceled &&
          _mediaKey(message.id).identity == identity,
    );
  }

  Uint8List? _cachedImagePreview(RoomMessageViewModel message) {
    try {
      if (widget.roomLease.canceled) return null;
      final outgoing =
          message.isOwn ? _outgoingPreview(message.stableId) : null;
      if (outgoing != null && !isGifBytes(outgoing)) return outgoing;
      if (_isAnimatedImage(message)) {
        final bytes =
            roomImagePreviewCache.get(_firstFramePreviewId(message)) ??
                roomImagePreviewCache.get(message.stableId) ??
                (_mediaHashes(message.id)?.thumbnailSha256 != null
                    ? contentMediaMemoryCache.get(_previewKey(message).cacheId)
                    : null);
        return bytes != null && !isGifBytes(bytes) ? bytes : null;
      }
      if (_mediaHashes(message.id) == null) {
        return roomImagePreviewCache.get(message.stableId);
      }
      return contentMediaMemoryCache.get(_previewKey(message).cacheId);
    } on FormatException {
      return null;
    }
  }

  Future<Uint8List?> _readCachedImagePreview(RoomMessageViewModel message,
      {int? maxBytes}) async {
    if (message.isOwn) {
      final outgoing = await _readOutgoingPreview(message.stableId);
      if (outgoing != null &&
          !isGifBytes(outgoing) &&
          (maxBytes == null || outgoing.length <= maxBytes)) {
        return outgoing;
      }
    }
    if (_isAnimatedImage(message)) {
      final bytes =
          await roomImagePreviewCache.readCached(_firstFramePreviewId(message));
      if (bytes != null) {
        return maxBytes == null || bytes.length <= maxBytes ? bytes : null;
      }
      // A local-only warm probe must never decode/load the GIF original.
      if (_mediaHashes(message.id)?.thumbnailSha256 == null) return null;
    }
    if (_mediaHashes(message.id) == null) {
      if (maxBytes != null) return null;
      return roomImagePreviewCache.readCached(message.stableId);
    }
    final key = _previewKey(message);
    if (maxBytes != null && !key.eventId.startsWith('thumb:')) return null;
    final cached = contentMediaMemoryCache.get(key.cacheId);
    if (cached != null) {
      if (_isAnimatedImage(message) && isGifBytes(cached)) return null;
      return maxBytes == null || cached.length <= maxBytes ? cached : null;
    }
    final file = await MediaCache.cached(
      key.roomId,
      key.eventId,
      accountId: key.accountId,
      contentSha256: key.contentSha256,
    );
    if (file == null) return null;
    if (maxBytes != null && await file.length() > maxBytes) return null;
    final bytes = await loadMediaWithCache(key, file.readAsBytes);
    if (_isAnimatedImage(message) && isGifBytes(bytes)) return null;
    return maxBytes == null || bytes.length <= maxBytes ? bytes : null;
  }

  Future<Uint8List> _loadImagePreview(RoomMessageViewModel message) async {
    // 安全不变量：闪照不得经普通预览/磁盘缓存管线加载（会在气泡与专用
    // 查看器里走独立内存缓存，见 MediaMessageAccessPolicy）。
    _mediaPolicyFor(message).assertOrdinaryMediaAllowed('imagePreview');
    if (_isAnimatedImage(message)) {
      return roomImagePreviewCache.load(_firstFramePreviewId(message),
          () async {
        final key = _previewKey(message);
        if (_mediaHashes(message.id) != null) {
          // Preserve the declared digest-checked thumbnail contract: a corrupt
          // trusted thumbnail is not silently replaced by an unchecked one.
          final bytes = key.eventId.startsWith('thumb:')
              ? await controller!.loadThumbnail(message.id)
              : await controller!.loadAttachment(message.id);
          if (bytes == null) {
            throw const FormatException('Missing declared thumbnail');
          }
          return createEmojiPreview(bytes);
        }
        return loadChatImagePreview(
          animated: true,
          loadThumbnail: () => controller!.loadThumbnail(message.id),
          loadOriginal: () => imageMemoryCache.putIfAbsent(
              _mediaKey(message.id).cacheId,
              () => controller!.loadAttachment(message.id)),
        );
      });
    }
    if (_mediaHashes(message.id) != null) {
      final key = _previewKey(message);
      if (key.eventId.startsWith('thumb:')) {
        final bytes = await controller!.loadThumbnail(message.id);
        if (bytes == null) {
          throw const FormatException('Missing declared thumbnail');
        }
        return bytes;
      }
      return controller!.loadAttachment(message.id);
    }
    return roomImagePreviewCache.load(
      message.stableId,
      () => loadChatImagePreview(
        animated: _isAnimatedImage(message),
        loadThumbnail: () => controller!.loadThumbnail(message.id),
        loadOriginal: () => imageMemoryCache.putIfAbsent(
          _mediaKey(message.id).cacheId,
          () => controller!.loadAttachment(message.id),
        ),
      ),
    );
  }

  /// 闪照发送：事件内容带 flash=1；不上传压缩缩略演绎版（接收端
  /// 只见马赛克），也不写入明文预览缓存；本地回显原图走内存缓存。
  Future<void> _sendFlashPhoto(
    GalleryPhoto photo,
    RoomTimelineController timeline,
  ) async {
    final matrix = widget.roomLease;
    setState(() {
      composerPanel = ComposerPanel.none;
      mediaMessage = null;
    });
    await timeline.sendText(
      '[闪照]',
      kind: RoomMessageKind.image,
      mimeType: photo.mimeType,
      isFlashPhoto: true,
      send: (transactionId) {
        return _cacheSentImage(
          null,
          _enqueueMedia(() async {
            final prepared = await prepareGalleryMedia(photo,
                original: true, isGroup: isGroup);
            // 发送端原图仅驻留内存（马赛克渲染与长按查看复用）。
            await imageMemoryCache.putIfAbsent(
              _mediaKey(transactionId).cacheId,
              () async => prepared.bytes,
            );
            return matrix.sendEncryptedMedia(
              roomInfo.id,
              prepared.bytes,
              prepared.mimeType,
              extraContent: const {'flash': '1'},
              txid: transactionId,
              filename: '闪照.jpg',
            );
          }),
        );
      },
    );
  }

  /// 统一图片选择页（微信式九宫格多选）：默认发送压缩图，
  /// "原图"开关打开后逐张发送原图；逐张加密上传。
  Future<void> _pickAndSendImages() async {
    final local = !_canDispatch || controller == null;
    if (!mounted || local && !_canQueueContent) return;
    final matrix = widget.roomLease;
    final targetRoomId = roomInfo.id;
    final timeline = controller;
    final result = await Navigator.of(context, rootNavigator: true).push(
      MotionPageRoute(
        builder: (_) => ImagePickerPage(
            isGroup: isGroup, photosOnly: local, allowFlash: !local),
      ),
    ) as ({List<GalleryPhoto> photos, bool original, bool flash})?;
    if (result == null ||
        result.photos.isEmpty ||
        !mounted ||
        _disposing ||
        !identical(widget.roomLease, matrix)) {
      return;
    }
    if (local || timeline == null || !_canDispatch) {
      if (result.flash || result.photos.any((photo) => photo.isVideo)) {
        _showMediaMessage('请在连接恢复后重新选择视频或闪照');
        return;
      }
      await Future.wait([
        for (final photo in result.photos) _queueColdPhoto(photo: photo),
      ]);
      return;
    }
    if (!await _prepareNewDirectOperation()) return;
    if (result.flash) {
      await _sendFlashPhoto(result.photos.single, timeline);
      return;
    }
    setState(() {
      composerPanel = ComposerPanel.none;
      mediaMessage = null;
    });
    final sends = <Future<void>>[];
    final galleryVideos = <MatrixOutgoingVideoFileRequest>[];
    for (final photo in result.photos) {
      final videoSource = photo.localVideoFile;
      if (photo.isVideo && videoSource != null) {
        final videoTrace = PerformanceTraceRecorder.instance.diagnosticsEnabled
            ? (PerformanceTrace.start(
                operation: PerformanceOperationType.videoPrepare)
              ..mark(PerformanceStage.videoSelected))
            : null;
        final jobId =
            'gallery-video-${DateTime.now().microsecondsSinceEpoch}-${galleryVideos.length}';
        // 登记本机产物：发送后点开优先本地回读——弱网下大视频回下载
        // 超时是发送方“视频加载失败”的主因（产物保留未删除）。
        final txid = 'outgoing-$jobId-0-0';
        _seedSelectedMediaPreview(txid, photo);
        timeline.projectPreparingMedia(
            txid: txid, kind: RoomMessageKind.video, mimeType: 'video/mp4');
        galleryVideos.add(MatrixOutgoingVideoFileRequest(
          jobId: jobId,
          video: MatrixOutgoingVideoFile(
            id: photo.id,
            resolveSource: () async {
              final file = await videoSource();
              if (file != null && !matrix.canceled) {
                SentVideoLocalRegistry.shared
                    .register(jobId: jobId, file: file);
              }
              return file;
            },
            filename: 'video.mp4',
            body: '[视频消息]',
            deleteSourceWhenDone: false,
            performanceTrace: videoTrace,
          ),
          targetRoomIds: [targetRoomId],
        ));
        continue;
      }
      final txid =
          'gallery-image-${DateTime.now().microsecondsSinceEpoch}-${sends.length}';
      _seedSelectedMediaPreview(txid, photo);
      timeline.projectPreparingMedia(
          txid: txid,
          kind: photo.isVideo ? RoomMessageKind.video : RoomMessageKind.image,
          mimeType: photo.mimeType);
      sends.add(_sendDurableGallery(txid, photo, targetRoomId)
          .then<void>((_) {}, onError: (Object _) {
        timeline.failPreparingMedia(txid);
      }));
    }
    if (galleryVideos.isNotEmpty) {
      try {
        await matrix.enqueueVideoFiles(requests: galleryVideos);
      } on MatrixOutgoingWorkCapacityException {
        for (final request in galleryVideos) {
          timeline.failPreparingMedia('outgoing-${request.jobId}-0-0');
        }
        if (mounted && !_disposing && identical(widget.roomLease, matrix)) {
          _showMediaMessage('当前视频任务较多，请稍后重新选择');
        }
      } on StateError {
        if (mounted && !_disposing && identical(widget.roomLease, matrix)) {
          _showMediaMessage('视频暂时无法发送，请重新选择');
        }
      } on ArgumentError {
        if (mounted && !_disposing && identical(widget.roomLease, matrix)) {
          _showMediaMessage('视频暂时无法发送，请重新选择');
        }
      } catch (_) {
        if (mounted && !_disposing && identical(widget.roomLease, matrix)) {
          _showMediaMessage('视频暂时无法发送，请重新选择');
        }
      }
    }
    for (final request in galleryVideos) {
      final txid = 'outgoing-${request.jobId}-0-0';
      final task = await MediaOutboxRecoveryService.shared?.store.byTxid(txid);
      if (task == null || task.stage == MediaOutboxStage.failed) {
        timeline.failPreparingMedia(txid);
      }
    }
    try {
      await Future.wait(sends);
    } catch (_) {
      if (mounted && !_disposing && identical(widget.roomLease, matrix)) {
        _showMediaMessage('部分媒体发送准备失败，请重试');
      }
    }
  }

  String? _outgoingPreviewId(String txid) {
    final service =
        _mediaTimeline?.service ?? MediaOutboxRecoveryService.shared;
    if (service == null ||
        !service.active ||
        !_roomOwnerActive() ||
        service.store.owner.accountId != roomInfo.currentUserId) {
      return null;
    }
    return 'outbox:${service.store.owner.scope}:$txid';
  }

  void _seedSelectedMediaPreview(String txid, GalleryPhoto photo) {
    final service = MediaOutboxRecoveryService.shared;
    final lease = widget.roomLease;
    final previewId = _outgoingPreviewId(txid);
    bool current() =>
        mounted &&
        !_disposing &&
        !lease.canceled &&
        identical(widget.roomLease, lease) &&
        service != null &&
        service.active &&
        identical(MediaOutboxRecoveryService.shared, service);
    final selected = photo.thumbnail;
    if (current() &&
        selected.isNotEmpty &&
        selected.length <= roomImagePrewarmMaxBytes &&
        !isGifBytes(selected)) {
      roomImagePreviewCache.seed(txid, selected);
      if (previewId != null) {
        unawaited(roomImagePreviewCache.persistOutgoing(previewId, selected));
      }
    }
    unawaited(() async {
      try {
        var bytes = selected;
        if (bytes.isEmpty) {
          bytes = await photo.loadThumbnail?.call() ?? Uint8List(0);
        }
        if (bytes.isEmpty && photo.isVideo) {
          bytes = await photo.posterBytes?.call() ??
              await photo.firstFrame?.call() ??
              Uint8List(0);
        }
        if (!current() || bytes.isEmpty) return;
        // Edited images may expose original-sized bytes as thumbnail. Normalize
        // only in the existing serial decoder; never decode a video original.
        if (bytes.length > roomImagePrewarmMaxBytes || isGifBytes(bytes)) {
          bytes = await createEmojiPreview(bytes);
        }
        if (!current() || bytes.length > roomImagePrewarmMaxBytes) return;
        roomImagePreviewCache.seed(txid, bytes);
        if (current()) {
          _rowCache.remove(txid);
          _timelineRevision.value++;
        }
        if (previewId != null) {
          await roomImagePreviewCache.persistOutgoing(previewId, bytes);
        }
      } catch (_) {/* An optional preview must never reject the upload. */}
    }());
  }

  Uint8List? _outgoingPreview(String txid) {
    if (widget.roomLease.canceled) return null;
    final id = _outgoingPreviewId(txid);
    if (id == null) return null;
    return roomImagePreviewCache.get(txid) ?? roomImagePreviewCache.get(id);
  }

  Future<Uint8List?> _readOutgoingPreview(String txid) async {
    final id = _outgoingPreviewId(txid);
    if (id == null) return null;
    final bytes = await roomImagePreviewCache.readCached(id);
    if (!mounted || _disposing || id != _outgoingPreviewId(txid)) return null;
    return bytes;
  }

  Future<String> _cacheSentImage(
    Uint8List? preview,
    Future<String> sending,
  ) async {
    final eventId = await sending;
    if (preview != null) roomImagePreviewCache.seed(eventId, preview);
    return eventId;
  }

  Future<void> _outgoingMediaQueue = Future<void>.value();
  // Cold images never use a network-dependent direct-room lookup before
  // selection. The recovery service rechecks the peer and canonical room
  // before any transport, even if the page has already been closed.
  Future<void> _queueColdPhoto({GalleryPhoto? photo, File? camera}) async {
    if (!_canQueueContent) return;
    final txid = 'cold-photo-${const Uuid().v4()}';
    final mime = photo?.mimeType ?? 'image/jpeg';
    try {
      final prepare = widget.pendingMediaOutbox;
      final service =
          prepare == null ? MediaOutboxRecoveryService.shared : await prepare();
      if (!_canQueueContent) return;
      if (service == null || !identical(_requireMediaOutbox(), service)) {
        throw const MediaOutboxException('owner-unavailable');
      }
      _bindMediaTimeline();
      if (photo != null) _seedSelectedMediaPreview(txid, photo);
      final timeline = controller;
      if (timeline != null) {
        timeline.projectPreparingMedia(
            txid: txid, kind: RoomMessageKind.image, mimeType: mime);
      } else {
        _earlyPhotos[txid] = RoomMessageViewModel(
            id: txid,
            transactionId: txid,
            senderId: roomInfo.currentUserId!,
            text: '[图片消息]',
            kind: RoomMessageKind.image,
            mimeType: mime,
            isOwn: true,
            timestamp: DateTime.now(),
            deliveryState: RoomDeliveryState.sending);
        _timelineRevision.value++;
      }
      final ready = widget.dispatchReady;
      final release = service.holdForeground(txid);
      late final MediaOutboxTask task;
      try {
        task = photo != null
            ? await _persistGallery(service, txid, photo, roomInfo.id)
            : await service.persistFile(
                txid: txid,
                roomId: roomInfo.id,
                source: camera!,
                mimeType: mime,
                filename: '拍摄.jpg');
      } finally {
        release();
      }
      if (_roomOwnerActive() && controller == null) {
        _earlyPhotoTasks[txid] = task;
        _timelineRevision.value++;
      }
      // A recovery scan during persistence may have skipped the held row.
      // An already ongoing attempt joins by txid, never a second upload.
      if ((ready?.value ?? true) &&
          service.active &&
          identical(service, MediaOutboxRecoveryService.shared)) {
        unawaited(
            service.dispatch(task).then<void>((_) {}, onError: (Object _) {
          // The durable task carries retry state and the failure reason.
        }));
      }
    } catch (error) {
      if (!_roomOwnerActive()) return;
      controller?.failPreparingMedia(txid);
      final early = _earlyPhotos[txid];
      if (early != null) {
        _earlyPhotos[txid] =
            early.copyWith(deliveryState: RoomDeliveryState.failed);
        _timelineRevision.value++;
      }
      _showMediaMessage(error is MediaOutboxException
          ? error.userMessage
          : '图片无法保存到本机，请重新选择');
    }
  }

  Future<MediaOutboxTask> _persistGallery(MediaOutboxRecoveryService service,
          String txid, GalleryPhoto photo, String targetRoomId) =>
      service.persistPreparedBytes(
          txid: txid,
          roomId: targetRoomId,
          mimeType: photo.isVideo ? 'video/mp4' : photo.mimeType,
          filename: photo.isVideo ? 'video.mp4' : 'image',
          prepared: photo.isVideo,
          load: () => sharedMediaTransferBudget.run(
                  mediaUploadPlan(maxGalleryImageBytes,
                      mimeType: photo.isVideo ? 'video/mp4' : photo.mimeType),
                  () async {
                if (photo.isVideo) return photo.compressedBytes();
                if ((await photo.originalSizeBytes?.call() ?? 0) >
                    maxGalleryImageBytes) {
                  throw const MediaTooLargeException(maxGalleryImageBytes);
                }
                final bytes = await photo.originalBytes();
                if (bytes.isEmpty || bytes.length > maxGalleryImageBytes) {
                  throw const MediaTooLargeException(maxGalleryImageBytes);
                }
                return bytes;
              }));

  Future<String> _sendDurableGallery(
      String txid, GalleryPhoto photo, String targetRoomId) async {
    final service = _requireMediaOutbox();
    final release = service.holdForeground(txid);
    try {
      final task = await _persistGallery(service, txid, photo, targetRoomId);
      // The large resolver result is no longer retained by this queue closure.
      return await _enqueueMedia(() => service.dispatch(task, userRetry: true));
    } on MediaOutboxException catch (error) {
      if (mounted && !_disposing) _showMediaMessage(error.userMessage);
      rethrow;
    } finally {
      release();
    }
  }

  MediaOutboxRecoveryService _requireMediaOutbox() {
    final service = MediaOutboxRecoveryService.shared;
    if (service == null ||
        !service.active ||
        widget.roomLease.canceled ||
        service.store.owner.accountId != roomInfo.currentUserId) {
      throw const MediaOutboxException('owner-unavailable');
    }
    return service;
  }

  Future<String> _sendDurableFile(String txid, File original,
      {required String targetRoomId,
      required String mimeType,
      required String filename,
      Duration? duration}) async {
    final service = _requireMediaOutbox();
    final release = service.holdForeground(txid);
    try {
      final task = await service.persistFile(
          txid: txid,
          roomId: targetRoomId,
          source: original,
          mimeType: mimeType,
          filename: filename,
          durationMs: duration?.inMilliseconds);
      return await _enqueueMedia(() => service.dispatch(task, userRetry: true));
    } on MediaOutboxException catch (error) {
      if (mounted && !_disposing) _showMediaMessage(error.userMessage);
      rethrow;
    } finally {
      release();
    }
  }

  Future<String> _enqueueMedia(Future<String> Function() send) {
    final task = _outgoingMediaQueue.then((_) async {
      try {
        return await send();
      } on GroupVideoTooLargeException catch (error) {
        if (mounted && !_disposing) _showMediaMessage(error.toString());
        rethrow;
      } on VideoCompressionException catch (error) {
        if (mounted && !_disposing) _showMediaMessage(error.toString());
        rethrow;
      } on MediaTransferLimitException catch (error) {
        if (mounted && !_disposing) _showMediaMessage(error.toString());
        rethrow;
      } on MediaOutboxException catch (error) {
        if (mounted && !_disposing) _showMediaMessage(error.userMessage);
        rethrow;
      }
    });
    _outgoingMediaQueue =
        task.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return task;
  }

  /// Camera completion admits the controlled capture before compression. The
  /// account owner continues preparation after this page is left.
  Future<void> _startVideoCapture() async {
    if (!await _prepareNewDirectOperation()) return;
    if (_capturingVideo) return;
    final matrix = widget.roomLease;
    final targetRoomId = roomInfo.id;
    final timeline = controller;
    final service = MediaMessageService(matrix, isGroup: isGroup);
    setState(() => _capturingVideo = true);
    String? capturePath;
    var admitted = false;
    PerformanceTrace? videoTrace;
    try {
      capturePath = await service.captureVideoToFile();
      if (capturePath == null ||
          !mounted ||
          _disposing ||
          !identical(widget.roomLease, matrix)) {
        return;
      }
      _dismissComposerExtensions();
      final capture = File(capturePath);
      if (PerformanceTraceRecorder.instance.diagnosticsEnabled) {
        videoTrace = PerformanceTrace.start(
            operation: PerformanceOperationType.videoPrepare)
          ..mark(PerformanceStage.videoSelected);
      }
      timeline?.beginLocalSend();
      await matrix.enqueueVideoFile(
        jobId: 'capture-video-${DateTime.now().microsecondsSinceEpoch}',
        video: MatrixOutgoingVideoFile(
          id: capturePath,
          source: capture,
          filename: capture.uri.pathSegments.last,
          body: '[视频消息]',
          deleteSourceWhenDone: true,
          performanceTrace: videoTrace,
        ),
        targetRoomIds: [targetRoomId],
      );
      admitted = true;
      // The pre-enqueue intent selected latest. Do not override a gesture made
      // while admission was pending.
      if (mounted && !_disposing && identical(widget.roomLease, matrix)) {
        _showMediaMessage('正在发送');
      }
    } on SystemCameraException catch (error) {
      if (mounted &&
          !_disposing &&
          identical(widget.roomLease, matrix) &&
          !matrix.canceled) {
        _showMediaMessage(error.userMessage);
      }
    } on GroupVideoTooLargeException catch (error) {
      videoTrace?.finish(result: PerformanceResult.rejected);
      if (mounted &&
          !_disposing &&
          identical(widget.roomLease, matrix) &&
          !matrix.canceled) {
        _showMediaMessage(error.toString());
      }
    } on VideoCompressionException catch (error) {
      videoTrace?.finish(result: PerformanceResult.failed);
      if (mounted &&
          !_disposing &&
          identical(widget.roomLease, matrix) &&
          !matrix.canceled) {
        _showMediaMessage(error.toString());
      }
    } catch (_) {
      videoTrace?.finish(result: PerformanceResult.failed);
      if (mounted &&
          !_disposing &&
          identical(widget.roomLease, matrix) &&
          !matrix.canceled) {
        _showMediaMessage('视频准备失败，请重试');
      }
    } finally {
      if (!admitted && videoTrace != null && !videoTrace.isFinished) {
        videoTrace.finish(result: PerformanceResult.cancelled);
      }
      // Covers navigation away while the system camera is still returning.
      try {
        if (!admitted && capturePath != null) {
          final capture = File(capturePath);
          if (await capture.exists()) await capture.delete();
        }
      } finally {
        await service.dispose();
        if (mounted && !_disposing) {
          setState(() {
            _capturingVideo = false;
          });
        }
      }
    }
  }

  void _showMediaMessage(String message) {
    mediaMessageTimer?.cancel();
    setState(() {
      mediaMessage = message;
      mediaMessageVisible = true;
    });
    mediaMessageTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => mediaMessageVisible = false);
      mediaMessageTimer = Timer(const Duration(milliseconds: 500), () {
        if (mounted) setState(() => mediaMessage = null);
      });
    });
  }

  void _dismissComposerExtensions() {
    if (inputFocusNode.hasFocus) {
      _keyboardProbe?.request(PerformanceKeyboardDirection.hide);
    }
    FocusManager.instance.primaryFocus?.unfocus();
    if (composerPanel != ComposerPanel.none) {
      setState(() => composerPanel = ComposerPanel.none);
    }
  }

  void _togglePanel(ComposerPanel panel) {
    if (!_canDispatch && (panel != ComposerPanel.more || !_canQueueContent)) {
      return;
    }
    if (inputFocusNode.hasFocus) {
      _keyboardProbe?.request(PerformanceKeyboardDirection.hide);
    }
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      composerPanel = composerPanel == panel ? ComposerPanel.none : panel;
    });
  }

  /// emoji 面板展开时点击输入框：收起面板并聚焦输入框弹出键盘。
  /// 面板收回与键盘弹出同一帧处理，避免相互遮挡与二次跳动；
  /// 点击输入框以外的区域不经过本回调，面板保持原逻辑。
  void _dismissEmojiPanelForInput() {
    _keyboardProbe?.request(PerformanceKeyboardDirection.show);
    if (composerPanel != ComposerPanel.emoji) return;
    setState(() => composerPanel = ComposerPanel.none);
    inputFocusNode.requestFocus();
  }

  void _toggleVoice() {
    if (!_canDispatch) {
      unawaited(_showError('连接恢复并验证后可发送语音'));
      return;
    }
    if (inputFocusNode.hasFocus) {
      _keyboardProbe?.request(PerformanceKeyboardDirection.hide);
    }
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      composerPanel = composerPanel == ComposerPanel.voice
          ? ComposerPanel.none
          : ComposerPanel.voice;
    });
  }

  String get _voicePath =>
      '${Directory.systemTemp.path}${Platform.pathSeparator}'
      'liuhetong-voice-${DateTime.now().microsecondsSinceEpoch}.m4a';

  Future<void> _onVoiceStart() async {
    if (callAudioActivity.value) {
      _showMediaMessage('通话中暂时不能录制语音');
      throw StateError('Call owns audio');
    }
    _startingVoice = true;
    _voiceStartCancelled = false;
    if (!await _prepareNewDirectOperation() ||
        _voiceStartCancelled ||
        !mounted ||
        _disposing) {
      _startingVoice = false;
      return;
    }
    final service = MediaMessageService(
      widget.roomLease,
    );
    try {
      await _voicePlayback?.stopAll();
      await service.startVoiceRecording(_voicePath);
      if (!mounted ||
          _disposing ||
          _voiceStartCancelled ||
          callAudioActivity.value) {
        await service.cancelVoiceRecording();
        throw StateError('Recording interrupted');
      }
    } catch (_) {
      _startingVoice = false;
      await service.dispose();
      // 麦克风不可用是语音无声的常见根因：用对话框强提示，避免用户
      // 只看到一闪而过的 toast 而以为“按住说话没有反应”。
      if (mounted && !callAudioActivity.value && !_disposing) {
        unawaited(showCupertinoDialog<void>(
          context: context,
          builder: (dialogContext) => CupertinoAlertDialog(
            title: const Text('无法访问麦克风'),
            content: const Text('请在系统设置中允许畅聊使用麦克风，然后重新按住说话。'),
            actions: [
              CupertinoDialogAction(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('知道了'),
              ),
            ],
          ),
        ));
      }
      rethrow;
    }
    voiceService = service;
    _startingVoice = false;
    _voiceStartedAt = DateTime.now();
    // 并行开启语音识别：松手“转文字”时取回识别文本（不可用时静默降级）。
    unawaited(voiceTranscriber.start());
    _voiceElapsed = Duration.zero;
    _voiceTicker?.cancel();
    _voiceTicker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {
        _voiceElapsed = DateTime.now().difference(_voiceStartedAt!);
      });
    });
    // 微信语义：最长 60 秒，到点自动停止并按正常松开发送。
    _voiceMaxTimer = Timer(const Duration(seconds: 60), () {
      unawaited(_finishVoice(send: true));
    });
  }

  Future<void> _onVoiceStop(Duration elapsed) => _finishVoice(send: true);

  bool _startingVoice = false;
  bool _voiceStartCancelled = false;
  bool get _canPlayVoice =>
      !callAudioActivity.value && !_startingVoice && voiceService == null;

  void _handleCallAudioActivity() {
    MaintenanceActivity.instance.setInteractive(
        _maintenanceReason('call'), !_disposing && callAudioActivity.value);
    if (!callAudioActivity.value || _disposing) return;
    if (_startingVoice) _voiceStartCancelled = true;
    unawaited(_voicePlayback?.stopAll().catchError((Object _) {}));
    if (voiceService != null) {
      unawaited(_finishVoice(send: false).catchError((Object _) {}));
    }
  }

  Future<void> _toggleVoiceMessage(RoomMessageViewModel message) async {
    if (!_canDispatch) return;
    if (!_canPlayVoice) {
      _showMediaMessage('通话或录音中暂时不能播放语音');
      return;
    }
    await voicePlayback.toggle(message);
    if (mounted && !_disposing && voicePlayback.hasFailed(message.id)) {
      _showMediaMessage('语音播放失败，点击语音重试');
    }
  }

  Future<void> _onVoiceCancel(VoiceArmedTarget target) async {
    if (target != VoiceArmedTarget.text) {
      await _finishVoice(send: false);
      return;
    }
    final service = voiceService;
    voiceService = null;
    final elapsed =
        DateTime.now().difference(_voiceStartedAt ?? DateTime.now());
    _clearVoiceOverlay();
    if (service == null) return;
    final recognized = voiceTranscriber.stop();
    try {
      final path = await service.stopVoiceRecordingForPreview();
      final text = (await recognized).trim();
      if (!mounted) return;
      if (text.isNotEmpty) {
        unawaited(service.deleteVoiceFile(path));
        await controller?.sendText(text);
      } else if (elapsed >= const Duration(seconds: 1)) {
        await _sendVoicePath(service, path, elapsed);
      } else {
        await service.deleteVoiceFile(path);
      }
    } catch (_) {
      if (mounted) _showMediaMessage('语音处理失败，请重试');
    } finally {
      await service.dispose();
    }
  }

  void _clearVoiceOverlay() {
    _cancelVoiceTimers();
    if (!mounted || _disposing) return;
    setState(() {
      _voiceElapsed = Duration.zero;
      voiceRecording.discard();
    });
  }

  Future<void> _sendVoicePath(
      MediaMessageService service, String path, Duration elapsed) async {
    await controller?.sendText(
      '[语音消息]',
      kind: RoomMessageKind.voice,
      mimeType: 'audio/aac',
      voiceDuration: elapsed,
      send: (txid) async {
        final eventId = await _sendDurableFile(txid, File(path),
            targetRoomId: roomInfo.id,
            mimeType: 'audio/aac',
            filename: '语音.aac',
            duration: elapsed);
        await service.deleteVoiceFile(path);
        return eventId;
      },
    );
  }

  void _cancelVoiceTimers() {
    _voiceMaxTimer?.cancel();
    _voiceMaxTimer = null;
    _voiceTicker?.cancel();
    _voiceTicker = null;
  }

  Future<void> _finishVoice({required bool send}) async {
    final service = voiceService;
    voiceService = null;
    final elapsed = voiceRecording.duration ??
        DateTime.now().difference(_voiceStartedAt ?? DateTime.now());
    _clearVoiceOverlay();
    unawaited(voiceTranscriber.stop());
    if (service == null) return;
    try {
      if (send) {
        final path = await service.stopVoiceRecordingForPreview();
        if (elapsed >= const Duration(seconds: 1) && mounted) {
          await _sendVoicePath(service, path, elapsed);
        } else {
          await service.deleteVoiceFile(path);
        }
      } else {
        await service.cancelVoiceRecording();
      }
    } catch (_) {
      if (mounted) _showMediaMessage('语音处理失败，请重试');
    } finally {
      await service.dispose();
    }
  }

  Future<void> _handleMoreAction(ChatMoreAction action) async {
    if (!_canDispatch &&
        (action != ChatMoreAction.image && action != ChatMoreAction.camera ||
            !_canQueueContent)) {
      return;
    }
    setState(() => composerPanel = ComposerPanel.none);
    switch (action) {
      case ChatMoreAction.image:
        await _sendMedia(image: true);
      case ChatMoreAction.camera:
        await _captureAndSendImage();
      case ChatMoreAction.file:
        await _sendMedia(image: false);
      case ChatMoreAction.redPacket:
        await _showRedPacket();
      case ChatMoreAction.transfer:
        await _showTransfer();
      case ChatMoreAction.voiceCall:
        if (peer != null) await widget.onVoice?.call(peer!);
      case ChatMoreAction.videoCall:
        if (peer != null) await widget.onVideo?.call(peer!);
    }
  }

  Future<void> _showRedPacket() async {
    final apiEpoch = widget.api.sessionEpoch;
    final timeline = controller;
    if (timeline == null) return;
    if (!isGroup && peer == null) {
      await _showError('好友资料尚未加载，暂时无法发送定向红包');
      return;
    }
    int? groupMemberCount;
    if (isGroup) {
      try {
        groupMemberCount = await _refreshJoinedMemberCountForRedPacket();
      } catch (_) {
        if (mounted) await _showError('无法确认群成员人数，请稍后重试');
        return;
      }
    }
    if (!mounted ||
        widget.roomLease.canceled ||
        widget.api.sessionEpoch != apiEpoch) {
      return;
    }
    List<ChatRoomMember> members() => chatRoomMembersFor(
          members: _joinedMembers,
          currentUserId: roomInfo.currentUserId,
          contactsByMatrixId: _identityCache.contactsByMatrixId,
        );
    final payment = await _preparePayment();
    if (payment == null) return;
    if (!mounted ||
        widget.roomLease.canceled ||
        widget.api.sessionEpoch != apiEpoch) {
      payment.clear();
      return;
    }
    final redPacketController = ChatRedPacketController(
      business: BusinessChatRedPacketGateway(widget.api, payment: payment),
      references: TimelineRedPacketReferenceGateway(timeline),
      roomId: isGroup ? roomInfo.id : null,
      recipientId: isGroup ? null : peer!.userId,
      recipientMatrixId: isGroup ? null : peer!.matrixUserId,
      joinedMemberCount: groupMemberCount,
      refreshJoinedMemberCount: isGroup
          ? () async {
              if (!mounted ||
                  widget.roomLease.canceled ||
                  widget.api.sessionEpoch != apiEpoch) {
                throw StateError('群成员状态已失效');
              }
              return _refreshJoinedMemberCountForRedPacket();
            }
          : null,
    );
    try {
      await Navigator.push<void>(
        context,
        MotionPageRoute(
          builder: (pageContext) => ListenableBuilder(
            listenable: _identityCache,
            builder: (context, child) => ChatRedPacketSheet(
              controller: redPacketController,
              isGroup: isGroup,
              support: BusinessChatRedPacketSupport(widget.api),
              members: members(),
              // 非好友群成员没有本地业务身份，必须提供实时查询入口，
              // 否则选择后只能弹「无法确认红包账号」。
              resolveBusinessUser:
                  isGroup ? widget.api.lookupUserByMatrixId : null,
              avatarMedia: widget.roomLease,
              onSent: () => Navigator.pop(pageContext),
            ),
          ),
        ),
      );
    } finally {
      redPacketController.dispose();
      payment.clear();
    }
  }

  Future<void> _showTransfer() async {
    final timeline = controller;
    if (timeline == null) return;
    // Direct chats preselect the peer; group chats and chats without a
    // loaded profile require picking a specific user inside the sheet.
    final hasPeer = !isGroup && peer != null;
    final payment = await _preparePayment();
    if (payment == null || !mounted) return;
    // 群聊收款人必须实时来自当前房间成员；加载失败时降级为空列表，
    // 由弹层提示“群成员尚未加载”，绝不回退到通讯录（否则会出现非群成员）。
    var groupMembers = const <GroupMemberIdentity>[];
    if (isGroup) {
      try {
        groupMembers = await _liveGroupMemberIdentities();
      } catch (_) {
        groupMembers = const <GroupMemberIdentity>[];
      }
      if (!mounted) {
        payment.clear();
        return;
      }
    }
    final transferController = ChatTransferController(
      business: BusinessChatTransferGateway(widget.api, payment: payment),
      references: TimelineChatTransferReferenceGateway(timeline),
    );
    await Navigator.push<void>(
      context,
      MotionPageRoute(
        builder: (pageContext) => ChatTransferSheet(
          controller: transferController,
          isGroup: isGroup,
          peerId: hasPeer ? peer!.userId : null,
          peerName: hasPeer ? peer!.displayName : null,
          peerAvatarUrl: hasPeer ? peer!.avatarUrl : null,
          peerMatrixUserId: hasPeer ? peer!.matrixUserId : null,
          balanceSource: BusinessChatTransferBalanceSource(widget.api),
          groupMembers: isGroup ? groupMembers : null,
          resolveBusinessUser: isGroup ? widget.api.lookupUserByMatrixId : null,
          avatarMedia: widget.roomLease,
          // 私聊对端资料未就绪时才允许从通讯录选择；群聊永不使用通讯录。
          contactsSource:
              isGroup ? null : BusinessChatTransferContactsSource(widget.api),
          onSent: () => Navigator.pop(pageContext),
        ),
      ),
    );
    transferController.dispose();
    payment.clear();
  }

  void _insertEmoji(String selected) {
    final selection = input.selection;
    final start = selection.isValid ? selection.start : input.text.length;
    final end = selection.isValid ? selection.end : input.text.length;
    input.value = TextEditingValue(
      text: input.text.replaceRange(start, end, selected),
      selection: TextSelection.collapsed(offset: start + selected.length),
    );
  }

  Future<void> _showError(String message) => showCupertinoDialog<void>(
        context: context,
        builder: (dialogContext) => CupertinoAlertDialog(
          title: const Text('操作失败'),
          content: Text(message),
          actions: [
            CupertinoDialogAction(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('知道了'),
            ),
          ],
        ),
      );

  ContactDetails? get _directDetailsContact {
    if (roomInfo.directIdentityConflict) return null;
    final id = roomInfo.directPeerId;
    if (id == null) return peer;
    return contactsByMatrixId[id] ?? (peer?.matrixUserId == id ? peer : null);
  }

  bool get _canOpenDetails => isGroup
      ? _canDispatch
      : _roomOwnerActive() && (_canDispatch || _directDetailsContact != null);

  Future<void> _openContact(ContactDetails contact) async {
    if (!_canOpenDetails) return;
    final localOnly = !_canDispatch;
    if (localOnly && _directDetailsContact?.userId != contact.userId) return;
    await Navigator.push<bool>(
      context,
      MotionPageRoute(
        builder: (_) => localOnly
            ? CachedContactProfilePage(contact: contact)
            : ContactProfilePage(
                api: widget.api,
                identityCache: _identityCache,
                initialContact: contact,
                onMessage: widget.onMessage,
                onVoice: widget.onVoice,
                onVideo: widget.onVideo,
                onContactUpdated: (updated) =>
                    _identityCache.applyUpdatedContact(updated.toSummary()),
                onContactDeleted: _identityCache.removeContact,
              ),
      ),
    );
  }

  Future<void> _openConversationDetails() async {
    if (!_canOpenDetails) return;
    if (isGroup) {
      final infoController = GroupChatInfoController(
        widget.roomLease.openGroupChatInfoGateway(),
        submitOwnershipTransfer: (targetMatrixUserId) => widget.api
            .requestGroupOwnershipTransfer(roomInfo.id, targetMatrixUserId),
        loadOwnershipTransfers: () async {
          final intents = await widget.api.transferIntents(roomInfo.id);
          if (!intents.any(
              (entry) => !{'COMPLETED', 'FAILED'}.contains(entry['stage']))) {
            return intents;
          }
          String ownerId = '';
          try {
            final owner = await widget.api
                .getJson('/groups/${Uri.encodeComponent(roomInfo.id)}/owner');
            ownerId = owner['owner_matrix_id']?.toString() ?? '';
          } catch (_) {
            /* Unknown business owner must not fall back to Matrix promotion. */
          }
          return [
            for (final intent in intents)
              {
                ...intent,
                if (!{'COMPLETED', 'FAILED'}.contains(intent['stage']))
                  'expected_old_owner_matrix_id': ownerId,
              }
          ];
        },
        // BUG1：添加成员与建群共用服务端授权自动入群（操作者校验 +
        // invite 配对 + auto_allow 分流在服务端完成）。
        serverAutoJoin: (roomId, inviteeUserIds) async {
          try {
            final response = await widget.api.requestServerGroupAutoJoin(
              roomId: roomId,
              inviteeUserIds: inviteeUserIds,
            );
            return GroupAutoJoinOutcome.fromJson(response);
          } catch (_) {
            return null; // 邀请已成立；自动加入失败留给对方确认。
          }
        },
      )..bindMembershipChanges(
          widget.roomLease.groupDetailsChanges,
          roomId: roomInfo.id,
        );
      // The account-scoped identity repository already owns hydration,
      // throttling and invalidation. Navigation must not await the network.
      unawaited(_identityCache.refreshContactsQuietly());
      await Navigator.push<void>(
        context,
        MotionPageRoute(
          builder: (_) => GroupChatInfoPage(
            avatarMedia: widget.roomLease,
            api: widget.api,
            controller: infoController,
            identityCache: _identityCache,
            onAddMember: () => _openGroupMemberPicker(infoController),
            onSearchHistory: () => _trackAction(_openHistorySearch),
            onClearLocalHistory: () => _trackAction(_clearLocalHistory),
            onMemberTap: (member) => openGroupMemberProfile(
              context,
              api: widget.api,
              lookupByMatrixId: widget.api.lookupUserByMatrixId,
              identityCache: _identityCache,
              contactActions: ContactActions(
                onMessage: widget.onMessage,
                onVoice: widget.onVoice,
                onVideo: widget.onVideo,
              ),
              member: member,
              selfMatrixUserId: roomInfo.currentUserId,
              friendContact:
                  _identityCache.contactsByMatrixId[member.matrixUserId],
              onOpenFriendContact: _openContact,
            ),
            onLeft: () {
              Navigator.pop(context);
              Navigator.pop(context);
            },
          ),
        ),
      );
      infoController.dispose();
      return;
    }
    final contact = _directDetailsContact;
    if (!_canDispatch) {
      if (contact != null) await _openContact(contact);
      return;
    }
    final mappedPeerId = roomInfo.directPeerId ?? contact?.matrixUserId;
    MatrixRoomMemberSnapshot? member;
    for (final participant in roomInfo.members) {
      if (participant.id != roomInfo.currentUserId &&
          (mappedPeerId == null || participant.id == mappedPeerId)) {
        member = participant;
        break;
      }
    }
    final peerId = mappedPeerId ?? member?.id;
    if (peerId == null) {
      _showMediaMessage('好友资料正在同步，请稍后重试');
      return;
    }
    final peerName =
        contact?.displayName ?? member?.displayName ?? localPart(peerId);
    final avatarUrl = contact?.avatarUrl ?? member?.avatarUri?.toString();
    await Navigator.push<void>(
      context,
      MotionPageRoute(
        builder: (_) => DirectChatInfoPage(
          supportIdentities: _supportIdentities,
          // 规格§八：头像点击 → APP 好友资料页（非 Matrix Profile）。
          onTapPerson: (matrixUserId) =>
              unawaited(_openPeerProfile(matrixUserId)),

          peerName: peerName,
          peerId: peerId,
          avatarMedia: widget.roomLease,
          peerAvatarUrl: avatarUrl,
          preference: roomInfo.preference,
          // BUG-16：聊天信息页的「添加」携带对端账号进入发起群聊。
          onAddMember: () {
            final withPeer = widget.onCreateGroupWithPeer;
            if (withPeer != null) {
              withPeer(peerId);
            } else {
              widget.onCreateGroup();
            }
          },
          onSearchHistory: () => _trackAction(_openHistorySearch),
          onClearLocalHistory: () => _trackAction(_clearLocalHistory),
          onPreferenceChanged: (preference) =>
              widget.roomLease.updateConversationPreference(preference),
        ),
      ),
    );
  }

  Future<void> _openGroupMemberPicker(
    GroupChatInfoController infoController,
  ) async {
    try {
      final contacts = await widget.api.listContacts();
      if (!mounted) return;
      final existing = infoController.state.snapshot?.members
              .map((member) => member.matrixUserId)
              .toSet() ??
          <String>{};
      await Navigator.push<void>(
        context,
        MotionPageRoute(
          builder: (_) => GroupMemberPickerPage(
            contacts: contacts,
            identityCache: _identityCache,
            existingMemberIds: existing,
            onInvite: (matrixUserId, businessUserId) => infoController
                .invite(matrixUserId, businessUserId: businessUserId),
          ),
        ),
      );
    } catch (_) {
      if (!mounted) return;
      await showCupertinoDialog<void>(
        context: context,
        builder: (dialogContext) => CupertinoAlertDialog(
          title: const Text('无法添加群成员'),
          content: const Text('通讯录加载失败，请检查网络后重试。'),
          actions: [
            CupertinoDialogAction(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('知道了'),
            ),
          ],
        ),
      );
    }
  }

  void _openHistorySearch() {
    _cancelPendingTimelineWindowShift();
    final roomRoute = ModalRoute.of(context);
    final navigator = Navigator.of(context);
    Future<void> returnToRoom() async {
      if (roomRoute == null) return;
      final leaving = <Future<dynamic>>[];
      navigator.popUntil((route) {
        if (route == roomRoute) return true;
        if (route is TransitionRoute<dynamic>) leaving.add(route.completed);
        return false;
      });
      await Future.wait(leaving);
    }

    // R5 修复：改用新 ChatSearchPage（默认空态+组合筛选+拼音成员+
    // 安全高亮+稳定分页），替换旧 GroupChatHistorySearchPage。
    var searchOpen = true;
    String? pendingSelection;
    void cancelSelection() {
      if (pendingSelection == null) return;
      pendingSelection = null;
      controller?.cancelPendingEventLookup();
    }

    RoomHistoryDayLocation? resolvedDateLocation;
    final searchResultVisibility = LocalSearchResultVisibility();
    bool searchResultHidden(
            String sourceRoomId, String eventId, DateTime timestamp) =>
        !widget.roomLease.canSearchHistorySource(sourceRoomId) ||
        (hiddenEvents?.isEventHidden(sourceRoomId, eventId,
                eventTimestamp: timestamp) ??
            false);
    final mediaResolver = SearchMediaResolver(
      sourceOf: searchResultVisibility.sourceRoomId,
      isActive: () => mounted && searchOpen && !widget.roomLease.canceled,
      isVisible: (id) =>
          searchResultVisibility.isVisible(id, isHidden: searchResultHidden) &&
          !(controller?.findMessage(id)?.isRecalled ?? false),
      hintSource: widget.roomLease.hintLogicalEventSource,
      lookup: (id) async => controller?.lookupReplyMessage(id),
    );
    Future<Uint8List?> loadSearchPreview(
        String id, SearchMediaDemand demand) async {
      final generation = mediaResolver.generation;
      final message = await mediaResolver.resolve(id, demand: demand);
      if (message == null || !demand.isActive) return null;
      final bytes = message.kind == RoomMessageKind.video
          ? await _loadVideoPoster(id)
          : await _loadImagePreview(message);
      if (generation != mediaResolver.generation ||
          !demand.isActive ||
          !mediaResolver.allows(id)) {
        return null;
      }
      return bytes;
    }

    Future<void> openSearchMedia(String id) async {
      final generation = mediaResolver.generation;
      final source = searchResultVisibility.sourceRoomId(id);
      bool access() =>
          generation == mediaResolver.generation &&
          source == searchResultVisibility.sourceRoomId(id) &&
          mediaResolver.allows(id);
      try {
        final message = await mediaResolver.resolve(id);
        if (message == null || !access()) return;
        if (message.kind == RoomMessageKind.video) {
          await _openVideoViewer(message, searchAccess: access);
        } else {
          await _openImageViewerWithForward(message, searchAccess: access);
        }
      } catch (_) {
        if (access()) _showMediaMessage('媒体加载失败，请重试');
      }
    }

    final searchBudget = MatrixSearchSnapshotBudget();
    final historySearch = LocalRoomHistorySearch(
      roomIds: () => widget.roomLease.localHistorySearchRoomIds,
      readPage: widget.roomLease.readLocalSearchPage,
      openIds: (sourceRoomId) => widget.roomLease
          .openLocalSearchIds(sourceRoomId, budget: searchBudget),
      readByIds: widget.roomLease.readLocalSearchByIds,
      recentFragmentRows: widget.roomLease.recentLocalSearchRows,
      visibleEventIds: () {
        final timeline = _logicalTimeline;
        final roomRows = controller?.messages ?? const <RoomMessageViewModel>[];
        final ids = <String, List<String>>{};
        for (final row in roomRows.reversed.take(40)) {
          final source = timeline is RoomEventSourceCapability
              ? (timeline as RoomEventSourceCapability).sourceRoomId(row.id)
              : roomInfo.id;
          if (source != null) (ids[source] ??= []).add(row.id);
        }
        return ids;
      },
      snapshot: widget.roomLease.localHistorySnapshot,
      sourceRevision: () => widget.roomLease.localHistorySearchRevision,
      onResult: searchResultVisibility.remember,
      project: (sourceRoomId, item) {
        final visible = visibleLocalSearchRow(
          sourceRoomId: sourceRoomId,
          row: item,
          isHidden: searchResultHidden,
        );
        if (visible == null ||
            (controller?.findMessage(item.eventId)?.isRecalled ?? false)) {
          return null;
        }
        return visible;
      },
    );
    Future<ChatSearchSlice> searchBatch(ChatSearchFilters filters,
        {ChatSearchCursor? cursor, int limit = 50}) async {
      if (!mounted || !searchOpen) throw const HistorySearchCancelled();
      return traceChatOperation(
          stage: ChatDiagnosticStage.historySearch,
          isCancellation: (error) => error is HistorySearchCancelled,
          operation: () =>
              historySearch.search(filters, cursor: cursor, limit: limit));
    }

    void closeSearch() {
      if (!searchOpen) return;
      searchOpen = false;
      cancelSelection();
      mediaResolver.invalidate();
      controller?.cancelPendingDateLookup();
      historySearch.cancel();
      searchResultVisibility.clear();
    }

    // 群聊成员目录（统一拼音排序/过滤服务——R5/R12）。
    List<MemberDirectoryEntry> memberEntries() => <MemberDirectoryEntry>[
          for (final member in _joinedMembers)
            MemberDirectoryEntry(
              userId: member.id,
              remark: contactsByMatrixId[member.id]?.remark,
              nickname:
                  contactsByMatrixId[member.id]?.nickname ?? member.displayName,
              username: contactsByMatrixId[member.id]?.username ??
                  localPart(member.id),
            ),
        ];
    // Task A：月历日期 metadata 来自 RoomHistoryDayIndex（只读日期状态），
    // 不再从时间线正文投影；最早月份缺失时保持 null，绝不伪造 1970。
    // The complete local snapshot determines days; a partial live timeline
    // cannot clamp older retained-device history out of calendar navigation.
    const CalendarMonth? earliestMonth = null;
    final latestMonth = CalendarMonth.of(DateTime.now());

    Navigator.push<void>(
      context,
      MotionPageRoute(
        builder: (searchContext) => ChatSearchPage(
          isGroup: isGroup,
          identityChanges: _identityCache,
          historyChanges: widget.roomLease.localHistoryChanges,
          ordinaryAppends: widget.roomLease.localHistoryAppends,
          calendarChanges: widget.roomLease.localHistoryCalendarChanges,
          senderDisplayName: (id) => _identityCache
              .resolveIdentity(
                matrixUserId: id,
                displayName: _member(id).displayName,
              )
              .displayName,
          search: (filters, {cursor, limit = 50}) async =>
              (await searchBatch(filters, cursor: cursor, limit: limit)).items,
          searchBatch: searchBatch,
          // Task A：月历只读日期 metadata（有界月查询），正文/媒体不参与。
          earliestMonth: earliestMonth,
          latestMonth: latestMonth,
          loadCalendarMonth: (month) async {
            if (!mounted || !searchOpen) {
              throw const HistorySearchCancelled();
            }
            return widget.roomLease.loadLocalHistoryMonthDays(month);
          },
          onCancelCalendarMonthLookup: () => controller?.cancelMonthLookup(),
          onCalendarClosed: () => controller?.cancelPendingDateLookup(),
          onSearchInvalidated: () {
            cancelSelection();
            mediaResolver.invalidate();
            searchResultVisibility.clear();
            historySearch.cancel();
          },
          memberEntries: const [],
          liveMemberEntries: memberEntries,
          memberAvatarBuilder: (context, entry) {
            final identity = _identityCache.resolveIdentity(
                matrixUserId: entry.userId, displayName: entry.displayName);
            return MatrixUserAvatar(
              avatarMedia: widget.roomLease,
              nickname: identity.displayName,
              fallbackSeed: identity.cacheKey,
              matrixAvatarUri: identity.avatarIsKnown
                  ? null
                  : _member(entry.userId).avatarUri,
              fallbackAvatarUrl: identity.avatarUrl,
              diagnosticSource: 'search-member-picker',
              size: 36,
            );
          },
          mediaThumbnailBuilder: (context, message) {
            // 安全不变量：普通媒体网格永远不得触碰闪照 loader
            // （闪照在搜索投影里已无 media 分类/hasMedia=false）。
            if (!MediaMessageAccessPolicy.forMessage(
                    isFlashPhoto: message.isFlashPhoto)
                .includeInSearchMedia) {
              throw StateError(
                  'Flash photo must not use ordinary search media grid');
            }
            return _SearchMediaThumbnail(
              key: ValueKey((mediaResolver.generation, message.eventId)),
              load: (active) => loadSearchPreview(message.eventId, active),
              allowed: () => mediaResolver.allows(message.eventId),
            );
          },
          onOpenMedia: (eventId) => unawaited(openSearchMedia(eventId)),
          onJumpToMessage: (eventId) async {
            final sourceRoomId = searchResultVisibility.sourceRoomId(eventId);
            final selectedLease = widget.roomLease;
            bool current() =>
                searchOpen &&
                mounted &&
                !widget.roomLease.canceled &&
                searchContext.mounted &&
                ModalRoute.of(searchContext)?.isCurrent == true &&
                sourceRoomId == searchResultVisibility.sourceRoomId(eventId) &&
                searchResultVisibility.isVisible(eventId,
                    isHidden: searchResultHidden) &&
                !(controller?.findMessage(eventId)?.isRecalled ?? false);
            if (pendingSelection != null ||
                sourceRoomId == null ||
                !current()) {
              return;
            }
            pendingSelection = eventId;
            bool selected() => pendingSelection == eventId && current();
            bool roomCanReveal() {
              if (!mounted ||
                  !identical(widget.roomLease, selectedLease) ||
                  selectedLease.canceled ||
                  roomRoute?.isCurrent != true) {
                return false;
              }
              final target = controller?.findMessage(eventId);
              return target != null &&
                  !target.isRecalled &&
                  !searchResultHidden(sourceRoomId, eventId, target.timestamp);
            }

            try {
              await _scrollToMessage(eventId,
                  sourceRoomId: sourceRoomId,
                  roomTargetCurrent: roomCanReveal,
                  selectionCurrent: selected, onWindowReady: () async {
                if (!selected()) return false;
                pendingSelection = null;
                closeSearch();
                // The room becomes current when pop starts. Its real viewport
                // can resize until both the search and details overlays leave.
                await returnToRoom();
                return roomCanReveal();
              });
            } finally {
              if (pendingSelection == eventId) pendingSelection = null;
            }
          },
          onJumpToDate: (date) {
            final location = resolvedDateLocation;
            if (location == null || location.day != date) return;
            if (widget.roomLease.localAnchorForDay(date) != location.eventId) {
              return;
            }
            final sourceRoomId = widget.roomLease.localAnchorSourceForDay(date);
            if (sourceRoomId == null ||
                (hiddenEvents?.isHidden(sourceRoomId, location.eventId) ??
                    false) ||
                (controller?.findMessage(location.eventId)?.isRecalled ??
                    false)) {
              return;
            }
            closeSearch();
            unawaited(returnToRoom());
            unawaited(
                _scrollToMessage(location.eventId, sourceRoomId: sourceRoomId));
          },
          onDateLookup: (date) async {
            if (!mounted || !searchOpen) {
              throw const RoomHistoryLookupCancelled();
            }
            final anchor = widget.roomLease.localAnchorForDay(date);
            if (anchor == null) {
              return CalendarDateLookupResult.incomplete;
            }
            resolvedDateLocation =
                RoomHistoryDayLocation(eventId: anchor, day: date);
            return CalendarDateLookupResult.located;
          },
          onCancelDateLookup: () {
            controller?.cancelPendingDateLookup();
          },
        ),
      ),
    ).whenComplete(closeSearch);
  }

  /// 清空聊天记录（**软隐藏语义**）。
  ///
  /// 只写本机历史清除截止时间（cutoff）：Matrix 本地库里的事件**仍然存在**，
  /// 重新同步后可能再次出现。因此这里**绝不能**清理闪照 tombstone——否则
  /// 旧闪照会重新变成「未查看」并可再次打开（fail-open）。
  /// tombstone 的真实清理点是本地加密库被整体删除（
  /// `MatrixSdkE2eeClient.clearLocalChatData`）。
  Future<void> _clearLocalHistory() async {
    final store = hiddenEvents;
    if (store == null) return;
    final messages = controller?.allMessages ?? const <RoomMessageViewModel>[];
    var cutoff = DateTime.now();
    for (final message in messages) {
      if (message.timestamp.isAfter(cutoff)) cutoff = message.timestamp;
    }
    // 走「清空聊天记录」契约：只写本机历史清除截止时间。若误用
    // MatrixConversationMutation.delete 的删除信号，会话会从消息列表消失。
    await widget.roomLease.clearLocalHistory(
      messageIds: messages.map((message) => message.id),
      cutoff: cutoff,
    );
    for (final id
        in unreadMentions?.pendingEventIdsNewestFirst() ?? <String>[]) {
      unreadMentions?.onRedacted(id);
    }
    await widget.roomLease.saveMentions();
    controller?.setHiddenFilter(hiddenEvents?.readFilter(roomInfo.id));
    // 清空本机记录后，之前为引用卡片解析出来的窗口外原消息也必须失效。
    controller?.clearResolvedReplyTargets();
    replyResolver?.clear();
    await controller?.refresh();
    if (mounted) setState(() {});
  }

  Future<bool> _scrollToMessage(String eventId,
      {String? sourceRoomId,
      bool Function()? selectionCurrent,
      bool Function()? roomTargetCurrent,
      Future<bool> Function()? onWindowReady}) async {
    if (_locatingMessage) return false;
    _cancelPendingTimelineWindowShift();
    final generation = _timelineScrollGeneration;
    _locatingMessage = true;
    var found = false;
    var anchorSelected = false;
    var pendingRoute = onWindowReady;
    Object? lookupFailure;
    try {
      if (sourceRoomId != null) {
        await widget.roomLease.hintLogicalEventSource(eventId, sourceRoomId);
      }
      while (mounted) {
        if (generation != _timelineScrollGeneration ||
            selectionCurrent?.call() == false) {
          return false;
        }
        if (await controller?.openAnchor(eventId) ?? false) {
          anchorSelected = true;
          break;
        }
        // A direct event lookup already resolved the server context. Do not
        // turn an absent/hidden target into a year-long newest-first scan.
        if (controller?.supportsEventContext ?? false) break;
        final oldest = widget.roomLease.oldestTimelineEventId;
        final token = widget.roomLease.historyToken;
        await _loadEarlier();
        if (!mounted ||
            generation != _timelineScrollGeneration ||
            (controller?.historyExhausted ?? true)) {
          break;
        }
        if (oldest == widget.roomLease.oldestTimelineEventId &&
            token == widget.roomLease.historyToken) {
          break;
        }
      }
      if (!mounted ||
          generation != _timelineScrollGeneration ||
          selectionCurrent?.call() == false) {
        return false;
      }
      final loadedByPaging = controller?.supportsEventContext == false &&
          controller?.indexOf(eventId) != null;
      if (anchorSelected || loadedByPaging) {
        final ready = pendingRoute;
        if (ready != null) {
          pendingRoute = null;
          if (!await ready() ||
              !mounted ||
              generation != _timelineScrollGeneration) {
            return false;
          }
        }
        await WidgetsBinding.instance.endOfFrame;
        final all = controller?.messages ?? const <RoomMessageViewModel>[];
        final visible = hiddenEvents?.visibleItems(
              roomInfo.id,
              all,
              eventId: (message) => message.id,
              eventTimestamp: (message) => message.timestamp,
            ) ??
            all;
        found = await revealLazyMessage(
          controller: messageScrollController,
          eventIds: visible.reversed.map((message) => message.id).toList(),
          messageKeys: messageKeys,
          eventId: eventId,
          isMounted: () => mounted,
          canContinue: () =>
              mounted &&
              generation == _timelineScrollGeneration &&
              roomTargetCurrent?.call() != false &&
              !_scrollInteractionActive(),
        );
      }
    } catch (error) {
      if (!mounted ||
          generation != _timelineScrollGeneration ||
          (pendingRoute != null && selectionCurrent?.call() == false)) {
        return false;
      }
      lookupFailure = error;
      found = false;
    } finally {
      _locatingMessage = false;
      _lastTimelineScrollOffset = messageScrollController.hasClients
          ? messageScrollController.offset
          : null;
    }
    if (found && mounted) {
      _explicitHistoryReturn = true;
      _showReturnLatest.value = true;
    }
    if (!found) {
      // A new drag, route transition or another locator invalidates this
      // request. It is cancellation, not a user-visible "not found" result.
      if (!mounted ||
          generation != _timelineScrollGeneration ||
          (pendingRoute == null && roomTargetCurrent?.call() == false) ||
          _scrollInteractionActive()) {
        return false;
      }
      final denied = lookupFailure is MatrixException &&
          const {'M_FORBIDDEN', 'M_UNAUTHORIZED'}
              .contains(lookupFailure.errcode);
      final message = denied
          ? '无权限查看该消息'
          : lookupFailure != null
              ? '消息暂时无法定位，请稍后重试'
              : '未找到该消息，请稍后重试';
      if (pendingRoute != null) {
        // The search still owns its result. A transient lookup can be retried
        // there without losing the query or returning to an unrelated bubble.
        showWeChatToast(context, message,
            semanticType: WeChatToastSemanticType.error);
      } else {
        _showMediaMessage(message);
      }
      return false;
    }
    if (!mounted) return false;
    setState(() => highlightedMessageId = eventId);
    await Future<void>.delayed(const Duration(milliseconds: 1400));
    if (mounted && highlightedMessageId == eventId) {
      setState(() => highlightedMessageId = null);
    }
    return true;
  }

  /// 规格 #4：点击引用跳转到被引用消息；成功后屏幕右下方出现
  /// “回到引用位置”弹窗（样式与 @提醒弹窗一致），点击弹窗返回
  /// 引用发起消息并高亮。再次引用跳转会替换弹窗目标。
  Future<void> _jumpFromQuote(RoomMessageViewModel message) async {
    final target = message.replyToEventId;
    if (target == null) return;
    final found = await _scrollToMessage(target);
    if (!mounted || !found) return;
    setState(() => quoteReturnMessageId = message.id);
  }

  Future<void> _returnToQuoteOrigin() async {
    final origin = quoteReturnMessageId;
    if (origin == null) return;
    setState(() => quoteReturnMessageId = null);
    await _scrollToMessage(origin);
  }

  String _displayName(String matrixUserId, bool own) {
    return _identityCache
        .resolveIdentity(
          matrixUserId: matrixUserId,
          username: own ? ownProfile?.username : null,
          displayName: own
              ? (ownProfile?.nickname ?? '我')
              : _member(matrixUserId).displayName,
        )
        .displayName;
  }

  Widget _avatar(RoomMessageViewModel message) {
    final member = _member(message.senderId);
    final identity = _identityCache.resolveIdentity(
      matrixUserId: message.senderId,
      username: message.isOwn ? ownProfile?.username : null,
      displayName: member.displayName,
      avatarUrl: message.isOwn ? ownProfile?.avatarUrl : null,
    );
    return MatrixUserAvatar(
      avatarMedia: widget.roomLease,
      diagnosticSource: 'room-message',
      nickname: _displayName(message.senderId, message.isOwn),
      fallbackSeed: identity.cacheKey,
      matrixAvatarUri: identity.avatarIsKnown ? null : member.avatarUri,
      fallbackAvatarUrl: identity.avatarUrl,
      size: WeChatDimensions.messageAvatar,
    );
  }

  /// 闪照气泡：马赛克 + 闪电角标；未销毁时可打开查看页，销毁后仅提示。
  Widget _flashPhotoBubble(RoomMessageViewModel message) {
    final viewed = _flashViewed?.isViewed(message.id) ?? false;
    return GestureDetector(
      onTap: () => _openFlashViewer(message),
      child: FlashPhotoBubble(
        loadOriginal: () => imageMemoryCache.putIfAbsent(
          _mediaKey(message.id).cacheId,
          () => controller!.loadAttachment(message.id),
        ),
        viewed: viewed,
      ),
    );
  }

  Future<void> _openFlashViewer(RoomMessageViewModel message) async {
    if (!_canDispatch) return;
    final store = _flashViewed;
    if (store == null) return;
    if (store.isViewed(message.id)) {
      _showMediaMessage('闪照已销毁');
      return;
    }
    await Navigator.of(context, rootNavigator: true).push(
      MotionPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => FlashPhotoViewerPage(
          loadOriginal: () => imageMemoryCache.putIfAbsent(
            _mediaKey(message.id).cacheId,
            () => controller!.loadAttachment(message.id),
          ),
          onDestroyed: () {
            // 带上房间维度：将来「某房间本地历史被永久清除」时可以只清该房间。
            store.markViewed(message.id, roomId: roomInfo.id);
            if (mounted) setState(() => _rowPresentationRevision++);
          },
        ),
      ),
    );
  }

  /// R7：打开全屏图片查看器（含转发/下载操作）。
  Future<void> _openImageViewerWithForward(RoomMessageViewModel message,
      {bool Function()? searchAccess}) async {
    if (!_canDispatch) return;
    // 第二层保护：即使将来搜索/气泡过滤回归，闪照也绝不能进入普通查看器
    // 或普通原图 loader（只允许专用安全查看器 FlashPhotoViewerPage）。
    if (!_mediaPolicyFor(message).canUseOrdinaryViewer) {
      _showMediaMessage('闪照仅可在闪照查看器中打开');
      return;
    }
    try {
      if (!mounted || (searchAccess != null && !searchAccess())) return;
      final images = _galleryImages(access: searchAccess);
      final searchSeed = searchAccess != null &&
          !images.any((image) => image.id == message.id);
      if (searchSeed) {
        images
          ..clear()
          ..add(_galleryImage(message, access: searchAccess));
      }
      if (!images.any((image) => image.id == message.id)) return;
      await Navigator.of(context, rootNavigator: true).push(
        MotionPageRoute(
          builder: (_) => RoomImageGalleryPage(
            images: images,
            initialId: message.id,
            sourceScope: (
              roomInfo.homeserver,
              roomInfo.currentUserId,
              roomInfo.id,
            ),
            loadEarlier: searchSeed
                ? () async => const []
                : () => _earlierGalleryImages(access: searchAccess),
            onForwardEdited: (export) async {
              if (searchAccess != null && !searchAccess()) return false;
              return _forwardEditedImage(() async {
                if (searchAccess != null && !searchAccess()) {
                  throw StateError('Search media unavailable');
                }
                final bytes = await export();
                if (searchAccess != null && !searchAccess()) {
                  throw StateError('Search media unavailable');
                }
                return bytes;
              });
            },
            onFavorite: (bytes) async {
              if (searchAccess != null && !searchAccess()) return;
              await _favoriteEditedImage(bytes);
            },
          ),
        ),
      );
    } catch (_) {
      if (!mounted) return;
      _showMediaMessage('图片加载失败，请重试');
    }
  }

  /// R7：打开全屏图片查看器（ContainImageBubble 的点击动作）。
  Future<void> _openImageViewer(RoomMessageViewModel message) => !_canDispatch
      ? Future<void>.value()
      : _openImageViewerWithForward(message);

  /// 媒体安全策略（闪照不属于普通媒体资产；集中规则见
  /// [MediaMessageAccessPolicy]，禁止在各处散落 isFlashPhoto 判断）。
  MediaMessageAccessPolicy _mediaPolicyFor(RoomMessageViewModel message) =>
      MediaMessageAccessPolicy.forMessage(isFlashPhoto: message.isFlashPhoto);

  List<RoomGalleryImage> _galleryImages({bool Function()? access}) {
    final all = controller?.allMessages ?? const <RoomMessageViewModel>[];
    final visible = hiddenEvents?.visibleItems(
          roomInfo.id,
          all,
          eventId: (message) => message.id,
          eventTimestamp: (message) => message.timestamp,
        ) ??
        all;
    return [
      // 安全不变量（含历史分页与预取）：闪照永远不进入普通 Gallery，
      // 投影规则集中在 ordinaryGalleryMessages。
      for (final message in ordinaryGalleryMessages(visible))
        _galleryImage(message, access: access),
    ];
  }

  RoomGalleryImage _galleryImage(RoomMessageViewModel message,
      {bool Function()? access}) {
    Future<Uint8List> guarded(Future<Uint8List> Function() load) async {
      if (access != null && !access()) {
        throw StateError('Search media unavailable');
      }
      final bytes = await load();
      if (access != null && !access()) {
        throw StateError('Search media unavailable');
      }
      return bytes;
    }

    final originalIdentity = _mediaKey(message.id).identity;
    return RoomGalleryImage(
      id: message.id,
      sourceIdentity: (_previewKey(message).identity, originalIdentity),
      loadPreview: () {
        _mediaPolicyFor(message).assertOrdinaryMediaAllowed('gallery.preview');
        return guarded(() => _loadImagePreview(message));
      },
      loadOriginal: () {
        _mediaPolicyFor(message).assertOrdinaryMediaAllowed('gallery.original');
        return guarded(() => withMediaLoadPriority(
            MediaLoadPriority.interactive,
            () => controller!.loadAttachment(message.id)));
      },
      peekOriginal: () => access != null && !access()
          ? null
          : _cachedOriginal(message, originalIdentity),
      readCachedOriginal: () async {
        if (access != null && !access()) return null;
        final bytes = await _readCachedOriginal(message, originalIdentity);
        return access != null && !access() ? null : bytes;
      },
      originalSize: message.attachmentSize,
      onForward: () {
        if (access != null && !access()) return Future<void>.value();
        _mediaPolicyFor(message).assertOrdinaryMediaAllowed('gallery.forward');
        return _forwardMessages([message]);
      },
    );
  }

  Future<List<RoomGalleryImage>> _earlierGalleryImages(
      {bool Function()? access}) async {
    if (access != null && !access()) return const [];
    final initial = _galleryImages(access: access);
    final boundary = initial.firstOrNull?.id;
    final known = initial.map((image) => image.id).toSet();
    while (mounted && !(controller?.historyExhausted ?? true)) {
      final token = widget.roomLease.historyToken;
      final oldest = widget.roomLease.oldestTimelineEventId;
      await _loadEarlier();
      if (!mounted) return const [];
      if (access != null && !access()) return const [];
      final added = _galleryImages(access: access)
          .takeWhile((image) => image.id != boundary)
          .where((image) => !known.contains(image.id))
          .toList();
      if (added.isNotEmpty) return added;
      if (token == widget.roomLease.historyToken &&
          oldest == widget.roomLease.oldestTimelineEventId) {
        if (!(controller?.historyExhausted ?? true)) {
          throw StateError('History did not advance');
        }
        break;
      }
    }
    return const [];
  }

  Future<void> _favoriteEditedImage(Uint8List bytes) async {
    final session = emojiVault;
    if (session == null) throw StateError('收藏服务尚未就绪');
    final item = await session.vault.add(bytes, mimeType: 'image/png');
    if (!mounted) return;
    setState(
      () => customEmojiItems = [
        CustomEmojiItem(
          id: item.id,
          loadPreview: () => session.loadPreview(item),
          isAnimated: false,
          mimeType: item.mimeType,
        ),
        ...customEmojiItems.where((existing) => existing.id != item.id),
      ],
    );
  }

  Future<bool> _forwardEditedImage(Future<Uint8List> Function() export) async {
    final matrix = widget.roomLease;
    final destinations = await matrix.forwardingDestinations();
    final prefs = await SharedPreferences.getInstance();
    if (!mounted || _disposing || !identical(widget.roomLease, matrix)) {
      return false;
    }
    final recent = RecentForwardStore(prefs);
    final transaction = 'image-edit-${DateTime.now().microsecondsSinceEpoch}';
    // 选择器先开（无导出等待）；PNG 编码挪到确认后的发送态内完成。
    return await Navigator.of(context, rootNavigator: true).push<bool>(
          MotionPageRoute(
            builder: (_) => ChatForwardPickerPage(
              contentPreview: '[编辑图片]',
              candidates: [
                for (final room in destinations)
                  ChatForwardCandidate(
                    roomId: room.id,
                    title: _forwardTitleFor(room),
                    avatar: _forwardRoomAvatar(room),
                    isGroup: !room.isDirect,
                    memberCount: room.memberCount,
                  ),
              ],
              recentRoomIds: recent.load(),
              onForward: (ids) async {
                if (mounted &&
                    !_disposing &&
                    identical(widget.roomLease, matrix) &&
                    ids.any(matrix.notificationRoomIds.contains)) {
                  controller?.beginLocalSend();
                }
                final job = await matrix.enqueuePreparedMediaFrom(
                  jobId: transaction,
                  sourceId: transaction,
                  load: export,
                  maximumBytes: maxGalleryImageBytes,
                  mimeType: 'image/png',
                  filename: '编辑图片.png',
                  body: '[编辑图片]',
                  targetRoomIds: ids,
                );
                _trackForwardJobs(matrix, [job]);
                unawaited(recent.record(ids).catchError((Object _) {}));
              },
            ),
          ),
        ) ??
        false;
  }

  /// 转发入队后持续汇报：全部送达提示『已转发』，失败提示重试；
  /// 避免确认后 5 秒级静默（下载/加密/上传均在后台队列）。
  void _trackForwardJobs(
    MatrixEncryptedMediaGateway matrix,
    List<MatrixOutgoingWorkJob> jobs,
  ) {
    if (jobs.isEmpty) return;
    final progress = (matrix as MatrixOutgoingProgressView).outgoingProgress;
    var announced = false;
    void check() {
      if (announced || !mounted || _disposing) return;
      var hasFailed = false;
      var allTerminal = true;
      for (final job in jobs) {
        for (final item in job.items) {
          final state = item.state;
          if (state == MatrixOutgoingWorkState.failed) hasFailed = true;
          if (state != MatrixOutgoingWorkState.sent &&
              state != MatrixOutgoingWorkState.failed &&
              state != MatrixOutgoingWorkState.canceled) {
            allTerminal = false;
          }
        }
      }
      if (!allTerminal) return;
      announced = true;
      progress.removeListener(check);
      if (!mounted || _disposing) return;
      _showMediaMessage(hasFailed ? '转发失败，请稍后重试' : '已转发');
    }

    progress.addListener(check);
    check();
  }

  /// 群聊里转账收款人 / 专属红包指定成员的**本机**展示名。
  ///
  /// 优先级：当前账号的联系人备注 → 该联系人昵称 → 会话内 Matrix 显示名。
  /// 备注是隐私，只从本人本机联系人投影读取；消息内容只携带账号标识，
  /// 绝不写入或读取他人备注。
  String? _financeCounterpartyName(String? matrixUserId) {
    final id = matrixUserId?.trim() ?? '';
    if (id.isEmpty) return null;
    final contact = contactsByMatrixId[id];
    return counterpartyDisplayName(
      remark: contact?.remark,
      nickname: contact?.nickname,
      roomDisplayName: _member(id).displayName,
    );
  }

  Widget _messageContent(RoomMessageViewModel message) =>
      switch (message.kind) {
        // R7 修复：图片气泡改用 ContainImageBubble——按解码实际宽高
        // contain 适配（不再固定 200x150 cover 裁切）。
        RoomMessageKind.image => message.isFlashPhoto
            ? _flashPhotoBubble(message)
            : LayoutBuilder(
                builder: (context, constraints) => ContainImageBubble(
                  key: ValueKey('image-${message.stableId}'),
                  sourceIdentity: (
                    message.stableId,
                    _previewKey(message).identity
                  ),
                  initialBytes: _cachedImagePreview(message),
                  loadCached: () => _readCachedImagePreview(message),
                  load: () => _loadImagePreview(message),
                  isScrolling: messageListScrolling,
                  deferLoading:
                      message.deliveryState == RoomDeliveryState.sending &&
                          message.id == message.stableId,
                  sourceSize: _imageSourceSize(message),
                  availableWidth: constraints.maxWidth,
                  availableHeight: MediaQuery.of(context).size.height,
                  onTap: () => _openImageViewer(message),
                ),
              ),
        RoomMessageKind.file => WeChatAttachmentTile(
            name: message.text,
            progress: 1,
            showProgress: false,
          ),
        RoomMessageKind.voice => WeChatVoiceBubble(
            duration: message.voiceDuration,
            state: voicePlayback.isLoading(message.id)
                ? VoicePlaybackState.loading
                : voicePlayback.hasFailed(message.id)
                    ? VoicePlaybackState.failed
                    : voicePlayback.isPlaying(message.id)
                        ? VoicePlaybackState.playing
                        : voicePlayback.isPaused(message.id)
                            ? VoicePlaybackState.paused
                            : VoicePlaybackState.idle,
            onTap: () => unawaited(_toggleVoiceMessage(message)),
            playback: voicePlayback,
            messageId: message.id,
          ),
        RoomMessageKind.redPacket => (message.packetId == null || !_canDispatch)
            ? WeChatRedPacketCard(
                greeting: message.greeting ?? '恭喜发财',
                state: RedPacketVisualState.available,
                labelOverride: '状态未知',
                onTap: null,
              )
            : FinanceMessageEntry(
                key: ValueKey(
                    'finance:red-packet:${message.packetId}:${message.id}'),
                store: _financeCardStore,
                api: widget.api,
                kind: FinanceCardKind.redPacket,
                id: message.packetId!,
                greeting: message.greeting ?? '恭喜发财，大吉大利',
                amount: '--',
                isOwn: message.isOwn,
                senderName: _senderDisplayName(message),
                senderAvatar: _avatar(message),
                identityCache: _identityCache,
                redPacketMode: message.redPacketMode,
                packetOwnerMatrixId: message.senderId,
                sendClaimNotice: (
                        {required String packetId,
                        required String ownerMatrixId}) =>
                    widget.roomLease.sendRedPacketClaimNotice(
                        packetId: packetId, ownerMatrixId: ownerMatrixId),
                restrictedRecipientName: _financeCounterpartyName(
                    message.redPacketRecipientMatrixId),
              ),
        RoomMessageKind.transfer => (message.transferId == null ||
                !_canDispatch)
            ? WeChatTransferCard(
                amount: message.transferAmount ?? '--',
                state: TransferCardState.pending,
                isOwn: message.isOwn,
                labelOverride: '状态未知',
                onTap: null,
              )
            : FinanceMessageEntry(
                key: ValueKey(
                    'finance:transfer:${message.transferId}:${message.id}'),
                store: _financeCardStore,
                api: widget.api,
                kind: FinanceCardKind.transfer,
                id: message.transferId!,
                greeting: message.greeting ?? '',
                amount: message.transferAmount ?? '--',
                isOwn: message.isOwn,
                senderName: _senderDisplayName(message),
                senderAvatar: _avatar(message),
                identityCache: _identityCache,
                restrictedRecipientName:
                    _financeCounterpartyName(message.transferReceiverMatrixId),
              ),
        RoomMessageKind.system => Text(
            message.text,
            style: const TextStyle(
              color: WeChatColors.textSecondary,
              fontSize: 13,
            ),
          ),
        RoomMessageKind.video => VideoMessageCard(
            posterIdentity: message.id,
            posterRevision: _posterRevisions[message.id] ?? 0,
            duration: message.videoDuration,
            initialPosterBytes: _peekVideoPoster(message.id),
            posterLoader: () => _loadVideoPoster(message.id),
            onOpen: () => unawaited(_openVideoViewer(message)),
          ),
        RoomMessageKind.call => WeChatCallBubble(
            video: message.callVideo,
            connected: message.callConnected,
            duration: message.callDuration,
            // BUG-14：点击通话摘要直接按原类型回拨；无对端资料
            // （群聊/资料未加载）时不动作。
            onRedial: !_canDispatch || peer == null
                ? null
                : () {
                    // BUG-14 真机回归修订：拨打是异步的，立即给出可见反馈。
                    _showMediaMessage(
                        message.callVideo ? '正在发起视频通话…' : '正在发起语音通话…');
                    if (message.callVideo) {
                      unawaited(
                          widget.onVideo?.call(peer!) ?? Future<void>.value());
                    } else {
                      unawaited(
                          widget.onVoice?.call(peer!) ?? Future<void>.value());
                    }
                  },
          ),
        RoomMessageKind.text => KeyedSubtree(
            key: _messageTextKeys.putIfAbsent(message.stableId, GlobalKey.new),
            child: EmojiText(message.text)),
      };

  String _formatTime(DateTime timestamp) {
    final local = timestamp.toLocal();
    final now = DateTime.now();
    final time = '${local.hour.toString().padLeft(2, '0')}:'
        '${local.minute.toString().padLeft(2, '0')}';
    if (local.year == now.year &&
        local.month == now.month &&
        local.day == now.day) {
      return time;
    }
    if (local.year == now.year) return '${local.month}月${local.day}日 $time';
    return '${local.year}年${local.month}月${local.day}日 $time';
  }

  String _nudgeNoticeText(RoomMessageViewModel message) {
    final nudge = message.nudge;
    if (nudge == null) return message.text;
    MatrixRoomMemberSnapshot? member(String userId) {
      for (final participant in roomInfo.members) {
        if (participant.id == userId) return participant;
      }
      return null;
    }

    return formatNudgeNotice(
      viewerId: roomInfo.currentUserId ?? '',
      senderId: nudge.senderId,
      senderName: nudge.senderName,
      targetUserId: nudge.targetUserId,
      targetName: nudge.targetName,
      suffix: nudge.suffix,
      viewerRemarkForTarget:
          contactsByMatrixId[nudge.targetUserId]?.displayName,
      targetLiveName: member(nudge.targetUserId)?.displayName,
      senderLiveName: member(nudge.senderId)?.displayName,
    );
  }

  String _senderDisplayName(RoomMessageViewModel message) {
    MatrixRoomMemberSnapshot? member;
    for (final participant in roomInfo.members) {
      if (participant.id == message.senderId) {
        member = participant;
        break;
      }
    }
    // 联系人投影属于当前账号；自己的备注只在本机呈现，不写入消息。
    return _identityCache
        .resolveIdentity(
          matrixUserId: message.senderId,
          displayName: member?.displayName,
        )
        .displayName;
  }

  Future<void> _openMessageSender(RoomMessageViewModel message) =>
      _openPeerProfile(message.senderId);

  // Public identity only: mention and nudge payloads reach other participants.
  String _publicSenderName(RoomMessageViewModel message) =>
      resolveMessageSenderDisplayName(
        senderId: message.senderId,
        contactDisplayName:
            contactsByMatrixId[message.senderId]?.primaryDisplayName,
        matrixDisplayName: _member(message.senderId).displayName,
      );

  Widget _mediaMessageControls(RoomMessageViewModel message) {
    if (!message.isOwn) return const SizedBox.shrink();
    final task = _mediaTimeline?.tasks[message.stableId];
    if (task != null) {
      return task.terminal ? const SizedBox.shrink() : _mediaTaskControls(task);
    }
    if (message.kind != RoomMessageKind.image &&
        message.kind != RoomMessageKind.video) {
      return const SizedBox.shrink();
    }
    if (message.deliveryState == RoomDeliveryState.sending) {
      return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
              _earlyPhotoTasks.containsKey(message.stableId)
                  ? '等待确认'
                  : '正在获取附件',
              style: const TextStyle(
                  fontSize: 12, color: CupertinoColors.systemGrey)));
    }
    if (message.deliveryState != RoomDeliveryState.failed) {
      return const SizedBox.shrink();
    }
    return Row(mainAxisAlignment: MainAxisAlignment.end, children: [
      CupertinoButton(
          onPressed: () => unawaited(_pickAndSendImages()),
          child: const Text('重新选择附件')),
      CupertinoButton(
          onPressed: () {
            controller?.discardMediaProjection(message.stableId);
            if (_earlyPhotos.remove(message.stableId) != null) {
              _timelineRevision.value++;
            }
          },
          child: const Text('取消此附件')),
    ]);
  }

  Widget _mediaTaskControls(MediaOutboxTask task) {
    final retry = task.stage == MediaOutboxStage.failed ||
        task.stage == MediaOutboxStage.ackUnknown;
    final label = switch (task.stage) {
      MediaOutboxStage.preparing => '正在获取附件',
      MediaOutboxStage.queued => '等待上传',
      MediaOutboxStage.sending => '正在上传并等待确认',
      MediaOutboxStage.ackUnknown => '尚未确认送达，重试沿用原消息编号',
      MediaOutboxStage.failed =>
        MediaOutboxException(task.failure ?? 'send-rejected').userMessage,
      _ => '',
    };
    return Padding(
        padding: const EdgeInsets.only(left: 48, right: 48, bottom: 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            if (!retry && _canDispatch)
              const CupertinoActivityIndicator(radius: 6),
            const SizedBox(width: 5),
            Flexible(
                child: Text(label,
                    style: const TextStyle(
                        fontSize: 12, color: CupertinoColors.systemGrey))),
          ]),
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            if (retry)
              CupertinoButton(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  onPressed: () => unawaited(_trackAction(() async {
                        try {
                          await _mediaTimeline?.retry(task.txid);
                        } catch (_) {
                          if (mounted && !_disposing) {
                            _showMediaMessage('附件未能发送，请稍后重试或重新选择');
                          }
                        }
                      })),
                  child: const Text('重试此附件', style: TextStyle(fontSize: 12))),
            CupertinoButton(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                onPressed: () => unawaited(_trackAction(() async {
                      final currentStage =
                          _mediaTimeline?.tasks[task.txid]?.stage;
                      try {
                        await _mediaTimeline?.cancel(task.txid);
                      } catch (_) {
                        if (mounted && !_disposing) {
                          _showMediaMessage('取消未能保存，请重试');
                        }
                        return;
                      }
                      if (mounted &&
                          !_disposing &&
                          (currentStage == MediaOutboxStage.sending ||
                              currentStage == MediaOutboxStage.ackUnknown)) {
                        _showMediaMessage('已停止后续重试；已经提交的消息仍可能送达');
                      }
                    })),
                child: const Text('取消此附件', style: TextStyle(fontSize: 12))),
          ]),
        ]));
  }

  Widget _messageRow(RoomMessageViewModel message, DateTime? previousTime) {
    PerformanceMetrics.instance.increment(PerformanceCounter.messageRowBuild);
    final displayName = _senderDisplayName(message);
    final publicDisplayName = _publicSenderName(message);
    if (message.isRecalled && message.redactedByOther) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 8),
        child: Center(
            child: Text('管理员撤回了一条消息',
                style: TextStyle(
                    color: WeChatColors.textSecondary, fontSize: 13))),
      );
    }
    if (message.isRecalled) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Center(
          child: message.isOwn
              ? Wrap(
                  children: [
                    const Text(
                      '你撤回了一条消息 ',
                      style: TextStyle(
                        color: WeChatColors.textSecondary,
                        fontSize: 13,
                      ),
                    ),
                    if (recalledDrafts.containsKey(message.id))
                      CupertinoButton(
                        padding: EdgeInsets.zero,
                        minimumSize: Size.zero,
                        onPressed: () => setState(() {
                          input.text = recalledDrafts[message.id] ?? '';
                          input.selection = TextSelection.collapsed(
                            offset: input.text.length,
                          );
                        }),
                        child: Text(
                          '重新编辑',
                          style: TextStyle(
                            color: WeChatColors.resolve(
                              context,
                              WeChatColors.socialLink,
                            ),
                            fontSize: 13,
                          ),
                        ),
                      ),
                  ],
                )
              : Text(
                  isGroup ? '$displayName 撤回了一条消息' : '对方撤回了一条消息',
                  style: const TextStyle(
                    color: WeChatColors.textSecondary,
                    fontSize: 13,
                  ),
                ),
        ),
      );
    }
    final replied = message.replyToEventId == null
        ? null
        : controller?.findMessage(message.replyToEventId!);
    // 纯动效表情消息：按微信习惯去气泡，放大渲染动画表情。
    final animatedEmojis = message.kind == RoomMessageKind.text
        ? fluentEmojisInMessage(message.text)
        : const <FluentEmoji>[];
    final isAnimatedEmojiMessage = animatedEmojis.isNotEmpty;
    final isImageMessage = message.kind == RoomMessageKind.image;
    void appendMentionDraft() {
      if (!isGroup) return;
      // 规格#3：头像长按快速 @——经统一模型登记 token；R3 修复：
      // 走 _setComposerText（不走监听器差分，防同次编辑二次应用导致
      // token 失效）。
      final caret = mentionComposer.appendAtEnd(
        displayName: publicDisplayName,
        userId: message.senderId,
      );
      _setComposerText(mentionComposer.text, caret);
    }

    // 即时反馈语义：本地/发送中的消息视觉上等同已发出（无转圈/半透明，
    // 不增加加载感知）；网络原因的失败与终局失败同样显示红色感叹号
    // （2026-09-19 用户修订：未发出必须及时警告，点击立即重发），区别在
    // waitingNetwork 会在网络恢复后自动重发，failed 仅点击重试。
    final deliveryState = switch (message.deliveryState) {
      RoomDeliveryState.local ||
      RoomDeliveryState.sending ||
      RoomDeliveryState.sent =>
        MessageDeliveryState.sent,
      RoomDeliveryState.waitingNetwork => MessageDeliveryState.waitingNetwork,
      RoomDeliveryState.failed => MessageDeliveryState.failed,
    };
    final body = Column(
      children: [
        if (shouldShowMessageTimeSeparator(previousTime, message.timestamp))
          Padding(
            key: ValueKey('message-time-${message.id}'),
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(
              _formatTime(message.timestamp),
              style: const TextStyle(
                color: WeChatColors.textSecondary,
                fontSize: 12,
              ),
            ),
          ),
        if (message.kind == RoomMessageKind.system)
          WeChatNudgeNotice(text: _nudgeNoticeText(message))
        else if (isAnimatedEmojiMessage)
          // 纯动效表情（超级表情）：微信式无气泡大图渲染，但与普通消息
          // 同布局展示头像与昵称/备注，消息来源可识别，长按可操作。
          SuperEmojiMessage(
            bubbleKey:
                menuAnchorKeys.putIfAbsent(message.stableId, GlobalKey.new),
            key: ValueKey('animated-emoji-${message.stableId}'),
            emojis: animatedEmojis,
            direction: message.isOwn
                ? MessageDirection.outgoing
                : MessageDirection.incoming,
            state: deliveryState,
            onRetry: () => _trackAction(() => _retryMessage(message)),
            senderBadge: message.isOwn ? null : _senderBadge(message),
            senderName: message.isOwn ? null : displayName,
            senderMatrixId: message.senderId,
            supportIdentities: _supportIdentities,
            avatar: _avatar(message),
            onAvatarTap: () => _openMessageSender(message),
            onAvatarDoubleTap: () =>
                _trackAction(() => _sendNudge(message, publicDisplayName)),
            onAvatarLongPress: appendMentionDraft,
            onLongPress: () => unawaited(_showMessageActions(
                message, menuLinks.putIfAbsent(message.id, () => LayerLink()))),
          )
        else if (message.kind == RoomMessageKind.video)
          // 微信式视频消息：无气泡媒体卡（缩略图+播放按钮+时长），
          // 点击全屏播放；头像/昵称与图片消息一致。
          WeChatMessageBubble(
            key: ValueKey('video-message-${message.stableId}'),
            bubbleKey:
                menuAnchorKeys.putIfAbsent(message.stableId, GlobalKey.new),
            decorateContent: false,
            content: VideoMessageCard(
              posterIdentity: message.id,
              posterRevision: _posterRevisions[message.id] ?? 0,
              duration: message.videoDuration,
              initialPosterBytes: _peekVideoPoster(message.id),
              posterLoader: () => _loadVideoPoster(message.id),
              onOpen: () => unawaited(_openVideoViewer(message)),
            ),
            senderBadge: message.isOwn ? null : _senderBadge(message),
            senderName: message.isOwn ? null : displayName,
            senderMatrixId: message.senderId,
            supportIdentities: _supportIdentities,
            avatar: _avatar(message),
            onAvatarTap: () => _openMessageSender(message),
            onAvatarDoubleTap: () =>
                _trackAction(() => _sendNudge(message, publicDisplayName)),
            onAvatarLongPress: appendMentionDraft,
            onLongPress: () => unawaited(_showMessageActions(
                message, menuLinks.putIfAbsent(message.id, () => LayerLink()))),
            direction: message.isOwn
                ? MessageDirection.outgoing
                : MessageDirection.incoming,
            state: deliveryState,
            onRetry: () =>
                unawaited(_trackAction(() => _retryMessage(message))),
          )
        else if (isImageMessage && message.isFlashPhoto)
          // 闪照：马赛克无气泡媒体卡；长按菜单不含转发（能力过滤）。
          WeChatMessageBubble(
            key: ValueKey('flash-message-${message.stableId}'),
            bubbleKey:
                menuAnchorKeys.putIfAbsent(message.stableId, GlobalKey.new),
            decorateContent: false,
            content: _flashPhotoBubble(message),
            senderBadge: message.isOwn ? null : _senderBadge(message),
            senderName: message.isOwn ? null : displayName,
            senderMatrixId: message.senderId,
            supportIdentities: _supportIdentities,
            avatar: _avatar(message),
            onAvatarTap: () => _openMessageSender(message),
            onAvatarDoubleTap: () =>
                _trackAction(() => _sendNudge(message, publicDisplayName)),
            onAvatarLongPress: appendMentionDraft,
            onLongPress: () => unawaited(_showMessageActions(
                message, menuLinks.putIfAbsent(message.id, () => LayerLink()))),
            direction: message.isOwn
                ? MessageDirection.outgoing
                : MessageDirection.incoming,
            state: deliveryState,
            onRetry: () =>
                unawaited(_trackAction(() => _retryMessage(message))),
          )
        else if (isImageMessage)
          // 微信式图片消息（R7 修复：ContainImageBubble 替换
          // EncryptedImageMessage——按解码实际宽高 contain 完整适配，
          // 不再固定 200x150 cover 裁切）。缩略图优先逻辑保留。
          WeChatMessageBubble(
            key: ValueKey('image-message-${message.stableId}'),
            decorateContent: false,
            content: LayoutBuilder(
              builder: (context, constraints) {
                return ContainImageBubble(
                  bubbleKey: menuAnchorKeys.putIfAbsent(
                    message.stableId,
                    GlobalKey.new,
                  ),
                  key: ValueKey('image-${message.stableId}'),
                  sourceIdentity: (
                    message.stableId,
                    _previewKey(message).identity
                  ),
                  initialBytes: _cachedImagePreview(message),
                  loadCached: () => _readCachedImagePreview(message),
                  isScrolling: messageListScrolling,
                  deferLoading:
                      message.deliveryState == RoomDeliveryState.sending &&
                          message.id == message.stableId,
                  sourceSize: _imageSourceSize(message),
                  load: () => _loadImagePreview(message),
                  availableWidth: constraints.maxWidth,
                  availableHeight: MediaQuery.of(context).size.height,
                  onTap: () =>
                      _trackAction(() => _openImageViewerWithForward(message)),
                );
              },
            ),
            senderName: message.isOwn ? null : displayName,
            senderMatrixId: message.senderId,
            supportIdentities: _supportIdentities,
            senderBadge: message.isOwn ? null : _senderBadge(message),
            avatar: _avatar(message),
            onAvatarTap: () => _openMessageSender(message),
            onAvatarDoubleTap: () =>
                _trackAction(() => _sendNudge(message, publicDisplayName)),
            onAvatarLongPress: appendMentionDraft,
            onLongPress: () => unawaited(_showMessageActions(
                message, menuLinks.putIfAbsent(message.id, () => LayerLink()))),
            direction: message.isOwn
                ? MessageDirection.outgoing
                : MessageDirection.incoming,
            state: deliveryState,
            onRetry: () =>
                unawaited(_trackAction(() => _retryMessage(message))),
          )
        else
          WeChatMessageBubble(
            content: _messageContent(message),
            bubbleKey:
                menuAnchorKeys.putIfAbsent(message.stableId, GlobalKey.new),
            onRetry: () =>
                unawaited(_trackAction(() => _retryMessage(message))),
            decorateContent: messageBubbleIsDecorated(message.kind),
            senderName: message.isOwn ? null : displayName,
            senderMatrixId: message.senderId,
            supportIdentities: _supportIdentities,
            senderBadge: message.isOwn ? null : _senderBadge(message),
            avatar: _avatar(message),
            onAvatarTap: () => _openMessageSender(message),
            onAvatarDoubleTap: () =>
                _trackAction(() => _sendNudge(message, publicDisplayName)),
            onAvatarLongPress: appendMentionDraft,
            onLongPress: () => unawaited(_showMessageActions(
                message, menuLinks.putIfAbsent(message.id, () => LayerLink()))),
            direction: message.isOwn
                ? MessageDirection.outgoing
                : MessageDirection.incoming,
            state: deliveryState,
          ),
        _mediaMessageControls(message),
        if (message.replyToEventId != null)
          Align(
            alignment:
                message.isOwn ? Alignment.centerRight : Alignment.centerLeft,
            child: Padding(
              padding: EdgeInsets.only(
                left: message.isOwn ? 0 : WeChatDimensions.messageAvatar + 8,
                right: message.isOwn ? WeChatDimensions.messageAvatar + 8 : 0,
              ),
              child: QuotePreviewCard(
                message: replied,
                excerpt: message.replyExcerpt,
                targetEventId: message.replyToEventId!,
                resolution: _replyResolution(message.replyToEventId!),
                displayName: replied == null
                    ? '引用消息'
                    : _displayName(replied.senderId, replied.isOwn),
                onTap: () => unawaited(_jumpFromQuote(message)),
                // 失败态点击重试走状态机（清掉终局结果再发一次请求），
                // 而不是直接调用底层查询（那会被终局缓存挡住）。
                onRetry: () => unawaited(
                    replyResolver?.retry(message.replyToEventId!) ??
                        Future.value()),
              ),
            ),
          ),
      ],
    );
    final linked = CompositedTransformTarget(
      link: menuLinks.putIfAbsent(message.id, () => LayerLink()),
      child: body,
    );
    if (!selection.active) return linked;
    final selected = selection.selectedIds.contains(message.id);
    return Row(
      children: [
        CupertinoButton(
          key: ValueKey('message-select-${message.id}'),
          minimumSize: const Size.square(44),
          padding: EdgeInsets.zero,
          onPressed: () => setState(() => selection.toggle(message.id)),
          child: Icon(
            selected
                ? CupertinoIcons.checkmark_circle_fill
                : CupertinoIcons.circle,
            color: selected
                ? WeChatColors.brandPrimary
                : WeChatColors.textSecondary,
          ),
        ),
        Expanded(child: linked),
      ],
    );
  }

  MessageContentKind _contentKind(RoomMessageViewModel message) =>
      switch (message.kind) {
        RoomMessageKind.image => message.mimeType == 'image/gif'
            ? MessageContentKind.gif
            : MessageContentKind.image,
        RoomMessageKind.video => MessageContentKind.video,
        RoomMessageKind.file => MessageContentKind.file,
        RoomMessageKind.voice => MessageContentKind.voice,
        RoomMessageKind.call => MessageContentKind.call,
        RoomMessageKind.redPacket => MessageContentKind.redPacket,
        RoomMessageKind.transfer => MessageContentKind.transfer,
        RoomMessageKind.system => MessageContentKind.system,
        RoomMessageKind.text => MessageContentKind.text,
      };

  /// 长按消息气泡：立即触觉震动 + 气泡正上方锚定快捷菜单
  /// （复制第一位；严禁屏幕底部全局弹层）。
  Future<void> _showMessageActions(
    RoomMessageViewModel message,
    LayerLink anchor,
  ) async {
    if (!_canDispatch) return;
    MessageTextSelectionSession.dismissActive();
    unawaited(HapticFeedback.mediumImpact());
    // Opening a local menu must not wait for network time. Recall is checked
    // again against server time by _handleMessageAction before submission.
    final menuNow = DateTime.now();
    if (!mounted) return;
    final actions = MessageActionPolicy.actionsFor(
      MessageCapabilities(
        kind: _contentKind(message),
        isSent: message.deliveryState == RoomDeliveryState.sent,
        isOwn: message.isOwn,
        sentAt: message.timestamp,
        serverNow: menuNow,
        canModerate: !message.isOwn &&
            isGroup &&
            widget.roomLease.leaseForEvent(message.id).canModerateMessages,
        isFlashPhoto: message.isFlashPhoto,
      ),
    );
    if (message.kind == RoomMessageKind.voice &&
        message.deliveryState == RoomDeliveryState.sent) {
      actions.add(
        voicePlayback.earpiece
            ? MessageAction.voiceSpeaker
            : MessageAction.voiceEarpiece,
      );
    }
    if (actions.isEmpty) return;
    dismissActionMenu();
    final isOwn = message.isOwn;
    final overlay = Overlay.of(context, rootOverlay: true);
    final overlayBox = overlay.context.findRenderObject() as RenderBox?;
    final messageBox =
        menuAnchorKeys[message.stableId]?.currentContext?.findRenderObject();
    if (overlayBox == null ||
        messageBox is! RenderBox ||
        !messageBox.attached) {
      return;
    }
    final position = messageBox.localToGlobal(
      Offset.zero,
      ancestor: overlayBox,
    );
    final anchorRect = position & messageBox.size;
    if (message.kind == RoomMessageKind.text &&
        message.deliveryState == RoomDeliveryState.sent) {
      MessageTextSelectionSession.show(
        roomContext: context,
        text: message.text,
        textKey: _messageTextKeys.putIfAbsent(message.stableId, GlobalKey.new),
        messageRect: anchorRect,
        isOwn: isOwn,
        fullActions: actions,
        onAction: (action, selectedText) => unawaited(_trackAction(
          () =>
              _handleMessageAction(message, action, overrideText: selectedText),
        )),
        onDismissed: dismissActionMenu,
      );
      return;
    }
    actionMenuEntry = OverlayEntry(
      builder: (overlayContext) {
        final media = MediaQuery.of(overlayContext);
        final placement = MessageMenuPlacement.calculate(
          anchor: anchorRect,
          viewport: Rect.fromLTRB(
              8,
              media.padding.top + 8,
              overlayBox.size.width - 8,
              overlayBox.size.height -
                  media.viewInsets.bottom -
                  media.padding.bottom -
                  8),
          menuSize: Size(272, actions.length > 4 ? 128 : 72),
          outgoing: isOwn,
        );
        return Stack(children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: dismissActionMenu,
              child: const ColoredBox(color: Color(0x1A000000)),
            ),
          ),
          Positioned.fromRect(
            rect: placement.rect,
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              duration: MediaQuery.disableAnimationsOf(overlayContext)
                  ? Duration.zero
                  : const Duration(milliseconds: 120),
              builder: (_, value, child) => Opacity(
                  opacity: value,
                  child:
                      Transform.scale(scale: .96 + .04 * value, child: child)),
              child: SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: MessageBubbleMenu(
                    arrowAtTop: placement.arrowAtTop,
                    arrowX: placement.arrowX,
                    actions: actions,
                    onSelected: (action) {
                      dismissActionMenu();
                      MessageTextSelectionSession.dismissActive();
                      unawaited(_trackAction(
                          () => _handleMessageAction(message, action)));
                    },
                  ),
                ),
              ),
            ),
          ),
        ]);
      },
    );
    overlay.insert(actionMenuEntry!);
  }

  void dismissActionMenu() {
    actionMenuEntry?.remove();
    actionMenuEntry = null;
  }

  /// 局部选择模式下的“引用/转发”以选中文字为操作对象：
  /// 构造仅文字替换的消息视图副本（事件 ID 不变，供引用关联）。
  RoomMessageViewModel _withSelectedText(
      RoomMessageViewModel message, String selectedText) {
    return RoomMessageViewModel(
      id: message.id,
      senderId: message.senderId,
      text: selectedText,
      isOwn: message.isOwn,
      deliveryState: message.deliveryState,
      timestamp: message.timestamp,
      kind: RoomMessageKind.text,
    );
  }

  Future<void> _handleMessageAction(
    RoomMessageViewModel message,
    MessageAction action, {
    String? overrideText,
  }) async {
    if (!_canDispatch) return;
    if (message.deliveryState != RoomDeliveryState.sent &&
        action != MessageAction.copy) {
      return;
    }
    switch (action) {
      case MessageAction.voiceEarpiece:
      case MessageAction.voiceSpeaker:
        if (!_canPlayVoice) {
          _showMediaMessage('通话或录音中暂时不能切换语音播放方式');
          return;
        }
        await voicePlayback.setEarpiece(action == MessageAction.voiceEarpiece);
        if (mounted && !_disposing) {
          _showMediaMessage(
            voicePlayback.hasFailed(message.id)
                ? '播放方式切换失败，请重试'
                : voicePlayback.earpiece
                    ? '已切换为听筒播放'
                    : '已切换为扬声器播放',
          );
        }
      case MessageAction.copy:
        // 规格 #2：导出纯文本时按表情映射表把 emoji 转为 [表情名称]；
        // 整条复制与局部选择复制共用此路径。
        final copyText = emojiToShortcodes(overrideText ?? message.text);
        await Clipboard.setData(ClipboardData(text: copyText));
        if (mounted) _showMediaMessage('已复制');
      case MessageAction.selectAll:
        // 仅文本选择模式可达：会话内部已恢复整条选择，这里无需动作。
        break;
      case MessageAction.deleteLocal:
        if (hiddenEvents == null) return;
        await hiddenEvents!.hide(roomInfo.id, message.id);
        widget.roomLease.invalidateLocalHistorySearch();
        unreadMentions?.onRedacted(message.id);
        await widget.roomLease.saveMentions();
        controller?.setHiddenFilter(hiddenEvents?.readFilter(roomInfo.id));
        await controller?.refresh();
        if (mounted) setState(() {});
      case MessageAction.multiSelect:
        setState(() => selection.startWith(message.id));
      case MessageAction.forward:
        // 局部选择：转发内容保持精确的选中文字；仅复制才转短代码。
        await _forwardMessages([
          message,
        ], selectedTextOverride: overrideText);
      case MessageAction.reply:
        // 局部选择：引用以选中文字为引用片段（事件 ID 保持关联原消息）。
        setState(() {
          replyingTo = overrideText != null
              ? _withSelectedText(message, overrideText)
              : message;
          _selectedReplyExcerpt = overrideText;
        });
      case MessageAction.recall:
        final sourceLease = widget.roomLease.leaseForEvent(message.id);
        final actor = sourceLease.roomInfo.currentUserId;
        if (actor == null) return;
        final own = message.senderId == actor;
        final serverNow = own ? await sourceLease.serverNow() : null;
        if (!mounted || sourceLease.canceled || (own && serverNow == null)) {
          return;
        }
        final interaction = MessageInteractionService(
          backend: sourceLease,
          roomId: sourceLease.roomId,
          currentUserId: actor,
          canModerate: isGroup && sourceLease.canModerateMessages,
        );
        final event = MessageInteractionEvent(
            id: message.id,
            senderId: message.senderId,
            originServerTs: message.timestamp);
        if (!interaction.canRecall(event, serverNow)) return;
        await interaction.recall(event, serverNow: serverNow);
        if (own) recalledDrafts[message.id] = message.text;
        await controller?.refresh();
      case MessageAction.addToEmoji:
        await _addMessageToEmoji(message);
      case MessageAction.reminder:
        await _showReminderPicker(message);
    }
  }

  /// 群聊中发送者的头衔徽标（QQ 式）：群主橙红、管理员蓝；
  /// 私聊/非群成员返回 null。powerLevel：群主 ≥100、管理员 ≥50。
  Widget? _senderBadge(RoomMessageViewModel message) {
    if (!isGroup) return null;
    try {
      final member = _member(message.senderId);
      final level = member.powerLevel;
      if (level >= 100) {
        return _RoleBadge(label: '群主', color: const Color(0xFFF59A23));
      }
      if (level >= 50) {
        return _RoleBadge(label: '管理员', color: const Color(0xFF3E8BFF));
      }
    } catch (_) {
      // 成员不在内存缓存时无头衔，不影响消息展示。
    }
    return null;
  }

  bool _isForwardable(String eventId, List<RoomMessageViewModel> messages) {
    final message = controller?.findMessage(eventId);
    return message != null &&
        !message.isRecalled &&
        MessageActionPolicy.isForwardable(_contentKind(message));
  }

  Future<void> _deleteSelection() async {
    final store = hiddenEvents;
    if (store == null) return;
    for (final eventId in selection.selectedIds) {
      await store.hide(roomInfo.id, eventId);
      unreadMentions?.onRedacted(eventId);
    }
    widget.roomLease.invalidateLocalHistorySearch();
    await widget.roomLease.saveMentions();
    if (!mounted) return;
    controller?.setHiddenFilter(hiddenEvents?.readFilter(roomInfo.id));
    await controller?.refresh();
    if (mounted) setState(selection.exit);
  }

  /// 转发：独立“选择聊天”页选择接收对象，再确认发送。
  /// 多选复制（规格 #2）：按时间线顺序合并所选文本消息，
  /// emoji 按表情映射表转 [表情名称] 纯文本后写入剪贴板。
  Future<void> _copySelectedMessages() async {
    final all = controller?.messages ?? const <RoomMessageViewModel>[];
    final copied = [
      for (final message in all)
        if (selection.selectedIds.contains(message.id) &&
            message.kind == RoomMessageKind.text &&
            !message.isRecalled)
          emojiToShortcodes(message.text),
    ];
    if (copied.isEmpty) {
      if (mounted) _showMediaMessage('所选内容中没有可复制的文字');
      return;
    }
    await Clipboard.setData(ClipboardData(text: copied.join('\n')));
    if (mounted) _showMediaMessage('已复制 ${copied.length} 条文字');
  }

  Future<void> _forwardMessages(
    List<RoomMessageViewModel> messages, {
    String? selectedTextOverride,
  }) async {
    if (messages.isEmpty) return;
    final matrix = widget.roomLease;
    if (_disposing) return;
    if (messages.any((message) => message.isFlashPhoto)) {
      if (mounted) _showMediaMessage('闪照不支持转发');
      return;
    }
    late final List<MatrixOutgoingForwardMessage> frozen;
    try {
      frozen = <MatrixOutgoingForwardMessage>[
        for (var index = 0; index < messages.length; index++)
          matrix.leaseForEvent(messages[index].id).snapshotForwardSource(
                messages[index].id,
                selectedPlainText: selectedTextOverride != null && index == 0
                    ? selectedTextOverride
                    : null,
              ),
      ];
    } on StateError {
      if (mounted && !_disposing && identical(widget.roomLease, matrix)) {
        _showMediaMessage('该消息暂时无法转发，请稍后重试');
      }
      return;
    } on ArgumentError {
      if (mounted && !_disposing && identical(widget.roomLease, matrix)) {
        _showMediaMessage('该消息暂时无法转发，请稍后重试');
      }
      return;
    }
    if (selectedTextOverride != null && messages.length != 1) {
      throw ArgumentError('A selected range must belong to one message');
    }
    final prefs = await SharedPreferences.getInstance();
    if (!mounted || _disposing || !identical(widget.roomLease, matrix)) {
      return;
    }
    final store = RecentForwardStore(prefs);
    final recentIds = store.load();
    final destinations = await matrix.forwardingDestinations();
    if (!mounted || _disposing || !identical(widget.roomLease, matrix)) {
      return;
    }
    List<ChatForwardCandidate> candidates() => <ChatForwardCandidate>[
          for (final room in destinations)
            ChatForwardCandidate(
              roomId: room.id,
              title: _forwardTitleFor(room),
              avatar: _forwardRoomAvatar(room),
              isGroup: !room.isDirect,
              memberCount: room.memberCount,
            ),
        ];
    if (candidates().isEmpty) {
      if (mounted) setState(() => mediaMessage = '没有可用的端到端加密会话');
      return;
    }
    final batchId = 'forward-${DateTime.now().microsecondsSinceEpoch}';
    final forwarded =
        await Navigator.of(context, rootNavigator: true).push<bool>(
      MotionPageRoute<bool>(
        builder: (_) => ListenableBuilder(
          listenable: _identityCache,
          builder: (context, child) => ChatForwardPickerPage(
            identityChanges: _identityCache,
            resolveCandidates: candidates,
            candidates: candidates(),
            contentPreview: selectedTextOverride ??
                messages
                    .map(
                      (message) => switch (message.kind) {
                        RoomMessageKind.image => '[图片]',
                        RoomMessageKind.video => '[视频]',
                        RoomMessageKind.voice => '[语音]',
                        RoomMessageKind.file => '[文件] ${message.text}',
                        _ => message.text,
                      },
                    )
                    .join('\n'),
            recentRoomIds: [
              for (final id in recentIds)
                if (destinations.any((room) => room.id == id)) id,
            ],
            onForward: (roomIds) async {
              if (mounted &&
                  !_disposing &&
                  identical(widget.roomLease, matrix) &&
                  roomIds.any(matrix.notificationRoomIds.contains)) {
                controller?.beginLocalSend();
              }
              final jobs = await matrix.enqueueForward(
                batchId: batchId,
                messages: frozen,
                targetRoomIds: roomIds,
              );
              _trackForwardJobs(matrix, jobs);
              unawaited(store.record(roomIds).catchError((Object _) {}));
            },
          ),
        ),
      ),
    );
    if (!mounted ||
        _disposing ||
        !identical(widget.roomLease, matrix) ||
        forwarded != true) {
      return;
    }
    setState(() {
      mediaMessage = '正在发送';
      selection.exit();
    });
  }

  String _forwardTitleFor(MatrixForwardDestinationSnapshot room) {
    final peer = room.directPeerId;
    if (peer != null) {
      return _identityCache
          .resolveIdentity(matrixUserId: peer, displayName: room.displayName)
          .displayName;
    }
    return room.displayName;
  }

  Widget _forwardRoomAvatar(MatrixForwardDestinationSnapshot room) {
    Widget avatar(String id, String name, Uri? uri) {
      final identity =
          _identityCache.resolveIdentity(matrixUserId: id, displayName: name);
      return MatrixUserAvatar(
          avatarMedia: widget.roomLease,
          nickname: identity.displayName,
          fallbackSeed: identity.cacheKey,
          matrixAvatarUri: identity.avatarIsKnown ? null : uri,
          fallbackAvatarUrl: identity.avatarUrl,
          size: 52);
    }

    if (room.isDirect || room.avatarUri != null || room.members.isEmpty) {
      return avatar(room.isDirect ? (room.directPeerId ?? room.id) : room.id,
          room.displayName, room.avatarUri);
    }
    return GroupAvatarMosaic(size: 52, avatars: [
      for (final member in room.members.take(9))
        avatar(member.id, member.displayName, member.avatarUri),
    ]);
  }

  /// 正式的房间导航契约：全局搜索/深链可携带 anchorEventId 打开房间，
  /// 进入后定位并高亮该消息（不使用全局变量或 SharedPreferences 传参）。
  bool _initialAnchorApplied = false;

  void _applyInitialAnchorIfNeeded() {
    final anchor = widget.navigationRequests?.value.anchorEventId ??
        widget.initialAnchorEventId;
    if (_initialAnchorApplied || anchor == null || anchor.isEmpty) return;
    final timeline = controller;
    if (timeline == null || timeline.messages.isEmpty) return;
    _initialAnchorApplied = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_navigateToLogicalAnchor(
          anchor,
          widget.navigationRequests?.value.anchorRoomId ??
              widget.initialAnchorRoomId));
    });
  }

  /// 把本机已解密、用户可见的消息投影进全局搜索索引（device-side only：
  /// 不落盘、不上传；闪照/撤回/空白正文永不进入）。
  ///
  /// Task B：写入账号维度的 [LocalMessageSearchRepository]（默认**合并**，
  /// 不再按房间覆盖式截断），因此回填来的更早历史不会被当前时间线丢掉。
  /// E1：搜索索引**增量**投影——旧实现在每次时间线变化时把房间全部
  /// 消息重建进索引（O(N log N) 分配+排序，UI 线程执行）。活跃群聊里
  /// 每条新消息都触发一遍，低端机在键盘输入时直接卡死数秒。现在只为
  /// 变化的消息构建条目，突发合并、分片处理，撤回联动删除。
  void _recordGlobalSearchIndex() {
    final timeline = controller;
    if (timeline == null) return;
    final repository = LocalMessageSearchRepository.shared;
    final epoch = repository.accountEpoch;
    _searchIndexPump ??= RoomSearchIndexPump(
      source: () => controller?.newestFirstMessages ?? const [],
      pagedSource: timeline.supportsPagedHistory ? timeline : null,
      isActive: () =>
          mounted &&
          !_disposing &&
          !widget.roomLease.canceled &&
          repository.accountEpoch == epoch,
      remove: repository.removeMessages,
      upsert: (messages) => repository.recordRoomMessages([
        for (final message in messages)
          LocalSearchMessage(
            eventId: message.id,
            senderId: message.senderId,
            senderName: _senderDisplayName(message),
            timestamp: message.timestamp,
            body: message.text,
            roomId: (_logicalTimeline is RoomEventSourceCapability
                    ? (_logicalTimeline as RoomEventSourceCapability)
                        .sourceRoomId(message.id)
                    : null) ??
                roomInfo.id,
            roomName: roomInfo.name,
            isGroup: isGroup,
            senderIsSelf: message.isOwn,
            roomAvatarSeed: roomInfo.id,
            isFlashPhoto: message.isFlashPhoto,
          ),
      ]),
    );
    // This list is the bounded viewport, never all loaded history. The pump
    // lazily catches up older records between frames without cancelling batches.
    final delta = widget.roomLease.takeSearchEventDelta();
    final changed = <RoomMessageViewModel>[];
    final missing = <String>[];
    for (final id in delta.ids) {
      final row = timeline.findMessage(id);
      if (row == null) {
        missing.add(id);
      } else {
        changed.add(row);
      }
    }
    if (missing.isNotEmpty) repository.removeMessages(missing);
    _searchIndexPump!.request([...timeline.messages, ...changed],
        rescanHistory: delta.rescan);
  }

  /// E1：元素停用（弹出/快速进出）即刻取消 100ms 可见性轮询——
  /// dispose 之前存在数秒的 deactivated 窗口，低端机上定时器在该窗口内
  /// 的异常会以 100ms 频率淹没 UI 线程（卡死根因之一）。
  @override
  void deactivate() {
    _mentionVisibilityTimer?.cancel();
    _mentionVisibilityTimer = null;
    super.deactivate();
  }

  @override
  void dispose() {
    widget.dispatchReady?.removeListener(_dispatchReadinessChanged);
    MaintenanceActivity.instance
        .setInteractive(_maintenanceReason('scroll'), false);
    MaintenanceActivity.instance
        .setInteractive(_maintenanceReason('recording'), false);
    voiceRecording.removeListener(_onMaintenanceRecordingChanged);
    inputFocusNode.removeListener(_onComposerFocusChanged);
    _keyboardProbe?.dispose();
    _roomFlutterView = null;
    _performanceSyncDeadline?.cancel();
    unawaited(_performanceSyncSubscription?.cancel());
    final openTrace = widget.performanceTrace;
    if (openTrace != null && openTrace.isRecording) {
      openTrace.finish(result: PerformanceResult.cancelled);
    }
    callAudioActivity.removeListener(_handleCallAudioActivity);
    MaintenanceActivity.instance
        .setInteractive(_maintenanceReason('call'), false);
    _disposing = true;
    dismissActionMenu();
    // 切换会话/退出会话页：取消文本选择弹层（根 Overlay 不随页面销毁）。
    MessageTextSelectionSession.dismissActive();
    WidgetsBinding.instance.removeObserver(this);
    unawaited(RoomDraftStore.shared.flush(_draftKey));
    latestMessageAnchor.dispose();
    messageListScrolling.dispose();
    roomImagePreviewCache.dispose();
    imageMemoryCache.dispose();
    thumbnailMemoryCache.dispose();
    final posterCleanup = videoPosterCache.clearAll();
    videoPosterCache.disposeRoomSession();
    unawaited(posterCleanup
        .whenComplete(_posterDisk.dispose)
        .catchError((Object _) {}));
    _identityCache.removeListener(_identityChanged);
    _identityRetryTimer?.cancel();
    _nudgeToastTimer?.cancel();
    _nudgeToast?.remove();
    final playback = _voicePlayback;
    if (playback != null) {
      unawaited(_trackMatrixOperation(
          playback.stopAll().whenComplete(playback.dispose)));
    }
    unawaited(_trackMatrixOperation(_onVoiceCancel(VoiceArmedTarget.cancel)));
    _timelineRevision.dispose();
    _showReturnLatest.dispose();
    _mentionRevision.dispose();
    replyResolver?.dispose();
    replyResolver = null;
    _observedTimelineScrollPosition?.isScrollingNotifier
        .removeListener(_onTimelineScrollActivityChanged);
    widget.navigationRequests?.removeListener(_onNavigationRequest);
    controller?.removeListener(_changed);
    MediaOutboxRecoveryService.current.removeListener(_bindMediaTimeline);
    _mediaTimeline?.dispose();
    _observedOutbox?.removeListener(_outboxChanged);
    _observedOutbox = null;
    controller?.dispose();
    final outboxSender = _outboxSender;
    if (outboxSender != null) {
      OutboxRoomSenderRegistry.shared.unregister(outboxSender);
      _outboxSender = null;
    }
    mediaMessageTimer?.cancel();
    _voiceMaxTimer?.cancel();
    _voiceTicker?.cancel();
    _readReceiptDebounce?.cancel();
    _mentionVisibilityTimer?.cancel();
    RoomMentionStore.shared.removeListener(_mentionStateChanged);
    final service = voiceService;
    if (service != null) unawaited(_trackMatrixOperation(service.dispose()));
    inputFocusNode.dispose();
    input.dispose();
    messageScrollController.removeListener(_onMessageScroll);
    _searchIndexPump?.dispose();
    final reads = ConversationReadState.shared();
    if (reads.accountId == _notificationAccount) {
      for (final roomId in _openNotificationRooms) {
        reads.setRoomOpen(roomId, open: false);
      }
    }
    _openNotificationRooms.clear();
    messageScrollController.dispose();
    super.dispose();
    _disposed.complete();
  }

  Timer? _readReceiptDebounce;
  String? _readReceiptTargetId;
  bool _readReceiptDirty = false;
  bool _readReceiptInFlight = false;
  int _readReceiptFailures = 0;

  bool get _canSyncReadReceipt =>
      _canDispatch &&
      mounted &&
      !_disposing &&
      !widget.roomLease.canceled &&
      (WidgetsBinding.instance.lifecycleState == null ||
          WidgetsBinding.instance.lifecycleState ==
              AppLifecycleState.resumed) &&
      ConversationReadState.shared().isRoomOpen(roomInfo.id);

  /// Local viewing state is independent of the SDK's server acknowledgement.
  void _syncReadReceiptWhileViewing({bool immediate = false}) {
    if (!_canSyncReadReceipt) return;
    if (_logicalTimeline is RoomVisibleReadCapability) {
      _immediateVisibleReceipt = _immediateVisibleReceipt || immediate;
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _observeVisibleReadReceipts());
      return;
    }
    final newest = controller?.newestMessage;
    if (newest == null) return;
    ConversationReadState.shared().markCleared(roomInfo.id, eventId: newest.id);
    if (_readReceiptTargetId == newest.id) return;
    _readReceiptTargetId = newest.id;
    _readReceiptDirty = true;
    if (immediate) {
      unawaited(_trackMatrixOperation(_sendReadReceipt()));
    } else {
      _scheduleReadReceipt(const Duration(milliseconds: 800));
    }
  }

  void _scheduleReadReceipt(Duration delay) {
    if (!_canSyncReadReceipt || _readReceiptInFlight) return;
    _readReceiptDebounce?.cancel();
    _readReceiptDebounce = Timer(delay, () {
      if (!_canSyncReadReceipt || !_readReceiptDirty) return;
      unawaited(_trackMatrixOperation(_sendReadReceipt()));
    });
  }

  Future<void> _sendReadReceipt() async {
    if (!_canSyncReadReceipt || _readReceiptInFlight) return;
    final timeline = controller;
    if (timeline == null) return;
    _readReceiptInFlight = true;
    _readReceiptDirty = false;
    try {
      final capability = _logicalTimeline;
      if (capability is RoomVisibleReadCapability) {
        final ids = Set<String>.of(_visibleReadIds);
        await (capability as RoomVisibleReadCapability).markReadVisible(ids);
        _visibleReadIds.removeAll(ids);
        _acknowledgedVisibleIds.addAll(ids);
        while (_acknowledgedVisibleIds.length > 2048) {
          _acknowledgedVisibleIds.remove(_acknowledgedVisibleIds.first);
        }
      } else {
        await timeline.markRead();
      }
      _readReceiptFailures = 0;
    } catch (_) {
      // Preserve the pending receipt for retry; only the Matrix SDK may advance
      // server read markers. Offline failure never invalidates cached content.
      _readReceiptDirty = true;
      _readReceiptFailures = (_readReceiptFailures + 1).clamp(1, 6);
    } finally {
      _readReceiptInFlight = false;
      if (_readReceiptDirty) {
        _scheduleReadReceipt(_readReceiptFailures == 0
            ? const Duration(milliseconds: 800)
            : Duration(seconds: 5 * _readReceiptFailures));
      }
    }
  }

  /// 上滑接近顶部（reverse 列表像素增大方向）→ 自动加载更早历史。
  /// 加载中的幂等/耗尽判定由 [RoomTimelineController.loadHistory] 负责。
  bool _latestTimelineRowIsVisible() {
    final newest = controller?.messages.lastOrNull;
    final row = _stableMessageKeys[newest?.stableId]
        ?.currentContext
        ?.findRenderObject();
    final viewport = _timelineViewportKey.currentContext?.findRenderObject();
    if (row is! RenderBox ||
        !row.attached ||
        !row.hasSize ||
        viewport is! RenderBox ||
        !viewport.hasSize) {
      return false;
    }
    return (row.localToGlobal(Offset.zero) & row.size)
        .overlaps(viewport.localToGlobal(Offset.zero) & viewport.size);
  }

  void _onMessageScroll() {
    if (_shiftingWindow || _locatingMessage) return;
    if (!messageScrollController.hasClients) return;
    final position = messageScrollController.position;
    _observeTimelineScrollActivity(position);
    final previousOffset =
        _lastTimelineScrollOffset ?? position.minScrollExtent;
    final offset = position.pixels;
    _lastTimelineScrollOffset = offset;
    // Window rebases run under _shiftingWindow and reset the previous offset
    // afterwards. Count reading distance, not the changing local pixel origin.
    _latestReadingDistance = (_latestReadingDistance + offset - previousOffset)
        .clamp(0, double.infinity);
    // Before layout, a rebased lazy sliver can still report its old estimated
    // minimum. Only reset distance when the actual newest row is on screen.
    if (!(controller?.hasLaterWindow ?? false) &&
        position.extentBefore < 80 &&
        _latestTimelineRowIsVisible()) {
      _latestReadingDistance = 0;
      _explicitHistoryReturn = false;
    }
    final threshold =
        position.viewportDimension < 600 ? 600.0 : position.viewportDimension;
    _showReturnLatest.value =
        _explicitHistoryReturn || _latestReadingDistance >= threshold;
    final towardEarlier = offset > previousOffset + .5;
    final towardLater = offset < previousOffset - .5;
    if (position.extentBefore > 80) {
      controller?.pinWindow(
          retainEventId: TimelineScrollAnchor.capture(
                  _stableMessageKeys, _timelineViewportKey)
              ?.eventId);
    }
    _observeVisibleMentions();
    if (towardLater && position.extentBefore < 120) {
      // This listener precedes ScrollNotification for a user drag. Record
      // the direction before starting the request, otherwise that matching
      // notification would invalidate the request's own generation.
      _setTimelineScrollDirection(earlier: false);
      if (controller?.hasLaterWindow ?? false) {
        _queueWindowShift(earlier: false);
        unawaited(_applyPendingWindowShift());
      } else {
        unawaited(_prefetchFutureHistory());
      }
      return;
    }
    if (towardEarlier &&
        position.extentAfter <= position.viewportDimension * 2) {
      // A bounce back from the newer edge is not an older-page gesture.
      // A real reversal has its direction recorded by the drag notification.
      if (_timelineScrollTowardEarlier == false && _scrollInteractionActive()) {
        return;
      }
      if (_timelineScrollTowardEarlier == null) {
        _setTimelineScrollDirection(earlier: true);
      }
      unawaited(_prefetchHistory());
    }
  }

  void _observeMessageScrollActivityIfAttached() {
    if (messageScrollController.hasClients) {
      _observeTimelineScrollActivity(messageScrollController.position);
    }
  }

  bool _shiftingWindow = false;
  bool? _timelineScrollTowardEarlier;
  bool _scrollInteractionActive() =>
      _userTimelineDragActive ||
      (messageScrollController.hasClients &&
          messageScrollController.position.isScrollingNotifier.value);

  void _observeTimelineScrollActivity(ScrollPosition position) {
    if (identical(_observedTimelineScrollPosition, position)) return;
    _observedTimelineScrollPosition?.isScrollingNotifier
        .removeListener(_onTimelineScrollActivityChanged);
    _observedTimelineScrollPosition = position;
    position.isScrollingNotifier.addListener(_onTimelineScrollActivityChanged);
  }

  void _onMaintenanceRecordingChanged() {
    final state = voiceRecording.state;
    MaintenanceActivity.instance.setInteractive(
        _maintenanceReason('recording'),
        state == VoiceRecordingState.recording ||
            state == VoiceRecordingState.cancelArmed ||
            state == VoiceRecordingState.textArmed ||
            state == VoiceRecordingState.sendArmed);
  }

  void _onTimelineScrollActivityChanged() {
    MaintenanceActivity.instance.setInteractive(
        _maintenanceReason('scroll'), _scrollInteractionActive());
    if (!_scrollInteractionActive()) {
      unawaited(_applyPendingWindowShift());
    }
  }

  void _queueWindowShift({required bool earlier}) {
    _pendingEarlierWindow = earlier;
  }

  void _cancelPendingTimelineWindowShift({bool clearDirection = true}) {
    controller?.cancelPendingEventLookup();
    _pendingEarlierWindow = null;
    if (clearDirection) _timelineScrollTowardEarlier = null;
    _timelineScrollGeneration++;
  }

  void _setTimelineScrollDirection({required bool earlier}) {
    if (_timelineScrollTowardEarlier == earlier) return;
    // The scroll listener can queue this direction before the matching drag
    // notification. Preserve that queue while canceling opposite/stale work.
    final matchingShift = _pendingEarlierWindow == earlier;
    _timelineScrollTowardEarlier = earlier;
    _cancelPendingTimelineWindowShift(clearDirection: false);
    if (matchingShift) _pendingEarlierWindow = earlier;
  }

  Future<void> _applyPendingWindowShift() async {
    if (_shiftingWindow ||
        (_userTimelineDragActive && _pendingEarlierWindow != true) ||
        !mounted ||
        !messageScrollController.hasClients ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    final earlier = _pendingEarlierWindow;
    if (earlier == null) return;
    final position = messageScrollController.position;
    final atRequestedEdge = earlier
        ? position.extentAfter <= position.viewportDimension * 2
        : position.extentBefore < 120;
    final hasWindow = earlier
        ? controller?.hasEarlierWindow ?? false
        : controller?.hasLaterWindow ?? false;
    if (!atRequestedEdge || !hasWindow) {
      _pendingEarlierWindow = null;
      return;
    }
    _pendingEarlierWindow = null;
    final current = controller;
    if (current == null) return;
    final retainedStableId = TimelineScrollAnchor.visibleBoundaryEventId(
        _stableMessageKeys,
        _timelineViewportKey,
        current.messages.reversed.map((m) => m.stableId),
        earlier: earlier);
    final retainedEventId = current.messages
        .where((m) => m.stableId == retainedStableId)
        .firstOrNull
        ?.id;
    // No laid-out overlap means there is no safe pixel origin to retain yet.
    if (retainedEventId == null) return;
    await _shiftWindow(earlier
        ? () => current.showEarlierWindow(retainEventId: retainedEventId)
        : () => current.showLaterWindow(retainEventId: retainedEventId));
  }

  Future<void> _shiftWindow(Future<void> Function() shift) async {
    if (_shiftingWindow || !mounted) return;
    _shiftingWindow = true;
    try {
      await traceChatOperation(
          stage: ChatDiagnosticStage.scrollAnchor,
          operation: () async {
            await shift();
            if (!mounted) return;
            _timelineRevision.value++;
            await WidgetsBinding.instance.endOfFrame;
          });
    } finally {
      _shiftingWindow = false;
      _lastTimelineScrollOffset = messageScrollController.hasClients
          ? messageScrollController.offset
          : null;
    }
  }

  Future<void> _showLatestWindow() async {
    _cancelPendingTimelineWindowShift();
    await controller?.showLatest();
    if (!mounted) return;
    _latestReadingDistance = 0;
    _explicitHistoryReturn = false;
    _showReturnLatest.value = false;
    _returningToLatest = true;
    _timelineRevision.value++;
    await WidgetsBinding.instance.endOfFrame;
    _returningToLatest = false;
    if (mounted && messageScrollController.hasClients) {
      messageScrollController
          .jumpTo(messageScrollController.position.minScrollExtent);
    }
  }

  Future<void>? _historyRequest;
  Future<void> _loadEarlier() => _historyRequest ??= () async {
        try {
          await controller?.loadHistory();
        } finally {
          _historyRequest = null;
        }
      }();

  Future<void>? _prefetchRequest;
  Future<void> _prefetchHistory() =>
      _prefetchRequest ??= _prefetchHistoryOnce().whenComplete(
        () => _prefetchRequest = null,
      );

  Future<void>? _futureHistoryRequest;
  Future<void> _prefetchFutureHistory() =>
      _futureHistoryRequest ??= _prefetchFutureHistoryOnce().whenComplete(
        () => _futureHistoryRequest = null,
      );

  Future<void> _prefetchFutureHistoryOnce() async {
    final currentController = controller;
    if (!mounted ||
        _locatingMessage ||
        _shiftingWindow ||
        currentController == null ||
        !messageScrollController.hasClients ||
        !currentController.hasFutureHistory ||
        messageScrollController.position.extentBefore >= 120 ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    final generation = _timelineScrollGeneration;
    try {
      // A forward page can append newer rows before this user gesture ends.
      // Pin first so refresh preserves the visible window until the guarded
      // guarded shift can run after finger release, including ballistic motion.
      currentController.pinWindow(
          retainEventId: TimelineScrollAnchor.capture(
                  _stableMessageKeys, _timelineViewportKey)
              ?.eventId);
      await currentController.loadFutureHistory();
    } catch (_) {
      return;
    }
    if (!mounted ||
        generation != _timelineScrollGeneration ||
        !identical(currentController, controller) ||
        ModalRoute.of(context)?.isCurrent != true ||
        !(currentController.hasLaterWindow)) {
      return;
    }
    _queueWindowShift(earlier: false);
    await _applyPendingWindowShift();
  }

  Future<void> _prefetchHistoryOnce() async {
    if (!mounted ||
        _locatingMessage ||
        _shiftingWindow ||
        !messageScrollController.hasClients ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    final metrics = messageScrollController.position;
    if (!metrics.hasContentDimensions ||
        metrics.extentAfter > metrics.viewportDimension * 2) {
      return;
    }
    if (!(controller?.hasEarlierWindow ?? false)) {
      final generation = _timelineScrollGeneration;
      final currentController = controller;
      try {
        await _loadEarlier();
      } catch (_) {
        return;
      }
      if (!mounted ||
          generation != _timelineScrollGeneration ||
          !identical(currentController, controller) ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
    }
    if (controller?.hasEarlierWindow ?? false) {
      _queueWindowShift(earlier: true);
      await _applyPendingWindowShift();
    }
  }

  void _requestWindowForUserScrollDelta(double delta) {
    if (!messageScrollController.hasClients || delta == 0) return;
    final position = messageScrollController.position;
    if (delta < 0) {
      // Any deliberate move back toward newer history supersedes an older
      // prefetch, even when this update is not yet at the newer edge.
      _setTimelineScrollDirection(earlier: false);
      if (position.extentBefore < 120) {
        if (controller?.hasLaterWindow ?? false) {
          _queueWindowShift(earlier: false);
          unawaited(_applyPendingWindowShift());
        } else {
          unawaited(_prefetchFutureHistory());
        }
      }
      return;
    }
    if (delta > 0 && position.extentAfter <= position.viewportDimension * 2) {
      _setTimelineScrollDirection(earlier: true);
      unawaited(_prefetchHistory());
    }
  }

  Size? _imageSourceSize(RoomMessageViewModel message) {
    final width = message.imageWidth;
    final height = message.imageHeight;
    return width != null && height != null && width > 0 && height > 0
        ? Size(width.toDouble(), height.toDouble())
        : null;
  }

  bool _onTimelineScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is ScrollStartNotification) {
      MaintenanceActivity.instance
          .setInteractive(_maintenanceReason('scroll'), true);
      MessageTextSelectionSession.dismissActive();
      messageListScrolling.value = true;
      if (notification.dragDetails != null) {
        latestMessageAnchor.cancelPending();
        _observeMessageScrollActivityIfAttached();
        _userTimelineDragActive = true;
        _cancelPendingTimelineWindowShift();
      }
    }
    if (notification is ScrollUpdateNotification &&
        notification.dragDetails == null &&
        _userTimelineDragActive) {
      // Finger release starts ballistic updates before ScrollEnd. The anchored
      // slivers rebase their ongoing simulation when the bounded window moves,
      // so keep admitting history without waiting for the fling to stop.
      _userTimelineDragActive = false;
    }
    if (notification is ScrollUpdateNotification &&
        notification.dragDetails != null) {
      _observeMessageScrollActivityIfAttached();
      if (!_userTimelineDragActive) {
        _userTimelineDragActive = true;
        _cancelPendingTimelineWindowShift();
      }
      _requestWindowForUserScrollDelta(notification.dragDetails!.delta.dy);
    }
    if (notification is OverscrollNotification &&
        notification.dragDetails != null) {
      _observeMessageScrollActivityIfAttached();
      if (!_userTimelineDragActive) {
        _userTimelineDragActive = true;
        _cancelPendingTimelineWindowShift();
      }
      _requestWindowForUserScrollDelta(notification.dragDetails!.delta.dy);
    }
    if (notification is ScrollEndNotification) {
      MaintenanceActivity.instance
          .setInteractive(_maintenanceReason('scroll'), false);
      messageListScrolling.value = false;
      if (_userTimelineDragActive) {
        _userTimelineDragActive = false;
        unawaited(_applyPendingWindowShift());
      }
    }
    return false;
  }

  final _timelineRevision = ValueNotifier<int>(0);
  final _showReturnLatest = ValueNotifier<bool>(false);
  double _latestReadingDistance = 0;
  bool _explicitHistoryReturn = false;
  bool _returningToLatest = false;
  int _rowPresentationRevision = 0;
  Object? _rowPresentationStamp;

  /// 引用原消息的加载状态机（单飞 + 3 秒超时 + 终局缓存 + 点击重试）。
  ///
  /// 与 `controller.findMessage` 的分工：本机 timeline 命中的引用直接渲染；
  /// 窗口外的引用（例如引用了 1000 条以前的消息）在这里按 event_id 解析，
  /// 成功写入 `MessageTimelineCache`，失败落到可重试的明确状态——绝不留下
  /// 永久的「原消息加载中」。
  ReplyMessageResolver? replyResolver;

  /// 本轮已排队的引用解析扫描，避免每帧重复排队。
  bool _replySweepScheduled = false;
  final _visibleIndex = <String, int>{};
  final _rowCache = <String,
      (
    RoomMessageViewModel,
    DateTime?,
    RoomMessageViewModel?,
    ReplyMessageStatus,
    Widget,
    (MediaOutboxStage?, String?)
  )>{};

  List<RoomMessageViewModel> _visibleMessages() {
    final all = controller?.messages ??
        ([
          ..._earlyPhotos.values,
          for (final row in _earlyTextRows.values)
            RoomMessageViewModel(
                id: row.txid,
                transactionId: row.txid,
                senderId: row.accountId,
                text: row.content,
                isOwn: true,
                timestamp: row.createdAt,
                replyToEventId: row.replyToEventId,
                replyExcerpt: row.replyExcerpt,
                deliveryState: roomDeliveryStateOf(row.status)),
        ]..sort((a, b) => a.timestamp.compareTo(b.timestamp)));
    final messages = hiddenEvents?.visibleItems(roomInfo.id, all,
            eventId: (m) => m.id, eventTimestamp: (m) => m.timestamp) ??
        all;
    _visibleIndex.clear();
    for (var i = 0; i < messages.length; i++) {
      _visibleIndex[messages[i].stableId] = i;
    }
    final ids = {for (final m in messages) m.id};
    _rowCache.removeWhere((id, _) => !_visibleIndex.containsKey(id));
    _stableMessageKeys.removeWhere((id, _) => !_visibleIndex.containsKey(id));
    messageKeys.removeWhere((id, _) => !ids.contains(id));
    _scheduleReplyResolutionSweep(messages);
    return messages;
  }

  /// 当前引用的加载状态：本机 timeline 命中即成功，否则取状态机结果。
  ReplyMessageResolution _replyResolution(String targetEventId) {
    final local = controller?.findMessage(targetEventId);
    if (local != null) return ReplyMessageResolution.resolved(local);
    final state = replyResolver?.stateOf(targetEventId);
    // A loaded resolver entry cannot override source invalidation or hiding.
    return state == null || state.isLoaded
        ? const ReplyMessageResolution.loading()
        : state;
  }

  void _replyResolutionChanged() {
    if (!mounted || _disposing) return;
    _timelineRevision.value++;
  }

  /// 为可见消息中尚未命中的引用目标排队一次解析（每帧最多一批）。
  ///
  /// 扫描在 build 期间只做只读判定，真正的请求放到帧后执行，避免在
  /// build 中触发 `_timelineRevision` 变更。
  void _scheduleReplyResolutionSweep(List<RoomMessageViewModel> messages) {
    final resolver = replyResolver;
    if (resolver == null || _replySweepScheduled || _disposing) return;
    final pending = <String>[];
    final seen = <String>{};
    for (final message in messages) {
      final target = message.replyToEventId;
      if (target == null || !seen.add(target)) continue;
      if (controller?.findMessage(target) != null) continue;
      final state = resolver.stateOf(target);
      if (state != null && state.isSettled && !state.isLoaded) continue;
      pending.add(target);
    }
    if (pending.isEmpty) return;
    _replySweepScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _replySweepScheduled = false;
      if (!mounted || _disposing) return;
      for (final target in pending) {
        if (controller?.findMessage(target) != null) continue;
        if (resolver.stateOf(target)?.isLoaded == true) resolver.forget(target);
        unawaited(resolver.resolve(target));
      }
    });
  }

  Widget _cachedMessageRow(RoomMessageViewModel message, DateTime? previous) {
    final reply = message.replyToEventId == null
        ? null
        : controller?.findMessage(message.replyToEventId!);
    final resolution = message.replyToEventId == null
        ? const ReplyMessageResolution.loading()
        : _replyResolution(message.replyToEventId!);
    final cached = _rowCache[message.stableId];
    final mediaTask = _mediaTimeline?.tasks[message.stableId];
    final mediaPresentation = (mediaTask?.stage, mediaTask?.failure);
    final sameReply = cached?.$3 == null
        ? reply == null
        : reply != null && cached!.$3!.samePresentation(reply);
    if (cached != null &&
        identical(cached.$1, message) &&
        cached.$2 == previous &&
        cached.$4 == resolution.status &&
        cached.$6 == mediaPresentation &&
        sameReply) {
      return cached.$5;
    }
    final row = KeyedSubtree(
        key: ValueKey(message.stableId),
        child: Padding(
            key: messageKeys[message.id] =
                _stableMessageKeys.putIfAbsent(message.stableId, GlobalKey.new),
            padding: const EdgeInsets.only(bottom: WeChatSpacing.sm),
            child: Stack(clipBehavior: Clip.none, children: [
              if (selection.active &&
                  selection.selectedIds.contains(message.id))
                Positioned(
                  left: -WeChatSpacing.md,
                  right: -WeChatSpacing.md,
                  top: -4,
                  bottom: -4,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      key:
                          ValueKey('message-selection-highlight-${message.id}'),
                      decoration: BoxDecoration(
                        color:
                            WeChatColors.resolve(context, WeChatColors.divider),
                      ),
                    ),
                  ),
                ),
              // 规格 #3：高亮背景从屏幕左缘覆盖到右缘（负偏移抵消列表
              // 水平内边距），上下各外扩 4pt——正好到相邻气泡 8pt 间隙的
              // 中线，不会覆盖相邻消息；闪烁后归零，不残留。
              Positioned(
                left: -WeChatSpacing.md,
                right: -WeChatSpacing.md,
                top: -4,
                bottom: -4,
                child: IgnorePointer(
                  child: MessageHighlightPulse(
                    active: highlightedMessageId == message.id,
                    child: DecoratedBox(
                        decoration: BoxDecoration(
                            color: highlightedMessageId == message.id
                                ? WeChatColors.resolve(
                                    context, WeChatColors.divider)
                                : const Color(0x00000000))),
                  ),
                ),
              ),
              _messageRow(message, previous),
            ])));
    _rowCache[message.stableId] =
        (message, previous, reply, resolution.status, row, mediaPresentation);
    return row;
  }

  Object? _timelineBuildStamp;
  Widget? _retainedTimeline;

  void _observeReadableFrame(List<RoomMessageViewModel> messages) {
    final trace = widget.performanceTrace;
    if (trace == null ||
        !trace.awaitsRoomReadableFrame ||
        messages.isEmpty ||
        (errorMessage != null && controller != null)) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _disposing ||
          widget.roomLease.canceled ||
          !trace.awaitsRoomReadableFrame ||
          ModalRoute.of(context)?.isCurrent == false) {
        return;
      }
      // The timeline projection excludes encrypted placeholders. Require an
      // actual synced text bubble intersecting the laid-out viewport.
      final visibleText = TimelineScrollAnchor.visibleBoundaryEventId(
        _stableMessageKeys,
        _timelineViewportKey,
        messages.reversed
            .where((message) =>
                message.kind == RoomMessageKind.text &&
                !message.isRecalled &&
                !message.isSdkLocalEcho &&
                message.text.trim().isNotEmpty)
            .map((message) => message.stableId),
        earlier: true,
      );
      if (visibleText != null) trace.recordRoomReadableFrame();
    });
  }

  Widget _buildTimeline() {
    // Keep only the current bounded timeline subtree. Composer/IME changes can
    // relayout it through normal constraints without filtering, reindexing or
    // rebuilding its sliver delegates. Content and presentation still invalidate.
    final stamp = (
      _timelineRevision.value,
      _rowPresentationStamp,
      errorMessage,
      quoteReturnMessageId,
      _shiftingWindow,
    );
    if (stamp == _timelineBuildStamp && _retainedTimeline != null) {
      return _retainedTimeline!;
    }
    _timelineBuildStamp = stamp;
    final messages = _visibleMessages();
    _observeReadableFrame(messages);
    final list = GestureDetector(
      key: _timelineViewportKey,
      behavior: HitTestBehavior.translucent,
      onTap: _dismissComposerExtensions,
      child: errorMessage != null && (controller != null || messages.isEmpty)
          ? Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
              Text(errorMessage!),
              if (controller == null && !widget.roomLease.canceled)
                CupertinoButton(
                    onPressed: () {
                      if (_disposing ||
                          widget.roomLease.canceled ||
                          errorMessage == null) {
                        return;
                      }
                      setState(() => errorMessage = null);
                      unawaited(_trackMatrixOperation(_load()));
                    },
                    child: const Text('重试读取')),
            ]))
          : messages.isEmpty
              ? (controller == null
                  ? const SizedBox.expand(key: Key('room-history-pending'))
                  : const Center(child: Text('暂无消息')))
              : NotificationListener<ScrollNotification>(
                  onNotification: _onTimelineScrollNotification,
                  child: AnchoredTimelineList(
                    controller: messageScrollController,
                    eventIds: messages.reversed.map((m) => m.stableId).toList(),
                    messageKeys: _stableMessageKeys,
                    onOriginRebased: (delta) {
                      final previous = _lastTimelineScrollOffset;
                      if (previous != null) {
                        _lastTimelineScrollOffset = previous + delta;
                      }
                    },
                    latestFollowRequested: () =>
                        latestMessageAnchor.followingLatest,
                    returnToLatestRequested: () => _returningToLatest,
                    followLatest: !_shiftingWindow &&
                        !(controller?.hasLaterWindow ?? false) &&
                        !(controller?.isViewingHistoryContext ?? false),
                    padding: const EdgeInsets.symmetric(
                      horizontal: WeChatSpacing.md,
                      vertical: WeChatSpacing.sm,
                    ),
                    itemBuilder: (_, reverseIndex) {
                      final index = messages.length - reverseIndex - 1;
                      final message = messages[index];
                      final previous = index == 0
                          ? controller?.previousTimestamp(message.id)
                          : messages[index - 1].timestamp;
                      return _cachedMessageRow(message, previous);
                    },
                  ),
                ),
    );
    return _retainedTimeline = Stack(children: [
      Positioned.fill(child: list),
      // 规格 #4：“回到引用位置”弹窗——屏幕右下方、输入框之上，
      // 样式与 @提醒弹窗（MentionBannerButton）完全一致。
      if (quoteReturnMessageId != null)
        Positioned(
          right: 12,
          bottom: 76,
          child: QuoteReturnBannerButton(
            key: const Key('quote-return-banner-button'),
            onTap: () => unawaited(_returnToQuoteOrigin()),
          ),
        ),
      Positioned(
          right: 12,
          bottom: 12,
          child: ValueListenableBuilder<bool>(
            valueListenable: _showReturnLatest,
            builder: (context, show, _) => show
                ? ModernActionButton(
                    key: const Key('timeline-return-latest'),
                    onPressed: _showLatestWindow,
                    icon: CupertinoIcons.arrow_down_to_line,
                    label: '回到最新消息')
                : const SizedBox.shrink(),
          )),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    // Composer/keyboard/toast updates retain message widgets and their image
    // streams. Invalidate only when row presentation actually changes.
    final selected = selection.selectedIds.toList()..sort();
    final stamp = (
      _rowPresentationRevision,
      _canDispatch,
      contactsByMatrixId,
      ownProfile,
      peer,
      CupertinoTheme.of(context),
      MediaQuery.textScalerOf(context),
      selection.active,
      Object.hashAll(selected),
      highlightedMessageId,
      _flashViewed,
      Object.hashAll(recalledDrafts.entries.map((e) => (e.key, e.value))),
    );
    if (stamp != _rowPresentationStamp) {
      _rowPresentationStamp = stamp;
      _rowCache.clear();
    }
    final allMessages = controller?.messages ?? const <RoomMessageViewModel>[];
    final messages = selection.active
        ? (hiddenEvents?.visibleItems(
              roomInfo.id,
              allMessages,
              eventId: (message) => message.id,
              eventTimestamp: (message) => message.timestamp,
            ) ??
            allMessages)
        : const <RoomMessageViewModel>[];
    final titleContact = isGroup ? peer : _directDetailsContact;
    final page = WeChatPageScaffold.navigation(
      backgroundColor: WeChatColors.pageBackground(context),
      navigationBar: CupertinoNavigationBar(
        backgroundColor: WeChatColors.navigationBackground(context),
        automaticBackgroundVisibility: false,
        enableBackgroundFilterBlur: false,
        middle: CupertinoButton(
          padding: EdgeInsets.zero,
          onPressed: !_canOpenDetails || titleContact == null
              ? null
              : () => _openContact(titleContact),
          child: WeChatNavTitle(
            _navigationTitle,
            supportIdentities:
                isGroup || !_canDispatch ? null : _supportIdentities,
            matrixUserId: isGroup || roomInfo.directIdentityConflict
                ? null
                : (roomInfo.directPeerId ?? peer?.matrixUserId),
          ),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            CupertinoButton(
              key: const Key('chat-details'),
              padding: const EdgeInsets.symmetric(horizontal: 4),
              onPressed: !_canOpenDetails
                  ? null
                  : () => _trackAction(_openConversationDetails),
              child: const Icon(ChangliaoIcons.more,
                  size: 22, semanticLabel: '更多'),
            ),
          ],
        ),
      ),
      child: SafeArea(
        child: Stack(
          children: [
            Column(
              children: [
                if (isGroup && _canDispatch)
                  GroupAnnouncementBanner(
                    service: announcementService,
                    dismissalScope: roomInfo.currentUserId == null
                        ? null
                        : jsonEncode([roomInfo.currentUserId, roomInfo.id]),
                  ),
                Expanded(
                  child: ValueListenableBuilder<int>(
                    valueListenable: _timelineRevision,
                    builder: (_, __, ___) => _buildTimeline(),
                  ),
                ),
                if (controller == null &&
                    errorMessage != null &&
                    _earlyTextRows.isNotEmpty)
                  Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Text(errorMessage!),
                    CupertinoButton(
                        onPressed: () {
                          if (_disposing ||
                              widget.roomLease.canceled ||
                              errorMessage == null) {
                            return;
                          }
                          setState(() => errorMessage = null);
                          unawaited(_trackMatrixOperation(_load()));
                        },
                        child: const Text('重试读取')),
                  ]),
                if (mediaMessage != null)
                  AnimatedOpacity(
                    opacity: mediaMessageVisible ? 1 : 0,
                    duration: const Duration(milliseconds: 500),
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 6),
                      color: WeChatColors.navigationBackground(context),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Flexible(
                            child: Text(mediaMessage!,
                                textAlign: TextAlign.center,
                                style: const TextStyle(fontSize: 12)),
                          ),
                        ],
                      ),
                    ),
                  ),
                if (replyingTo != null && !selection.active)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                    color: CupertinoTheme.of(context).barBackgroundColor,
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            '引用：${replyingTo!.text}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: WeChatColors.textSecondary,
                            ),
                          ),
                        ),
                        CupertinoButton(
                          padding: EdgeInsets.zero,
                          minimumSize: const Size.square(36),
                          onPressed: () => setState(() {
                            replyingTo = null;
                            _selectedReplyExcerpt = null;
                          }),
                          child: const Icon(CupertinoIcons.xmark, size: 18),
                        ),
                      ],
                    ),
                  ),
                if (selection.active)
                  MessageSelectionBar(
                    count: selection.selectedIds.length,
                    canForward: selection.canForward(
                      (eventId) => _isForwardable(eventId, messages),
                    ),
                    onForward: () => _forwardMessages([
                      for (final id in selection.selectedIds)
                        if (controller?.findMessage(id)
                            case final RoomMessageViewModel message)
                          message,
                    ]),
                    onCopy: () => unawaited(_copySelectedMessages()),
                    onDelete: _deleteSelection,
                    onCancel: () => setState(selection.exit),
                  )
                else ...[
                  if (widget.readOnly)
                    const Padding(
                      key: Key('room-read-only-notice'),
                      padding: EdgeInsets.symmetric(vertical: 14),
                      child: Center(
                        child: Text('该消息来自历史会话，仅可查看',
                            style: TextStyle(
                                fontSize: 13,
                                color: CupertinoColors.systemGrey)),
                      ),
                    )
                  else ...[
                    ChatComposerBar(
                      key: const ValueKey('room-composer'),
                      controller: input,
                      focusNode: inputFocusNode,
                      panel: composerPanel,
                      onMore: () => _togglePanel(ComposerPanel.more),
                      onVoice: _toggleVoice,
                      onEmoji: () => _togglePanel(ComposerPanel.emoji),
                      onSend: !_canTapSend ? null : () => _trackAction(_send),
                      onSubmitted: (_) => _send(),
                      voiceField: WeChatHoldToTalk(
                        controller: voiceRecording,
                        onStart: () => _trackAction(_onVoiceStart),
                        onStop: (target) =>
                            _trackAction(() => _onVoiceStop(target)),
                        onCancel: (target) =>
                            _trackAction(() => _onVoiceCancel(target)),
                      ),
                      onInputTap: _dismissEmojiPanelForInput,
                    ),
                  ],
                  if (composerPanel == ComposerPanel.more)
                    TapRegion(
                      // 点击面板内不收起；面板外（输入框/消息列表等）任何
                      // 按下即收起，且不拦截该次点击的原有交互（TapRegion
                      // 不消费事件：输入框仍聚焦、列表仍可滚动/选择）。
                      groupId: chatComposerPanelGroupId,
                      onTapOutside: (_) => _dismissComposerExtensions(),
                      child: ChatMorePanel(
                        photosOnly: !_canDispatch,
                        onSelected: (action) =>
                            _trackAction(() => _handleMoreAction(action)),
                        onCameraLongPress: _canDispatch
                            ? () => _trackAction(_startVideoCapture)
                            : null,
                        onTools: () => _togglePanel(ComposerPanel.tools),
                      ),
                    ),
                  if (composerPanel == ComposerPanel.tools)
                    TapRegion(
                      groupId: chatComposerPanelGroupId,
                      onTapOutside: (_) => _dismissComposerExtensions(),
                      child: AccountToolsPanel(
                        key: ValueKey((
                          widget.api,
                          widget.api.sessionEpoch,
                          roomInfo.currentUserId
                        )),
                        load: widget.api.activatedChatTools,
                        activate: widget.api.activateChatTool,
                        tools: {
                          'stats': statisticsChatTool,
                          'betting': ChatTool(
                            id: 'betting',
                            name: '下注助手',
                            icon: CupertinoIcons.square_grid_2x2,
                            onTap: () => showCupertinoDialog<void>(
                              context: context,
                              builder: (dialogContext) => CupertinoAlertDialog(
                                title: const Text('下注助手'),
                                content: const Text('功能开发中'),
                                actions: [
                                  CupertinoDialogAction(
                                      child: const Text('关闭'),
                                      onPressed: () =>
                                          Navigator.pop(dialogContext))
                                ],
                              ),
                            ),
                          ),
                        },
                        onToolSelected: (tool) {
                          _dismissComposerExtensions();
                          tool.onTap();
                        },
                      ),
                    ),
                  if (composerPanel == ComposerPanel.emoji)
                    TapRegion(
                      groupId: chatComposerPanelGroupId,
                      onTapOutside: (_) => _dismissComposerExtensions(),
                      child: SizedBox(
                        height: 280,
                        child: ChatEmojiPanel(
                          accountId: roomInfo.currentUserId,
                          onEmojiSelected: _insertEmoji,
                          onDynamicEmojiSelected: (char) =>
                              _trackAction(() => _sendDynamicEmoji(char)),
                          customItems: customEmojiItems,
                          onCustomSelected: (item) =>
                              _trackAction(() => _sendCustomEmoji(item)),
                          onCustomRemoved: (item) =>
                              _trackAction(() => _removeCustomEmoji(item)),
                        ),
                      ),
                    ),
                  if (composerPanel == ComposerPanel.mention)
                    WeChatMentionPanel(
                      options: _mentionMembers(),
                      avatarBuilder: (context, option) {
                        final identity = _identityCache.resolveIdentity(
                            matrixUserId: option.id,
                            displayName: option.primaryName);
                        return MatrixUserAvatar(
                          avatarMedia: widget.roomLease,
                          nickname: identity.displayName,
                          fallbackSeed: identity.cacheKey,
                          matrixAvatarUri: identity.avatarIsKnown
                              ? null
                              : _member(option.id).avatarUri,
                          fallbackAvatarUrl: identity.avatarUrl,
                          diagnosticSource: 'mention-member-picker',
                          size: 36,
                        );
                      },
                      canMentionAll: _canMentionAll,
                      onSelect: _insertMention,
                    ),
                ],
              ],
            ),
            // 覆盖层常驻挂载、由控制器监听驱动显隐：
            // 按下瞬间 start() 通知监听器，同帧渲染，不等录音启动回调，
            // 也不依赖本组件因其他原因 setState。
            Positioned.fill(
              child: ListenableBuilder(
                listenable: voiceRecording,
                builder: (context, _) {
                  final state = voiceRecording.state;
                  final visible = state == VoiceRecordingState.recording ||
                      state == VoiceRecordingState.cancelArmed ||
                      state == VoiceRecordingState.textArmed ||
                      state == VoiceRecordingState.sendArmed;
                  return visible
                      ? VoiceRecordingOverlay(
                          controller: voiceRecording,
                          elapsed: _voiceElapsed,
                        )
                      : const SizedBox.shrink();
                },
              ),
            ),
            if (isGroup)
              Positioned(
                  top: 4,
                  right: 8,
                  child: ValueListenableBuilder<int>(
                      valueListenable: _mentionRevision,
                      builder: (_, __, ___) =>
                          unreadMentions?.hasPending ?? false
                              ? MentionBannerButton(onTap: () {
                                  final target = unreadMentions?.nextJumpTarget;
                                  if (target != null) {
                                    unawaited(_scrollToMessage(target));
                                  }
                                })
                              : const SizedBox.shrink())),
          ],
        ),
      ),
    );
    return ConversationFocusScope(child: page);
  }
}

/// 群成员头衔徽标（QQ 式）：群主橙红、管理员蓝，圆角小标签。
final class _RoleBadge extends StatelessWidget {
  const _RoleBadge({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(3),
        ),
        child: Text(
          label,
          style: const TextStyle(
            fontSize: 10,
            height: 1.2,
            color: CupertinoColors.white,
          ),
        ),
      );
}

/// One future per mounted grid cell; rebuilding must not restart downloads.
final class _SearchMediaThumbnail extends StatefulWidget {
  const _SearchMediaThumbnail(
      {super.key, required this.load, required this.allowed});
  final Future<Uint8List?> Function(SearchMediaDemand) load;
  final bool Function() allowed;
  @override
  State<_SearchMediaThumbnail> createState() => _SearchMediaThumbnailState();
}

final class _SearchMediaThumbnailState extends State<_SearchMediaThumbnail> {
  final _demand = SearchMediaDemand();
  late Future<Uint8List?> _pending = widget.load(_demand);

  @override
  void dispose() {
    _demand.release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List?>(
        future: _pending,
        builder: (context, snapshot) {
          final bytes = widget.allowed() ? snapshot.data : null;
          if (bytes != null) {
            return Image(
                image: boundedChatImageProvider(bytes, maxEdge: 360),
                fit: BoxFit.contain);
          }
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(child: CupertinoActivityIndicator());
          }
          return Center(
              child: CupertinoButton(
                  padding: EdgeInsets.zero,
                  onPressed: !widget.allowed()
                      ? null
                      : () => setState(() {
                            _pending = widget.load(_demand);
                          }),
                  child: const Icon(CupertinoIcons.arrow_clockwise,
                      color: WeChatColors.textTertiary)));
        },
      );
}
