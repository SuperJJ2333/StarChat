import 'dart:async';

import '../contacts/contact_actions.dart';
import 'package:flutter/cupertino.dart';

import '../../core/business_api_client.dart';
import '../../core/performance_trace.dart';
import '../matrix/conversation_presentation.dart';
import '../matrix/decryption_state_controller.dart';
import '../matrix/matrix_e2ee_client.dart';
import '../matrix/matrix_user_avatar.dart';
import '../../ui/components/user_avatar.dart';
import '../../ui/components/wechat_gradient_divider.dart';
import '../../ui/components/wechat_list_tile.dart';
import '../../ui/components/wechat_scaffold.dart';
import '../../ui/foundation/wechat_tokens.dart';
import '../contacts/contact_models.dart';
import '../contacts/contacts_page.dart';
import '../matrix/profile_repository.dart';
import '../matrix/room_visibility_policy.dart';
import 'global_search_controller.dart';
import 'global_search_avatar.dart';
import 'global_search_index.dart';
import 'global_search_models.dart';
import 'local_message_search_repository.dart';
import '../matrix/chat_search_query_controller.dart'
    show buildHighlightSnippet, formatSearchResultTime;
import '../../ui/motion/motion_page_route.dart';

/// 打开房间的统一回调：由组合根注入（RoomOpeningPolicy → 协调器）。
///
/// **必填**（非 optional）：搜索结果里的"群聊/聊天记录"必须能打开，且三个
/// Tab（消息 / 通讯录 / 发现）能力完全一致——架构审计发现通讯录与发现 Tab
/// 未注入该回调，同一功能在不同 Tab 行为分叉。
typedef GlobalSearchRoomOpenCallback = Future<void> Function(
  GlobalSearchRoomResult room, {
  String? anchorEventId,
});

/// 全局搜索（device-side，typed results）：
/// - 联系人：本机身份缓存投影（备注/昵称优先）；
/// - 群聊：仅 `!isDirect`，可点击进入会话语义由调用方注入的 openRoom 承担；
/// - 聊天记录：真正的本地历史搜索（[LocalMessageSearchRepository] 的账号维度
///   本机索引，已解密正文；未注入仓库时退回 [GlobalSearchIndex.shared]），
///   按会话聚合；单条命中直接打开并定位，多条进入会话内结果页。
///
/// 安全：查询词与明文都不离开设备；页面不调用任何 Business API，
/// 本机历史回填只读设备上已加密的 Matrix 本地库。
final class GlobalSearchPage extends StatefulWidget {
  const GlobalSearchPage({
    super.key,
    required this.api,
    required this.onOpenRoom,
    this.matrix,
    this.avatarMedia,
    this.identityCache,
    this.contactActions,
    this.contactsLoader,
    this.roomsLoader,
    this.index,
    this.repository,
    this.visibility,
    this.debounce = const Duration(milliseconds: 250),
    this.sectionLimit = 3,
    this.performanceTrace,
    this.searchPerformanceTrace,
  });
  final BusinessApiClient api;
  final PerformanceTrace? performanceTrace;
  final PerformanceTrace? searchPerformanceTrace;
  final ContactActions? contactActions;
  final ProfileRepository? identityCache;

  /// 搜索入口统一数据源：提供 Matrix 客户端时页面自行加载会话快照。
  final MatrixSdkE2eeClient? matrix;
  final AvatarMediaCapability? avatarMedia;
  final Future<List<ContactSummary>> Function()? contactsLoader;

  /// 会话快照 → typed 房间结果（可注入，测试用）。
  final Future<List<GlobalSearchRoomResult>> Function()? roomsLoader;

  /// 本地已解密聊天记录索引（默认会话级单例）。
  final GlobalSearchIndex? index;

  /// 账号维度的本机历史搜索仓库（默认 [LocalMessageSearchRepository.shared]；
  /// 显式传入 [index] 时不再使用共享仓库，保持既有调用方语义）。
  final LocalMessageSearchRepository? repository;

  /// 打开房间（含 anchor 定位）——**必填**。消息 / 通讯录 / 发现三个 Tab
  /// 统一注入组合根的打开实现（RoomOpeningPolicy → 协调器）；
  /// 搜索页自身不复制一套开会话逻辑。
  final GlobalSearchRoomOpenCallback onOpenRoom;

