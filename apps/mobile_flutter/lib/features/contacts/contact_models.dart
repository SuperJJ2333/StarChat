import 'user_identity.dart';

final class ContactSummary {
  const ContactSummary({
    required this.userId,
    required this.username,
    required this.matrixUserId,
    this.nickname,
    this.remark,
    this.avatarUrl,
    this.avatarIsKnown = true,
    this.nudgeSuffix,
    this.momentsPermission = 'DEFAULT',
    this.tags = const [],
    this.starred = false,
    this.supportChatPinned = false,
    this.lastSeenAt,
    this.lastSeenKnown = false,
  });

  factory ContactSummary.fromJson(Map<String, dynamic> json) => ContactSummary(
        userId: json['user_id'] as String,
        username: json['username'] as String,
        // `/friends` 条目契约允许 matrix_user_id 为 null（服务端代建好友
        // 尚未绑定 Matrix 身份时）；一条 null 不得中断整份目录解析。
        matrixUserId: json['matrix_user_id']?.toString() ?? '',
        nickname: json['nickname']?.toString(),
        remark: json['remark']?.toString(),
        avatarUrl: json['avatar_url']?.toString(),
        avatarIsKnown: json.containsKey('avatar_url'),
        nudgeSuffix: json['nudge_suffix']?.toString(),
        momentsPermission: json['moments_permission']?.toString() ?? 'DEFAULT',
        tags: (json['tags'] as List? ?? const [])
            .map((value) => value.toString())
            .toList(growable: false),
        starred: json['starred'] == true,
        supportChatPinned: json['support_chat_pinned'] == true,
        lastSeenAt: DateTime.tryParse(json['last_seen_at']?.toString() ?? ''),
        lastSeenKnown: json.containsKey('last_seen_at'),
      );

  final String userId;
  final String username;
  final String matrixUserId;
  final String? nickname;
  final String? remark;
  final String? avatarUrl;
  final bool avatarIsKnown;
  final String? nudgeSuffix;
  final String momentsPermission;
  final List<String> tags;
  final bool starred;
  final bool supportChatPinned;

  /// 该好友最近一次使用 App 的时间（服务端设备 last_seen_at 最大值）；
  /// null 表示暂无记录。仅好友资料页在线状态栏使用。
  final DateTime? lastSeenAt;

  /// 数据源是否携带在线状态字段（/friends 与 /friends/{id} 为 true；
  /// 会话/朋友圈/搜索等本地构造的视图为 false，状态行在其自取数据
  /// 落地前不显示，避免误报“暂无在线记录”）。
  final bool lastSeenKnown;

  bool get isStarred =>
      starred || tags.any((tag) => tag == 'starred' || tag == '星标好友');

  String get displayName => identityDisplayName(
      remark: remark,
      nickname: nickname,
      username: username,
      matrixUserId: matrixUserId,
      userId: userId);

  /// Public identity for outgoing payloads. Local presentation uses displayName.
  String get primaryDisplayName => identityDisplayName(
      nickname: nickname,
      username: username,
      matrixUserId: matrixUserId,
      userId: userId);

  ContactSummary copyWith(
          {String? remark,
          String? nickname,
          String? avatarUrl,
          bool? avatarIsKnown,
          DateTime? lastSeenAt,
          bool? lastSeenKnown,
          bool clearLastSeen = false}) =>
      ContactSummary(
        userId: userId,
        username: username,
        matrixUserId: matrixUserId,
        nickname: nickname ?? this.nickname,
        remark: remark ?? this.remark,
        avatarUrl: avatarUrl ?? this.avatarUrl,
        avatarIsKnown: avatarIsKnown ?? this.avatarIsKnown,
        nudgeSuffix: nudgeSuffix,
        momentsPermission: momentsPermission,
        tags: tags,
        starred: starred,
        supportChatPinned: supportChatPinned,
        lastSeenAt: clearLastSeen ? lastSeenAt : lastSeenAt ?? this.lastSeenAt,
        lastSeenKnown: lastSeenKnown ?? this.lastSeenKnown,
      );

  ContactDetails toDetails() => ContactDetails(
        userId: userId,
        username: username,
        matrixUserId: matrixUserId,
        nickname: nickname,
        remark: remark,
        avatarUrl: avatarUrl,
        avatarIsKnown: avatarIsKnown,
        nudgeSuffix: nudgeSuffix,
        momentsPermission: momentsPermission,
        tags: tags,
        starred: starred,
        supportChatPinned: supportChatPinned,
        lastSeenAt: lastSeenAt,
        lastSeenKnown: lastSeenKnown,
      );
}

/// 好友资料页在线状态文案（按最近一次使用 App 时间动态展示）：
/// - null / 解析失败：暂无在线记录
/// - <1 分钟：刚刚在线；<1 小时：N分钟前在线；<24 小时：N小时前在线
/// - <7 天：N天前在线；≥7 天：YYYY-MM-DD HH:mm 在线
String formatLastSeenLabel(DateTime? lastSeen, {DateTime? now}) {
  if (lastSeen == null) return '暂无在线记录';
  final difference = (now ?? DateTime.now()).difference(lastSeen.toLocal());
  if (difference.isNegative) return '刚刚在线';
  if (difference.inMinutes < 1) return '刚刚在线';
  if (difference.inHours < 1) return '${difference.inMinutes}分钟前在线';
  if (difference.inHours < 24) return '${difference.inHours}小时前在线';
  if (difference.inDays < 7) return '${difference.inDays}天前在线';
  final local = lastSeen.toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)} 在线';
}