  /// 可见性策略（可选注入，测试用）。默认为空 → 从 Matrix accountData 解析
  /// 控制房间，见 [roomVisibility]。生产不注入即走权威来源。
  final RoomVisibilityPolicy? visibility;

  final Duration debounce;
  final int sectionLimit;

  @override
  State<GlobalSearchPage> createState() => _GlobalSearchPageState();
}

typedef _HistoryScope = ({int query, String? account, String? matrixUser});

final class _GlobalSearchPageState extends State<GlobalSearchPage> {
  final _historyRouteChanges = StreamController<void>.broadcast();
  _HistoryScope get _historyScope => (
        query: _queryGeneration,
        account: _repository?.accountKey,
        matrixUser: widget.matrix?.userId
      );
  late GlobalSearchController controller;
  Future<List<ContactSummary>>? contacts;
  late final PerformanceTrace _performanceTrace = widget.performanceTrace ??
      PerformanceTrace.start(
          operation: PerformanceOperationType.searchPageOpen);
  PerformanceTrace? _searchTrace;
  bool _injectedSearchTraceUsed = false;
  bool _firstQueryObserved = false;
  bool _firstFrameRendered = false;
  bool _initialSourcesSettled = false;
  bool _initialSourcesFailed = false;
  bool _queryContactsDone = false;
  bool _queryRenderScheduled = false;
  int _queryGeneration = 0;
  int _roomGeneration = 0;
  int _roomLoadSequence = 0;
  bool _awaitingRepositoryBinding = false;
  final Map<String, GlobalSearchRoomResult> _currentRooms = {};

  AvatarMediaCapability? get _avatarMedia =>
      widget.avatarMedia ?? widget.matrix;

  bool get _repositoryOwnerMismatch {
    final account = _repository?.accountKey;
    return widget.matrix != null &&
        account != null &&
        account != widget.matrix!.userId;
  }

  void _finishPageTrace() {
    if (!_firstFrameRendered || !_initialSourcesSettled) return;
    if (!_initialSourcesFailed) {
      _performanceTrace.mark(PerformanceStage.contentReady);
    }
    _performanceTrace.finish(
      result: _initialSourcesFailed
          ? PerformanceResult.failed
          : PerformanceResult.success,
    );
  }

  void _queryChanged(String value) {
    if (value.trim() != controller.query.trim()) {
      _searchTrace?.dispose();
      _searchTrace = null;
      _firstQueryObserved = false;
      _queryContactsDone = false;
      _queryRenderScheduled = false;
      _queryGeneration++;
    }
    controller.setQuery(value);
  }

  void _finishFirstQuery(PerformanceResult result) {
    final trace = _searchTrace;
    if (trace == null || _firstQueryObserved) return;
    if (result == PerformanceResult.success) {
      trace.mark(PerformanceStage.renderResults);
    }
    trace.finish(result: result);
    _searchTrace = null;
    _firstQueryObserved = true;
  }

  void _scheduleFirstQueryRender() {
    if (_queryRenderScheduled) return;
    _queryRenderScheduled = true;
    final trace = _searchTrace;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !identical(_searchTrace, trace) ||
          _firstQueryObserved ||
          controller.loading ||
          controller.isBlank ||
          controller.error != null) {
        return;
      }
      _finishFirstQuery(PerformanceResult.success);
    });
  }

  /// 显式注入 index（既有测试/调用方）时不接管仓库；否则默认共享仓库。
  LocalMessageSearchRepository? get _repository =>
      widget.repository ??
      (widget.index == null ? LocalMessageSearchRepository.shared : null);

  /// 生效的可见性策略：注入优先，否则从 Matrix accountData 解析
  /// （roomId + accountData，不用展示名）。
  RoomVisibilityPolicy get _visibility =>
      widget.visibility ??
      RoomVisibilityPolicy.forRoomIds(
          widget.matrix?.controlRoomIds ?? const <String>{});

  GlobalSearchController _newController(
          LocalMessageSearchRepository? repository) =>
      GlobalSearchController(
        loadContacts: _loadContacts,
        loadRooms: _loadRooms,
        index: widget.index ?? repository?.index ?? GlobalSearchIndex.shared,
        repository: repository,
        searchTrace: () => _searchTrace,
        debounce: widget.debounce,
        sectionLimit: widget.sectionLimit,
        primaryRoomIdOf: widget.matrix?.logicalPrimaryRoomIdSync,
      );

  @override
  void initState() {
    super.initState();
    _performanceTrace.mark(PerformanceStage.routeEnter);
    widget.identityCache?.addListener(_identityChanged);
    contacts = _loadContactSummaries();
    if (widget.identityCache != null) {
      unawaited(_performanceTrace
          .runChildOperations(widget.identityCache!.refreshContactsQuietly));
    }
    final repository = _repository;
    controller = _newController(repository)..addListener(_changed);
    _awaitingRepositoryBinding = _repositoryOwnerMismatch;
    // 打开搜索页即触发一次**有界的本机库回填**（零网络、每账号一次）。
    final sourceFutures = <Future<void>>[
      contacts!.then<void>((_) {}),
    ];
    if (repository != null && repository.isAttached) {
      sourceFutures.add(repository.ensureBackfilled().then<void>((_) {}));
    }
    unawaited(Future.wait(sourceFutures).then<void>((_) {
      if (!mounted) return;
      _initialSourcesSettled = true;
      _finishPageTrace();
    }, onError: (Object _, StackTrace __) {
      if (!mounted) return;
      _initialSourcesSettled = true;
      _initialSourcesFailed = true;
      _finishPageTrace();
    }));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _firstFrameRendered = true;
      _performanceTrace.mark(PerformanceStage.firstFrameRendered);
      _finishPageTrace();
    });
  }

  void _changed() {
    _historyRouteChanges.add(null);
    if (_awaitingRepositoryBinding && !_repositoryOwnerMismatch) {
      _awaitingRepositoryBinding = false;
      if (!controller.isBlank) unawaited(controller.refresh());
    }
    final trace = _searchTrace;
    if (trace != null && !_firstQueryObserved && !controller.isBlank) {
      if (controller.error != null) {
        _finishFirstQuery(PerformanceResult.failed);
      } else if (!controller.loading) {
        if (_queryContactsDone) _scheduleFirstQueryRender();
      }
    }
    if (mounted) setState(() {});
  }

  /// 联系人快照：立即挂接错误处理，避免在搜索订阅之前产生未处理的异步错误
  /// （矩阵暂不可用时页面必须安全降级而不是崩溃）。
  Future<List<ContactSummary>> _loadContactSummaries() {
    final future = widget.contactsLoader?.call() ??
        (widget.identityCache == null
            ? _performanceTrace.runChildOperations(widget.api.listContacts)
            : Future.value(widget.identityCache!.contacts));
    unawaited(future.then<void>((_) {}, onError: (Object _, StackTrace __) {}));
    return future;
  }

  void _identityChanged() {
    if (!mounted) return;
    setState(() {
      contacts = Future.value(widget.identityCache!.contacts);
    });
    unawaited(controller.refreshContacts());
  }

  @override
  void didUpdateWidget(covariant GlobalSearchPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final ownerChanged = oldWidget.matrix != widget.matrix ||
        oldWidget.identityCache != widget.identityCache ||
        oldWidget.repository != widget.repository ||
        oldWidget.index != widget.index;
    if (oldWidget.identityCache != widget.identityCache) {
      oldWidget.identityCache?.removeListener(_identityChanged);
      widget.identityCache?.addListener(_identityChanged);
    }
    if (ownerChanged) {
      contacts = _loadContactSummaries();
      _roomGeneration++;
      _roomLoadSequence++;
      _currentRooms.clear();
      final query = controller.query;
      controller.removeListener(_changed);
      controller.dispose();
      _searchTrace?.dispose();
      _searchTrace = null;
      _firstQueryObserved = false;
      _queryContactsDone = false;
      _queryRenderScheduled = false;
      _queryGeneration++;
      controller = _newController(_repository);
      _awaitingRepositoryBinding = _repositoryOwnerMismatch;
      if (query.isNotEmpty) controller.setQuery(query);
      controller.addListener(_changed);
      _historyRouteChanges.add(null);
    }
  }

  @override
  void dispose() {
    unawaited(_historyRouteChanges.close());
    _roomGeneration++;
    _roomLoadSequence++;
    _currentRooms.clear();
    widget.identityCache?.removeListener(_identityChanged);
    _performanceTrace.dispose();
    _searchTrace?.dispose();
    if (!_injectedSearchTraceUsed) widget.searchPerformanceTrace?.dispose();
    controller.removeListener(_changed);
    controller.dispose();
    super.dispose();
  }

  String _name(ContactSummary item) =>
      widget.identityCache
          ?.resolveIdentity(
              userId: item.userId,
              matrixUserId: item.matrixUserId,
              username: item.username,
              nickname: item.nickname)
          .displayName ??
      item.displayName;

  /// 联系人结果来自本机身份缓存（不发起网络明文检索）。
  Future<List<GlobalSearchContactResult>> _loadContacts() async {
    final generation = _queryGeneration;
    final loaded = await (contacts ?? Future.value(const <ContactSummary>[]));
    if (generation == _queryGeneration) _queryContactsDone = true;
    return [
      for (final item in loaded)
        GlobalSearchContactResult(
          userId: item.userId,
          displayName: _name(item),
          username: item.username,
          nickname: item.nickname,
          avatarUrl: item.avatarUrl,
          cacheKey: widget.identityCache
              ?.resolveIdentity(userId: item.userId)
              .cacheKey,
          matchedText: '畅聊号：${item.username}',
        ),
    ];
  }

  /// 群聊结果来自本机会话快照（typed；私聊不进入群聊分组）。
  ///
  /// 控制房间（表情仓库 / 提醒同步）在此按 [RoomVisibilityPolicy] 过滤：
  /// 审计发现"过滤只在消息列表发生"，搜索页会把账号级系统房间当成群聊
  /// 展示并允许打开。判定只用 roomId + accountData，不用展示名；
  /// **注入的 roomsLoader 也走同一条过滤**（否则测试/未来数据源会绕过策略）。
  Future<List<GlobalSearchRoomResult>> _loadRooms() async {
    final owner = widget.matrix;
    final generation = _roomGeneration;
    final sequence = ++_roomLoadSequence;
    if (!_firstQueryObserved && _searchTrace == null) {
      final injected = widget.searchPerformanceTrace;
      if (injected != null && !_injectedSearchTraceUsed) {
        _searchTrace = injected;
        _injectedSearchTraceUsed = true;
      } else {
        _searchTrace = injected
                ?.startSiblingOperation(PerformanceOperationType.search) ??
            PerformanceTrace.start(operation: PerformanceOperationType.search);
      }
    }
    final visibility = _visibility;
    final loader = widget.roomsLoader;
    final rooms =
        loader != null ? await loader() : await _roomsFromLocalSnapshot();
    // The Matrix conversation snapshot has already restored the account's
    // room associations. Custom room sources need the same preparation once.
    if (loader != null &&
        owner != null &&
        generation == _roomGeneration &&
        sequence == _roomLoadSequence) {
      await owner.prepareConversationAssociations();
    }
    if (generation != _roomGeneration ||
        sequence != _roomLoadSequence ||
        owner != widget.matrix) {
      return const [];
    }
    final visible = [
      for (final room in rooms)
        if (visibility.isVisible(room.roomId)) room,
    ];
    _currentRooms
      ..clear()
      ..addEntries(visible.map((room) => MapEntry(room.roomId, room)));
    return visible;
  }

  Future<List<GlobalSearchRoomResult>> _roomsFromLocalSnapshot() async {
    final matrix = widget.matrix;
    if (matrix == null) return const [];
    final snapshot = await matrix.conversations.snapshot();
    return [
      for (final room in snapshot.rooms)
        GlobalSearchRoomResult(
          roomId: room.id,
          displayName: room.displayName,
          isDirect: room.isDirect,
          memberCount: room.members.isEmpty ? null : room.members.length,
          avatarSeed: room.id,
          matrixAvatarUri: room.avatar,
          directPeerId: room.directPeerId,
          avatarMembers: [
            for (final member in room.members.take(9))
              GlobalSearchAvatarMember(
                userId: member.id,
                displayName: member.displayName,
                matrixAvatarUri: member.avatar,
              ),
          ],
          matchedText: room.lastEvent?.decryptionState ==
                  MessageDecryptionState.decrypted
              ? room.lastEvent!.text
              : null,
        ),
    ];
  }

  Future<void> _openRoom(GlobalSearchRoomResult room,
      {String? anchorEventId}) async {
    // 打开一律经组合根注入的统一入口（必填，不再有"未注入就静默不响应"）。
    await widget.onOpenRoom(room, anchorEventId: anchorEventId);
  }

  List<GlobalSearchConversationHit> _visibleHistory(_HistoryScope scope) =>
      mounted && scope == _historyScope && !_repositoryOwnerMismatch
          ? controller.results.conversations
          : const [];

  GlobalSearchConversationHit? _currentConversation(
          _HistoryScope scope, String roomId) =>
      _visibleHistory(scope).where((c) => c.roomId == roomId).firstOrNull;

  Future<void> _openHistoryHit(
      _HistoryScope scope, String roomId, String eventId) async {
    final current = _currentConversation(scope, roomId);
    final hit =
        current?.hits.where((hit) => hit.eventId == eventId).firstOrNull;
    if (hit != null) await _openRoom(hit.room, anchorEventId: hit.eventId);
  }

  void _pushHistoryPage(Widget Function() contents) {
    Navigator.push<void>(
      context,
      MotionPageRoute(
        builder: (_) => StreamBuilder<void>(
            stream: _historyRouteChanges.stream,
            builder: (_, __) => contents()),
      ),
    );
  }

  void _openConversation(_HistoryScope scope, String roomId) {
    if (_currentConversation(scope, roomId) == null) return;
    _pushHistoryPage(() {
      final current = _currentConversation(scope, roomId);
      if (current == null) return _morePage('聊天记录', const []);
      return GlobalSearchConversationRecordsPage(
        conversation: current,
        room: _currentRooms[roomId] ?? current.latest.room,
        identityCache: widget.identityCache,
        avatarMedia: _avatarMedia,
        query: controller.query,
        onOpenHit: (hit) => _openHistoryHit(scope, roomId, hit.eventId),
      );
    });
  }

  Widget _historyRow(_HistoryScope scope, GlobalSearchConversationHit item) {
    final roomId = item.roomId;
    final singleEvent = item.isSingleHit ? item.latest.eventId : null;
    return _ConversationRow(
      conversation: item,
      room: _currentRooms[roomId] ?? item.latest.room,
      avatarMedia: _avatarMedia,
      identityCache: widget.identityCache,
      query: controller.query,
      onTap: singleEvent == null
          ? () => _openConversation(scope, roomId)
          : () => unawaited(_openHistoryHit(scope, roomId, singleEvent)),
    );
  }

  @override
  Widget build(BuildContext context) => WeChatPageScaffold.navigation(
        navigationBar: CupertinoNavigationBar(
          key: const Key('global-search-nav'),
          backgroundColor: WeChatColors.navigationBackground(context),
          automaticBackgroundVisibility: false,
          enableBackgroundFilterBlur: false,
          transitionBetweenRoutes: false,
          middle: const Text('搜索'),
        ),
        child: SafeArea(
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.all(12),
              child: CupertinoSearchTextField(
                key: const Key('global-search-field'),
                autofocus: true,
                placeholder: '搜索联系人、群聊和聊天记录',
                onChanged: _queryChanged,
              ),
            ),
            Expanded(child: _body()),
          ]),
        ),
      );

  Widget _body() {
    // 空查询：页面保持干净（不显示任何分组与结果）。
    if (controller.isBlank) return const SizedBox.shrink();
    // The Matrix owner can change before the local history repository is
    // rebound. Never paint that previous account's hits with the new owner.
    if (_repositoryOwnerMismatch) {
      return const Center(child: CupertinoActivityIndicator(radius: 12));
    }
    if (controller.loading && !controller.hasResults) {
      return const Center(child: CupertinoActivityIndicator(radius: 12));
    }
    if (controller.error != null && !controller.hasResults) {
      return _Hint(
        key: const Key('global-search-error'),
        text: '搜索暂时不可用，请稍后重试',
        action: CupertinoButton(
          padding: EdgeInsets.zero,
          onPressed: () => unawaited(controller.refresh()),
          child: const Text('重试'),
        ),
      );
    }
    if (!controller.hasResults && !controller.hasNewLocalResults) {
      return const _Hint(key: Key('global-search-empty'), text: '无搜索结果');
    }
    final contacts = controller.visibleContacts;
    final rooms = controller.visibleRooms;
    final conversations = controller.visibleConversations;
    final historyScope = _historyScope;
    return ListView(children: [
      if (controller.hasNewLocalResults)
        CupertinoButton(
          key: const Key('global-search-refresh-new'),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          onPressed: () => unawaited(controller.refresh()),
          child: const Text('有新消息，点击更新'),
        ),
      if (contacts.isNotEmpty) ...[
        const _Section('联系人'),
        for (final contact in contacts)
          _ContactRow(
            contact: contact,
            onTap: () => Navigator.push(
                context,
                MotionPageRoute(
                    builder: (_) => ContactProfilePage(
                          onMessage: widget.contactActions?.onMessage,
                          onVoice: widget.contactActions?.onVoice,
                          onVideo: widget.contactActions?.onVideo,
                          api: widget.api,
                          initialContact: _contactDetails(contact),
                          identityCache: widget.identityCache,
                        ))),
          ),
        if (controller.hasMoreContacts)
          _MoreRow(
            key: const Key('global-search-more-contacts'),
            label: '更多联系人',
            onTap: () => _openMore(
              title: '联系人',
              children: [
                for (final contact in controller.results.contacts)
                  _ContactRow(
                    contact: contact,
                    onTap: () => Navigator.push(
                        context,
                        MotionPageRoute(
                            builder: (_) => ContactProfilePage(
                                  onMessage: widget.contactActions?.onMessage,
                                  onVoice: widget.contactActions?.onVoice,
                                  onVideo: widget.contactActions?.onVideo,
                                  api: widget.api,
                                  initialContact: _contactDetails(contact),
                                  identityCache: widget.identityCache,
                                ))),
                  ),
              ],
            ),
          ),
      ],
      if (rooms.isNotEmpty) ...[
        const _Section('群聊'),
        for (final room in rooms)
          _RoomRow(
            room: room,
            avatarMedia: _avatarMedia,
            identityCache: widget.identityCache,
            onTap: () => unawaited(_openRoom(room)),
          ),
        if (controller.hasMoreRooms)
          _MoreRow(
            key: const Key('global-search-more-rooms'),
            label: '更多群聊',
            onTap: () => _openMore(
              title: '群聊',
              children: [
                for (final room in controller.results.rooms)
                  _RoomRow(
                    room: room,
                    avatarMedia: _avatarMedia,
                    identityCache: widget.identityCache,
                    onTap: () => unawaited(_openRoom(room)),
                  ),
              ],
            ),
          ),
      ],
      if (conversations.isNotEmpty) ...[
        const _Section('聊天记录'),
        for (final conversation in conversations)
          _historyRow(historyScope, conversation),
        if (controller.hasMoreConversations)
          _MoreRow(
            key: const Key('global-search-more-messages'),
            label: '更多聊天记录',
            onTap: () {
              if (_visibleHistory(historyScope).isEmpty) return;
              _pushHistoryPage(() => _morePage('聊天记录', [
                    for (final item in _visibleHistory(historyScope))
                      _historyRow(historyScope, item)
                  ]));
            },
          ),
      ],
    ]);
  }

  ContactDetails _contactDetails(GlobalSearchContactResult contact) =>
      widget.identityCache?.contactDetailsByUserId(contact.userId) ??
      ContactDetails(
        userId: contact.userId,
        username: contact.username,
        matrixUserId: '',
        nickname: contact.nickname,
        avatarUrl: contact.avatarUrl,
      );

  void _openMore({required String title, required List<Widget> children}) {
    Navigator.push<void>(
      context,
      MotionPageRoute(builder: (_) => _morePage(title, children)),
    );
  }

  Widget _morePage(String title, List<Widget> children) =>
      WeChatPageScaffold.navigation(
        navigationBar: CupertinoNavigationBar(
          automaticBackgroundVisibility: false,
          enableBackgroundFilterBlur: false,
          middle: Text(title),
        ),
        child: SafeArea(child: ListView(children: children)),
      );
}