final class ContactDetails {
  const ContactDetails({
    required this.userId,
    required this.username,
    required this.matrixUserId,
    this.nickname,
    this.remark,
    this.avatarUrl,
    this.avatarIsKnown = true,
    this.nudgeSuffix,
    this.momentsPermission = 'DEFAULT',
    this.tags = const [],
    this.starred = false,
    this.supportChatPinned = false,
    this.lastSeenAt,
    this.lastSeenKnown = false,
  });

  final String userId;
  final String username;
  final String matrixUserId;
  final String? nickname;
  final String? remark;
  final String? avatarUrl;
  final bool avatarIsKnown;
  final String? nudgeSuffix;
  final String momentsPermission;
  final List<String> tags;
  final bool starred;
  final bool supportChatPinned;

  /// 好友最近一次使用 App 的时间（同 [ContactSummary.lastSeenAt]）。
  final DateTime? lastSeenAt;

  /// 数据源是否携带在线状态（同 [ContactSummary.lastSeenKnown]）。
  final bool lastSeenKnown;

  String get displayName => ContactSummary(
        userId: userId,
        username: username,
        matrixUserId: matrixUserId,
        nickname: nickname,
        remark: remark,
      ).displayName;

  /// Public identity for outgoing payloads, without the viewer's private remark.
  String get primaryDisplayName => ContactSummary(
        userId: userId,
        username: username,
        matrixUserId: matrixUserId,
        nickname: nickname,
      ).primaryDisplayName;

  ContactSummary toSummary() => ContactSummary(
        userId: userId,
        username: username,
        matrixUserId: matrixUserId,
        nickname: nickname,
        remark: remark,
        avatarUrl: avatarUrl,
        avatarIsKnown: avatarIsKnown,
        nudgeSuffix: nudgeSuffix,
        momentsPermission: momentsPermission,
        tags: List.unmodifiable(tags),
        starred: starred,
        supportChatPinned: supportChatPinned,
        lastSeenAt: lastSeenAt,
        lastSeenKnown: lastSeenKnown,
      );

  ContactDetails copyWith({
    String? remark,
    bool clearRemark = false,
    List<String>? tags,
    String? momentsPermission,
    DateTime? lastSeenAt,
    bool? lastSeenKnown,
    bool clearLastSeen = false,
  }) =>
      ContactDetails(
        userId: userId,
        username: username,
        matrixUserId: matrixUserId,
        nickname: nickname,
        remark: clearRemark ? null : remark ?? this.remark,
        avatarUrl: avatarUrl,
        avatarIsKnown: avatarIsKnown,
        nudgeSuffix: nudgeSuffix,
        momentsPermission: momentsPermission ?? this.momentsPermission,
        tags: tags ?? this.tags,
        starred: starred,
        supportChatPinned: supportChatPinned,
        lastSeenAt: clearLastSeen ? lastSeenAt : lastSeenAt ?? this.lastSeenAt,
        lastSeenKnown: lastSeenKnown ?? this.lastSeenKnown,
      );
}

/// 添加朋友：畅聊号/邮箱前缀搜索 + 好友申请（含备注/标签/朋友圈权限）。
abstract interface class AddFriendGateway {
  Future<Map<String, dynamic>> searchUsers(String query);
  Future<Map<String, dynamic>> requestFriend(
    String userId, {
    String message,
    String? remark,
    List<String> tags,
    String momentsPermission,
  });
  Future<Map<String, dynamic>> contactTags();

  /// BUG-09：申请好友时新建的标签必须先落到服务端标签表
  /// （`POST /contact-tags`），否则该标签不会出现在通讯录「标签」列表，
  /// 也无法参与按标签的朋友圈可见范围。
  Future<Map<String, dynamic>> createContactTag(String name);
}

abstract interface class ContactsGateway {
  Future<List<ContactSummary>> listContacts();

  /// 单个好友最新详情（含 last_seen_at）；非好友或获取失败由实现方
  /// 返回 null / 抛错，资料页据此隐藏或保持状态行。
  Future<ContactSummary?> fetchFriendDetail(String userId);
  Future<Map<String, dynamic>> contactTags();
  Future<Map<String, dynamic>> createContactTag(String name);
  Future<Map<String, dynamic>> renameContactTag(String id, String name);
  Future<void> deleteContactTag(String id);
  Future<void> deleteContactTags(List<String> ids);
  Future<ContactDetails> updateContactDetails(
    ContactDetails contact, {
    required String? remark,
    required List<String> tags,
    required String momentsPermission,
  });
  Future<void> blockContact(String userId);

  /// 解除拉黑（`DELETE /blocks/{user_id}`）。与 [blockContact] 成对，
  /// 保证「好友设置 → 黑名单」开关可双向操作且状态可持久。
  Future<void> unblockContact(String userId);

  /// 当前账号的拉黑名单（`GET /blocks`，权威持久状态）。
  Future<Map<String, dynamic>> blockList();

  Future<void> deleteContact(String userId);
}