/// 单条会话的命中列表（多条命中时进入；点击某条 → 打开房间并定位）。
final class GlobalSearchConversationRecordsPage extends StatelessWidget {
  const GlobalSearchConversationRecordsPage({
    super.key,
    required this.conversation,
    required this.query,
    required this.onOpenHit,
    this.room,
    this.identityCache,
    this.avatarMedia,
  });

  final GlobalSearchConversationHit conversation;
  final String query;
  final Future<void> Function(GlobalSearchMessageHit hit) onOpenHit;
  final GlobalSearchRoomResult? room;
  final ProfileRepository? identityCache;
  final AvatarMediaCapability? avatarMedia;

  @override
  Widget build(BuildContext context) => identityCache == null
      ? _buildPage(context)
      : ListenableBuilder(
          listenable: identityCache!,
          builder: (context, _) => _buildPage(context));

  Widget _buildPage(BuildContext context) => WeChatPageScaffold.navigation(
        navigationBar: CupertinoNavigationBar(
          automaticBackgroundVisibility: false,
          enableBackgroundFilterBlur: false,
          middle: Text(
              _searchConversationName(room ?? conversation.latest.room,
                  conversation, identityCache),
              maxLines: 1,
              overflow: TextOverflow.ellipsis),
        ),
        child: SafeArea(
          child: ListView.separated(
            key: const Key('global-search-conversation-records'),
            itemCount: conversation.hits.length,
            // 需求 §19：命中行分隔线改用共享渐隐分割线，保留 62dp 左缩进；
            // 原实现直接使用未解析的 WeChatColors.divider，深色下是浅灰线。
            // 分隔线不挂 Key：sliver 下多个分隔线互为兄弟，测试按列表 Key
            // 取子级共享组件。
            separatorBuilder: (_, __) => const WeChatGradientDivider(
              indent: 62,
            ),
            itemBuilder: (context, index) => _MessageHitRow(
              hit: conversation.hits[index],
              room: room,
              identityCache: identityCache,
              avatarMedia: avatarMedia,
              query: query,
              onTap: () => unawaited(onOpenHit(conversation.hits[index])),
            ),
          ),
        ),
      );
}

final class _ContactRow extends StatelessWidget {
  const _ContactRow({required this.contact, required this.onTap});

  final GlobalSearchContactResult contact;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => WeChatListTile(
        key: Key('global-search-contact-${contact.userId}'),
        onTap: onTap,
        leadingSize: WeChatDimensions.contactAvatar,
        leading: UserAvatar(
          nickname: contact.displayName,
          fallbackSeed: contact.cacheKey ?? contact.userId,
          avatarUrl: contact.avatarUrl,
          size: WeChatDimensions.contactAvatar,
        ),
        title: Text(contact.displayName,
            maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(contact.matchedText ?? '畅聊号：${contact.username}',
            maxLines: 1, overflow: TextOverflow.ellipsis),
      );
}

final class _RoomRow extends StatelessWidget {
  const _RoomRow({
    required this.room,
    required this.onTap,
    this.avatarMedia,
    this.identityCache,
  });

  final GlobalSearchRoomResult room;
  final VoidCallback onTap;
  final AvatarMediaCapability? avatarMedia;
  final ProfileRepository? identityCache;

  @override
  Widget build(BuildContext context) => WeChatListTile(
        key: Key('global-search-room-${room.roomId}'),
        onTap: onTap,
        leadingSize: WeChatDimensions.contactAvatar,
        leading: SearchRoomAvatar(
          room: room,
          avatarMedia: avatarMedia,
          identityCache: identityCache,
          size: WeChatDimensions.contactAvatar,
        ),
        title: Text(
          room.memberCount == null
              ? room.displayName
              : groupRoomNavigationTitle(room.displayName, room.memberCount!),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: room.matchedText == null
            ? null
            : Text(room.matchedText!,
                maxLines: 1, overflow: TextOverflow.ellipsis),
      );
}

final class _ConversationRow extends StatelessWidget {
  const _ConversationRow({
    required this.conversation,
    required this.room,
    required this.query,
    required this.onTap,
    this.avatarMedia,
    this.identityCache,
  });

  final GlobalSearchConversationHit conversation;
  final GlobalSearchRoomResult room;
  final String query;
  final VoidCallback onTap;
  final AvatarMediaCapability? avatarMedia;
  final ProfileRepository? identityCache;

  @override
  Widget build(BuildContext context) {
    final hit = conversation.latest;
    return WeChatListTile(
      key: Key('global-search-conversation-${conversation.roomId}'),
      onTap: onTap,
      leadingSize: WeChatDimensions.contactAvatar,
      leading: SearchRoomAvatar(
        room: room,
        avatarMedia: avatarMedia,
        identityCache: identityCache,
        size: WeChatDimensions.contactAvatar,
      ),
      title: Text(_searchConversationName(room, conversation, identityCache),
          maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        conversation.isSingleHit ? hit.body : '${conversation.total}条相关聊天记录',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}

final class _MessageHitRow extends StatelessWidget {
  const _MessageHitRow(
      {required this.hit,
      required this.query,
      required this.onTap,
      this.room,
      this.identityCache,
      this.avatarMedia});

  final GlobalSearchMessageHit hit;
  final String query;
  final VoidCallback onTap;
  final GlobalSearchRoomResult? room;
  final ProfileRepository? identityCache;
  final AvatarMediaCapability? avatarMedia;

  String get senderName =>
      identityCache
          ?.resolveIdentity(
              matrixUserId: hit.senderId, displayName: hit.senderName)
          .displayName ??
      hit.senderName;

  @override
  Widget build(BuildContext context) => WeChatListTile(
        key: Key('global-search-hit-${hit.eventId}'),
        onTap: onTap,
        leadingSize: WeChatDimensions.contactAvatar,
        leading: SearchRoomAvatar(
          room: GlobalSearchRoomResult(
            roomId: hit.roomId,
            displayName: senderName,
            isDirect: true,
            directPeerId: hit.senderId,
            matrixAvatarUri: _senderAvatar,
          ),
          identityCache: identityCache,
          avatarMedia: avatarMedia,
          size: WeChatDimensions.contactAvatar,
        ),
        title: Text(senderName, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _HighlightedText(text: hit.body, query: query),
            Text(formatSearchResultTime(hit.timestamp),
                style: const TextStyle(
                    fontSize: 11, color: WeChatColors.textTertiary)),
          ],
        ),
      );

  Uri? get _senderAvatar {
    if (room?.isDirect == true && room?.directPeerId == hit.senderId) {
      return room?.matrixAvatarUri;
    }
    for (final member
        in room?.avatarMembers ?? const <GlobalSearchAvatarMember>[]) {
      if (member.userId == hit.senderId) return member.matrixAvatarUri;
    }
    return null;
  }
}

String _searchConversationName(
    GlobalSearchRoomResult room,
    GlobalSearchConversationHit conversation,
    ProfileRepository? identityCache) {
  String? peer = room.directPeerId;
  if (room.isDirect && peer == null) {
    for (final hit in conversation.hits) {
      if (!hit.senderIsSelf) {
        peer = hit.senderId;
        break;
      }
    }
  }
  final fallback = room.displayName == room.roomId || room.displayName == peer
      ? (room.isDirect ? '聊天' : '群聊')
      : room.displayName;
  if (room.isDirect && peer != null) {
    return identityCache
            ?.resolveIdentity(matrixUserId: peer, displayName: fallback)
            .displayName ??
        fallback;
  }
  return fallback;
}

/// 关键词高亮（基于纯文本片段，不执行消息中的 HTML/markdown）。
final class _HighlightedText extends StatelessWidget {
  const _HighlightedText({required this.text, required this.query});

  final String text;
  final String query;

  @override
  Widget build(BuildContext context) {
    final segments = buildHighlightSnippet(text, query);
    return Text.rich(
      TextSpan(
        children: [
          for (final segment in segments)
            TextSpan(
              text: segment.text,
              style: segment.highlighted
                  ? TextStyle(
                      color: WeChatColors.resolve(
                          context, WeChatColors.brandPrimary),
                      fontWeight: FontWeight.w600)
                  : null,
            ),
        ],
      ),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );
  }
}

final class _MoreRow extends StatelessWidget {
  const _MoreRow({super.key, required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => WeChatListTile(
        onTap: onTap,
        title: Text(label,
            style: const TextStyle(
                fontSize: 15, color: WeChatColors.textSecondary)),
      );
}

final class _Section extends StatelessWidget {
  const _Section(this.label);
  final String label;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
        child: Text(label,
            key: Key('global-search-section-$label'),
            style: const TextStyle(color: WeChatColors.textSecondary)),
      );
}

final class _Hint extends StatelessWidget {
  const _Hint({super.key, required this.text, this.action});

  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(text,
                  style: const TextStyle(
                      color: WeChatColors.textSecondary, fontSize: 14)),
              if (action != null) ...[const SizedBox(height: 8), action!],
            ],
          ),
        ),
      );
}
