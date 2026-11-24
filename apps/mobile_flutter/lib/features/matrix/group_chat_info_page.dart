import '../../core/business_api_client.dart';
import '../../core/support_identity_repository.dart';
import '../../ui/components/wechat_official_name.dart';
import 'package:flutter/cupertino.dart';

import '../../ui/components/wechat_scaffold.dart';

import '../../ui/components/user_avatar.dart';
import '../../ui/components/wechat_list_tile.dart';
import '../../ui/components/wechat_toast.dart';
import '../../ui/foundation/wechat_tokens.dart';
import '../contacts/contact_models.dart';
import 'group_chat_info_controller.dart';
import 'group_announcement_page.dart';
import 'group_qr_code_page.dart';
import 'profile_repository.dart';
import 'chat_history_search.dart';
import 'matrix_user_avatar.dart';
import '../contacts/member_directory_service.dart';
import '../contacts/member_selection_list.dart';
import '../../ui/components/wechat_date_picker.dart';
import '../../ui/notification/conversation_notification_mode_tile.dart';
import '../../ui/motion/motion_page_route.dart';

/// 成员展示名：备注（查看者本人可见）→ 控制器解析名（Matrix 昵称）。
String _resolvedMemberName(ProfileRepository? cache, GroupChatMember member) =>
    cache
        ?.resolveIdentity(
            matrixUserId: member.matrixUserId, displayName: member.displayName)
        .displayName ??
    member.displayName;

Widget _groupSelection({
  required Iterable<GroupChatMember> members,
  required ProfileRepository? cache,
  required Set<String> selected,
  required ValueChanged<GroupChatMember>? onTap,
  Widget? header,
  Key? searchKey,
  String emptyText = '未找到群成员',
  AvatarMediaCapability? media,
}) {
  final byId = {for (final m in members) m.matrixUserId: m};
  return MemberSelectionList(
    header: header,
    searchKey: searchKey,
    emptyText: emptyText,
    selectedIds: selected,
    entries: [
      for (final m in byId.values)
        MemberDirectoryEntry(
          userId: m.matrixUserId,
          remark: cache?.contactsByMatrixId[m.matrixUserId]?.remark,
          nickname: cache?.contactsByMatrixId[m.matrixUserId]?.nickname ??
              m.displayName,
          username: cache?.contactsByMatrixId[m.matrixUserId]?.username ??
              localPart(m.matrixUserId),
        )
    ],
    avatarBuilder: (e) => _memberAvatar(cache, byId[e.userId]!,
        size: WeChatDimensions.contactAvatar, media: media),
    onTap: onTap == null ? null : (e) => onTap(byId[e.userId]!),
  );
}

Widget _memberAvatar(ProfileRepository? cache, GroupChatMember member,
    {double size = 40, AvatarMediaCapability? media}) {
  final identity = cache?.resolveIdentity(
      matrixUserId: member.matrixUserId,
      displayName: member.displayName,
      avatarUrl: member.avatarUrl);
  final name = identity?.displayName ?? member.displayName;
  final seed = identity?.cacheKey ?? member.matrixUserId;
  if (!(identity?.avatarIsKnown ?? false) &&
      media != null &&
      member.matrixAvatarUri != null) {
    return MatrixUserAvatar(
        avatarMedia: media,
        matrixAvatarUri: member.matrixAvatarUri,
        nickname: name,
        fallbackSeed: seed,
        fallbackAvatarUrl: identity?.avatarUrl ?? member.avatarUrl,
        size: size);
  }
  return UserAvatar(
      nickname: name,
      fallbackSeed: seed,
      avatarUrl: identity == null ? member.avatarUrl : identity.avatarUrl,
      avatarHeaders:
          (identity?.avatarIsKnown ?? false) ? null : member.avatarHeaders,
      size: size);
}

final class GroupChatInfoPage extends StatefulWidget {
  const GroupChatInfoPage({
    super.key,
    required this.controller,
    this.api,
    required this.onAddMember,
    required this.onSearchHistory,
    required this.onClearLocalHistory,
    required this.onLeft,
    this.avatarMedia,
    this.onMemberTap,
    this.identityCache,
  });

  final GroupChatInfoController controller;

  /// 业务 API（群二维码签发等；组合根注入）。
  final BusinessApiClient? api;
  final VoidCallback onAddMember;
  final VoidCallback onSearchHistory;
  final Future<void> Function() onClearLocalHistory;
  final VoidCallback onLeft;
  final AvatarMediaCapability? avatarMedia;
  final ValueChanged<GroupChatMember>? onMemberTap;

  /// 身份缓存：成员名按“备注 → 昵称 → 用户名”优先级实时解析；
  /// 缓存变化（如备注修改）即刻刷新本页显示。
  final ProfileRepository? identityCache;

  @override
  State<GroupChatInfoPage> createState() => _GroupChatInfoPageState();
}

final class _GroupChatInfoPageState extends State<GroupChatInfoPage> {
  static const collapsedMemberCount = 9;
  bool expanded = false;

  @override
  void initState() {
    super.initState();
    widget.identityCache?.addListener(_identityChanged);
    widget.controller.addListener(_changed);
    widget.controller.load();
  }

  void _identityChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    widget.identityCache?.removeListener(_identityChanged);
    widget.controller.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _edit({
    required String title,
    required String initialValue,
    required int maxLength,
    required Future<void> Function(String value) save,
  }) async {
    final result = await Navigator.push<String>(
      context,
      MotionPageRoute(
        builder: (_) => _GroupTextEditPage(
          title: title,
          initialValue: initialValue,
          maxLength: maxLength,
        ),
      ),
    );
    if (result != null) await save(result);
  }

  Future<void> _confirmClear() async {
    final confirmed = await showCupertinoDialog<bool>(
          context: context,
          builder: (dialogContext) => CupertinoAlertDialog(
            title: const Text('清空聊天记录'),
            content: const Text('只隐藏当前设备的本地聊天记录，不影响对方和其他设备。'),
            actions: [
              CupertinoDialogAction(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('取消'),
              ),
              CupertinoDialogAction(
                isDestructiveAction: true,
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('清空'),
              ),
            ],
          ),
        ) ??
        false;
    if (confirmed) await widget.onClearLocalHistory();
  }

  Future<void> _confirmLeave() async {
    final confirmed = await showCupertinoDialog<bool>(
          context: context,
          builder: (dialogContext) => CupertinoAlertDialog(
            title: const Text('退出群聊'),
            content: const Text('退出后将不再接收该群聊消息。'),
            actions: [
              CupertinoDialogAction(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: const Text('取消'),
              ),
              CupertinoDialogAction(
                isDestructiveAction: true,
                onPressed: () => Navigator.pop(dialogContext, true),
                child: const Text('退出'),
              ),
            ],
          ),
        ) ??
        false;
    if (confirmed && await widget.controller.leave()) widget.onLeft();
  }

  Future<void> _openManagement() async {
    final completed = await Navigator.push<bool>(
      context,
      MotionPageRoute<bool>(
        builder: (_) => GroupManagementPage(
          identityCache: widget.identityCache,
          avatarMedia: widget.avatarMedia,
          controller: widget.controller,
          onDissolved: widget.onLeft,
        ),
      ),
    );
    if (completed != true || !mounted) return;
    await widget.controller.load();
    if (!mounted) return;
    showWeChatToast(context, '群主转让已完成',
        semanticType: WeChatToastSemanticType.success);
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.controller.state;
    final snapshot = state.snapshot;
    return WeChatPageScaffold.navigation(
      navigationBar: CupertinoNavigationBar(
        backgroundColor: WeChatColors.navigationBackground(context),
        automaticBackgroundVisibility: false,
        enableBackgroundFilterBlur: false,
        middle: Text(state.title),
        trailing: snapshot == null
            ? null
            : CupertinoButton(
                key: const Key('group-member-search'),
                padding: EdgeInsets.zero,
                onPressed: () => Navigator.push(
                  context,
                  MotionPageRoute(
                    builder: (_) => GroupMemberSearchPage(
                      snapshot: snapshot,
                      identityCache: widget.identityCache,
                    ),
                  ),
                ),
                child: const Icon(CupertinoIcons.search),
              ),
      ),
      child: SafeArea(
        child: snapshot == null
            ? Center(
                child: state.status == GroupChatInfoStatus.failed
                    ? CupertinoButton(
                        onPressed: widget.controller.load,
                        child: Text(state.message ?? '重新加载'),
                      )
                    : const CupertinoActivityIndicator(),
              )
            : ListView(
                children: [
                  _MemberGrid(
                    supportIdentities: widget.api?.supportIdentities,
                    members: expanded
                        ? snapshot.members
                        : snapshot.members.take(collapsedMemberCount).toList(),
                    onAdd: widget.onAddMember,
                    avatarMedia: widget.avatarMedia,
                    onMemberTap: widget.onMemberTap,
                    identityCache: widget.identityCache,
                    onRemove: snapshot.canManage
                        ? () => Navigator.push(
                              context,
                              MotionPageRoute(
                                builder: (_) => GroupMemberRemovalPage(
                                  controller: widget.controller,
                                  identityCache: widget.identityCache,
                                ),
                              ),
                            )
                        : null,
                  ),
                  if (snapshot.members.length > collapsedMemberCount)
                    WeChatListTile(
                      title: const Center(child: Text('查看更多群成员')),
                      onTap: () => setState(() => expanded = !expanded),
                    ),
                  if (snapshot.invitedMembers.isNotEmpty)
                    Padding(
                      key: const Key('group-invited-pending'),
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                      child: Text(
                        '等待加入（${snapshot.invitedMembers.length}）：'
                        '${snapshot.invitedMembers.map((member) => _resolvedMemberName(widget.identityCache, member)).join('、')}',
                        style: const TextStyle(
                          fontSize: 12,
                          color: WeChatColors.textSecondary,
                        ),
                      ),
                    ),
                  const SizedBox(height: 12),
                  _detailTile(
                    '群聊名称',
                    groupInfoDisplayName(snapshot.name),
                    () => _edit(
                      title: '群聊名称',
                      initialValue: snapshot.name,
                      maxLength: 12,
                      save: widget.controller.rename,
                    ),
                  ),
                  _detailTile(
                    '群公告',
                    snapshot.announcement.isEmpty
                        ? '未设置'
                        : snapshot.announcement,
                    () {
                      final gateway = widget.controller.gateway;
                      if (gateway is GroupAnnouncementGateway) {
                        Navigator.push(
                            context,
                            MotionPageRoute<void>(
                                builder: (_) => GroupAnnouncementPage(
                                    service:
                                        (gateway as GroupAnnouncementGateway)
                                            .announcementService)));
                      }
                    },
                  ),
                  _detailTile(
                    '备注',
                    snapshot.remark.isEmpty ? '未设置' : snapshot.remark,
                    () => _edit(
                      title: '备注',
                      initialValue: snapshot.remark,
                      maxLength: 20,
                      save: widget.controller.setRemark,
                    ),
                  ),
                  const SizedBox(height: 12),
                  _detailTile(
                    '群二维码',
                    snapshot.qrJoinEnabled ? '扫一扫加入群聊' : '已关闭',
                    () => Navigator.push(
                      context,
                      MotionPageRoute(
                        builder: (_) => GroupQrCodePage(
                          snapshot: snapshot,
                          api: widget.api,
                        ) as Widget,
                      ),
                    ),
                  ),
                  if (snapshot.canManage)
                    WeChatListTile(
                      title: const Text('群管理'),
                      trailing: const CupertinoListTileChevron(),
                      onTap: _openManagement,
                    ),
                  WeChatListTile(
                    title: const Text('查找聊天记录'),
                    trailing: const CupertinoListTileChevron(),
                    onTap: widget.onSearchHistory,
                  ),
                  // PRD §44：会话通知三态（默认 / 静音 / 特别关注）。
                  // 原子保存通知三态；连续点击由控制器串行追上最终选择。
                  ConversationNotificationSection(
                    muted: snapshot.muted,
                    attention: snapshot.attention,
                    onChanged: (mode) => widget.controller.setNotificationMode(
                      muted: mode == ConversationNotificationMode.muted,
                      attention: mode == ConversationNotificationMode.attention,
                    ),
                    // 微信层级：折叠/仍通知嵌套在「静音」之下（缩进子行）。
                    mutedChildren: [
                      Padding(
                        padding: const EdgeInsets.only(left: 16),
                        child: Column(children: [
                          _switchTile(
                            '折叠该聊天',
                            snapshot.folded,
                            (value) => widget.controller.setPreference(
                              GroupChatPreference.folded,
                              value,
                            ),
                          ),
                          WeChatListTile(
                            title: const Text('以下消息仍通知'),
                            subtitle: const Text('可单独开启@我、@所有人和群公告'),
                            trailing: const CupertinoListTileChevron(),
                            onTap: () => Navigator.push(
                              context,
                              MotionPageRoute(
                                builder: (_) => MuteExceptionSettingsPage(
                                  controller: widget.controller,
                                  identityCache: widget.identityCache,
                                ),
                              ),
                            ),
                          ),
                        ]),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _switchTile(
                    '置顶聊天',
                    snapshot.pinned,
                    (value) => widget.controller.setPreference(
                      GroupChatPreference.pinned,
                      value,
                    ),
                  ),
                  _switchTile(
                    '保存到通讯录',
                    snapshot.saved,
                    (value) => widget.controller.setPreference(
                      GroupChatPreference.saved,
                      value,
                    ),
                  ),
                  const SizedBox(height: 12),
                  WeChatListTile(
                    title: const Center(
                      child: Text(
                        '清空聊天记录',
                        style: TextStyle(color: WeChatColors.danger),
                      ),
                    ),
                    onTap: _confirmClear,
                  ),
                  WeChatListTile(
                    title: const Center(
                      child: Text(
                        '退出群聊',
                        style: TextStyle(color: WeChatColors.danger),
                      ),
                    ),
                    onTap: _confirmLeave,
                  ),
                  if (state.message != null)
                    Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(
                        state.message!,
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: WeChatColors.danger),
                      ),
                    ),
                  const SizedBox(height: 24),
                ],
              ),
      ),
    );
  }

  Widget _detailTile(String label, String detail, VoidCallback onTap) =>
      WeChatListTile(
        title: Text(label),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 190),
              child: Text(
                detail,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: WeChatColors.textSecondary),
              ),
            ),
            const SizedBox(width: 6),
            const CupertinoListTileChevron(),
          ],
        ),
        onTap: onTap,
      );

  Widget _switchTile(
    String label,
    bool value,
    ValueChanged<bool> onChanged,
  ) =>
      WeChatListTile(
        title: Text(label),
        trailing: CupertinoSwitch(value: value, onChanged: onChanged),
      );
}

final class MuteExceptionSettingsPage extends StatelessWidget {
  const MuteExceptionSettingsPage(
      {super.key, required this.controller, this.identityCache});
  final GroupChatInfoController controller;
  final ProfileRepository? identityCache;

  @override
  Widget build(BuildContext context) {
    final snapshot = controller.state.snapshot!;
    return WeChatPageScaffold.navigation(
      navigationBar: CupertinoNavigationBar(
          backgroundColor: WeChatColors.navigationBackground(context),
          automaticBackgroundVisibility: false,
          enableBackgroundFilterBlur: false,
          middle: Text('以下消息仍通知')),
      child: SafeArea(
        child: ListView(children: [
          const Padding(
            padding: EdgeInsets.all(WeChatSpacing.md),
            child: Text(
              '仅在应用运行并收到消息时提醒；后台或锁屏不保证提醒。',
              style: TextStyle(color: WeChatColors.textSecondary),
            ),
          ),
          _preferenceTile(
            '＠我',
            snapshot.notifyMentionMe,
            (value) => controller.setPreference(
              GroupChatPreference.notifyMentionMe,
              value,
            ),
          ),
          _preferenceTile(
            '＠所有人',
            snapshot.notifyMentionAll,
            (value) => controller.setPreference(
              GroupChatPreference.notifyMentionAll,
              value,
            ),
          ),
          _preferenceTile(
            '群公告',
            snapshot.notifyAnnouncement,
            (value) => controller.setPreference(
              GroupChatPreference.notifyAnnouncement,
              value,
            ),
          ),
          const SizedBox(height: 12),
          WeChatListTile(
            title: const Text('关注群成员的消息'),
            subtitle: const Text('最多可关注 4 位'),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [
              Text(
                '${snapshot.followedMemberIds.length}/4',
                style: const TextStyle(color: WeChatColors.textSecondary),
              ),
              const SizedBox(width: 6),
              const CupertinoListTileChevron(),
            ]),
            onTap: () => Navigator.push(
              context,
              MotionPageRoute(
                builder: (_) => FollowedGroupMemberPickerPage(
                  controller: controller,
                  identityCache: identityCache,
                ),
              ),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _preferenceTile(
    String label,
    bool value,
    ValueChanged<bool> onChanged,
  ) =>
      WeChatListTile(
        title: Text(label),
        trailing: CupertinoSwitch(value: value, onChanged: onChanged),
      );
}

final class FollowedGroupMemberPickerPage extends StatefulWidget {
  const FollowedGroupMemberPickerPage(
      {super.key, required this.controller, this.identityCache});
  final GroupChatInfoController controller;
  final ProfileRepository? identityCache;

  @override
  State<FollowedGroupMemberPickerPage> createState() =>
      _FollowedGroupMemberPickerPageState();
}

final class _FollowedGroupMemberPickerPageState
    extends State<FollowedGroupMemberPickerPage> {
  late final Set<String> selected =
      widget.controller.state.snapshot!.followedMemberIds.toSet();

  @override
  Widget build(BuildContext context) => widget.identityCache == null
      ? _buildContent(context)
      : ListenableBuilder(
          listenable: widget.identityCache!,
          builder: (context, _) => _buildContent(context));
  Widget _buildContent(BuildContext context) {
    final snapshot = widget.controller.state.snapshot!;
    return WeChatPageScaffold.navigation(
      navigationBar: CupertinoNavigationBar(
        backgroundColor: WeChatColors.navigationBackground(context),
        automaticBackgroundVisibility: false,
        enableBackgroundFilterBlur: false,
        middle: const Text('关注群成员'),
        trailing: CupertinoButton(
          padding: EdgeInsets.zero,
          onPressed: () async {
            await widget.controller.setFollowedMemberIds(selected.toList());
            if (context.mounted) Navigator.pop(context);
          },
          child: const Text('完成'),
        ),
      ),
      child: SafeArea(
        child: _groupSelection(
            members: snapshot.members,
            cache: widget.identityCache,
            selected: selected,
            header: const Padding(
                padding: EdgeInsets.all(16), child: Text('最多可关注 4 位群成员')),
            onTap: (m) => setState(() {
                  if (!selected.remove(m.matrixUserId) && selected.length < 4) {
                    selected.add(m.matrixUserId);
                  }
                })),
      ),
    );
  }
}

final class _MemberGrid extends StatelessWidget {
  const _MemberGrid(
      {required this.members,
      this.supportIdentities,
      required this.onAdd,
      this.avatarMedia,
      this.onMemberTap,
      this.onRemove,
      this.identityCache});

  final List<GroupChatMember> members;
  final SupportIdentityRepository? supportIdentities;
  final VoidCallback onAdd;
  final AvatarMediaCapability? avatarMedia;
  final ValueChanged<GroupChatMember>? onMemberTap;
  final VoidCallback? onRemove;
  final ProfileRepository? identityCache;

  @override
  Widget build(BuildContext context) => ColoredBox(
        color: WeChatColors.elevatedSurface(context),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 16),
          child: GridView.count(
            crossAxisCount: 5,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            mainAxisSpacing: 14,
            crossAxisSpacing: 14,
            mainAxisExtent:
                96 * MediaQuery.textScalerOf(context).scale(1).clamp(1, 1.8),
            children: [
              for (var index = 0; index < members.length; index++)
                _MemberCell(
                  supportIdentities: supportIdentities,
                  key: Key('group-member-${members[index].matrixUserId}'),
                  member: members[index],
                  identityCache: identityCache,
                  avatarMedia: avatarMedia,
                  onTap: onMemberTap == null
                      ? null
                      : () => onMemberTap!(members[index]),
                ),
              _AddMemberCell(
                key: const Key('group-member-add'),
                onTap: onAdd,
              ),
              if (onRemove != null)
                _RemoveMemberCell(
                  key: const Key('group-member-remove'),
                  onTap: onRemove!,
                ),
            ],
          ),
        ),
      );
}

final class _RemoveMemberCell extends StatelessWidget {
  const _RemoveMemberCell({super.key, required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => CupertinoButton(
        padding: EdgeInsets.zero,
        onPressed: onTap,
        child: Column(children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              border: Border.all(
                  color: WeChatColors.resolve(context, WeChatColors.divider)),
              borderRadius: BorderRadius.circular(WeChatRadius.control),
            ),
            child: const Icon(CupertinoIcons.minus, size: 24),
          ),
          const SizedBox(height: 5),
          const Text('移除', style: TextStyle(fontSize: 12)),
        ]),
      );
}

final class GroupManagementPage extends StatelessWidget {
  const GroupManagementPage(
      {super.key,
      required this.controller,
      this.onDissolved,
      this.identityCache,
      this.avatarMedia});
  final ProfileRepository? identityCache;
  final AvatarMediaCapability? avatarMedia;
  final GroupChatInfoController controller;
  final VoidCallback? onDissolved;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final snapshot = controller.state.snapshot!;
        final busy = controller.state.status == GroupChatInfoStatus.saving;
        return WeChatPageScaffold.navigation(
          navigationBar: const CupertinoNavigationBar(middle: Text('群管理')),
          child: SafeArea(
              child: ListView(children: [
            if (controller.state.message != null &&
                !(controller.ownershipTransfer?['stage'] == 'COMPLETED' &&
                    controller.state.message == '群主转让已完成'))
              Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(controller.state.message!,
                      style: const TextStyle(color: WeChatColors.danger))),
            if (!snapshot.canManage)
              const Padding(
                  padding: EdgeInsets.all(16), child: Text('仅群主或管理员可管理群聊')),
            if (snapshot.canManage) ...[
              WeChatListTile(
                  title: const Text('成员禁言'),
                  trailing: const CupertinoListTileChevron(),
                  onTap: busy ? null : () => _mute(context, snapshot)),
              _setting(
                  '二维码进群', snapshot.qrJoinEnabled, 'qr_join_enabled', !busy),
              _setting('进群需要群主/群管理员确认', snapshot.joinApprovalRequired,
                  'join_approval_required', !busy),
              _setting('仅群主/群管理员可修改群聊名称', snapshot.onlyManagersCanRename,
                  'only_managers_can_rename', !busy && snapshot.isOwner),
            ],
            if (snapshot.isOwner) ...[
              WeChatListTile(
                  title: const Text('群主管理权转让'),
                  trailing: const CupertinoListTileChevron(),
                  onTap: busy ? null : () => _pick(context, transfer: true)),
              WeChatListTile(
                  title: const Text('群管理员'),
                  subtitle: Text('最多3位（${snapshot.adminIds.length}/3）'),
                  trailing: const CupertinoListTileChevron(),
                  onTap: busy ? null : () => _pick(context, transfer: false)),
              Container(
                  key: const Key('group-dissolve-button'),
                  color: WeChatColors.dangerFill,
                  margin: const EdgeInsets.fromLTRB(16, 20, 16, 8),
                  child: CupertinoButton(
                      onPressed: busy ? null : () => _dissolve(context),
                      child: const Center(
                          child: Text('解散该群聊',
                              style:
                                  TextStyle(color: CupertinoColors.white))))),
            ],
          ])),
        );
      });
  Future<void> _mute(
      BuildContext context, GroupChatInfoSnapshot snapshot) async {
    final members = snapshot.members
        .where((member) =>
            member.matrixUserId != snapshot.ownerId &&
            member.matrixUserId != snapshot.currentUserId &&
            (snapshot.isOwner ||
                !snapshot.adminIds.contains(member.matrixUserId)))
        .toList();
    final member = await Navigator.push<GroupChatMember>(
        context,
        MotionPageRoute(
          builder: (context) => WeChatPageScaffold.navigation(
            navigationBar: const CupertinoNavigationBar(middle: Text('选择禁言成员')),
            child: SafeArea(
                child: _groupSelection(
                    members: members,
                    cache: identityCache,
                    media: avatarMedia,
                    selected: const {},
                    emptyText: '暂无可禁言成员',
                    onTap: (member) => Navigator.pop(context, member))),
          ),
        ));
    if (member == null || !context.mounted) return;
    final seconds = await showCupertinoModalPopup<int>(
        context: context,
        builder: (context) => CupertinoActionSheet(
              title: Text('将${member.displayName}禁言'),
              actions: [
                for (final entry in groupMuteDurations.entries)
                  CupertinoActionSheetAction(
                      onPressed: () => Navigator.pop(context, entry.key),
                      child: Text(entry.value))
              ],
              cancelButton: CupertinoActionSheetAction(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('取消')),
            ));
    if (seconds == null || !context.mounted) return;
    await controller.muteMember(member.matrixUserId, seconds);
    if (context.mounted &&
        controller.state.status == GroupChatInfoStatus.ready) {
      showWeChatToast(context, '已禁言${groupMuteDurations[seconds]}');
    }
  }

  Widget _setting(String label, bool value, String key, bool enabled) =>
      WeChatListTile(
          title: Text(label),
          trailing: CupertinoSwitch(
              value: value,
              onChanged: enabled
                  ? (next) => controller.setGroupSetting(key, next)
                  : null));
  Future<void> _dissolve(BuildContext context) async {
    final confirmed = await showCupertinoDialog<bool>(
        context: context,
        builder: (context) => CupertinoAlertDialog(
                title: const Text('解散该群聊'),
                content: const Text('将移除全部成员并退出群聊，解散后无法恢复。确定继续吗？'),
                actions: [
                  CupertinoDialogAction(
                      onPressed: () => Navigator.pop(context, false),
                      child: const Text('取消')),
                  CupertinoDialogAction(
                      isDestructiveAction: true,
                      onPressed: () => Navigator.pop(context, true),
                      child: const Text('解散'))
                ]));
    if (confirmed == true && await controller.dissolve() && context.mounted) {
      Navigator.pop(context);
      onDissolved?.call();
    }
  }

  Future<void> _pick(BuildContext context, {required bool transfer}) async {
    final completed = await Navigator.push<bool>(
        context,
        MotionPageRoute<bool>(
            builder: (_) => _GroupRolePicker(
                controller: controller,
                transfer: transfer,
                identityCache: identityCache,
                avatarMedia: avatarMedia)));
    if (transfer && completed == true && context.mounted) {
      Navigator.pop(context, true);
    }
  }
}

final class _GroupRolePicker extends StatefulWidget {
  const _GroupRolePicker(
      {required this.controller,
      required this.transfer,
      this.identityCache,
      this.avatarMedia});
  final ProfileRepository? identityCache;
  final AvatarMediaCapability? avatarMedia;
  final GroupChatInfoController controller;
  final bool transfer;
  @override
  State<_GroupRolePicker> createState() => _GroupRolePickerState();
}

final class _GroupRolePickerState extends State<_GroupRolePicker> {
  late final selected = widget.transfer
      ? <String>{}
      : widget.controller.state.snapshot!.adminIds.toSet();
  bool busy = false;
  bool completionHandled = false;
  @override
  void initState() {
    super.initState();
    if (widget.transfer) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (widget.controller.ownershipTransferPending) {
          _refreshPendingStatus();
        } else {
          widget.controller.refreshOwnershipTransfer();
        }
      });
    }
  }

  void _completeOnce() {
    if (completionHandled ||
        !mounted ||
        widget.controller.state.status != GroupChatInfoStatus.ready ||
        widget.controller.ownershipTransfer?['stage'] != 'COMPLETED') {
      return;
    }
    completionHandled = true;
    Navigator.pop(context, true);
  }

  Future<void> _refreshPendingStatus() async {
    final before = widget.controller.ownershipTransfer;
    final beforeId = before?['transfer_id'] ?? before?['id'];
    await widget.controller.refreshOwnershipTransfer();
    if (!mounted || beforeId == null) return;
    final after = widget.controller.ownershipTransfer;
    final afterId = after?['transfer_id'] ?? after?['id'];
    if (beforeId == afterId) _completeOnce();
  }

  Future<void> _save() async {
    if (widget.transfer) {
      final confirmed = await showCupertinoDialog<bool>(
          context: context,
          builder: (context) => CupertinoAlertDialog(
                  title: const Text('转让群主'),
                  content: const Text('转让完成后你将成为普通成员。群主资格与冷却期由服务端核验，是否继续？'),
                  actions: [
                    CupertinoDialogAction(
                        onPressed: () => Navigator.pop(context, false),
                        child: const Text('取消')),
                    CupertinoDialogAction(
                        isDestructiveAction: true,
                        onPressed: () => Navigator.pop(context, true),
                        child: const Text('转让'))
                  ]));
      if (confirmed != true) return;
    }
    setState(() => busy = true);
    if (widget.transfer) {
      await widget.controller.transferOwnership(selected.single);
    } else {
      await widget.controller.setAdminIds(selected.toList());
    }
    if (!mounted) return;
    setState(() => busy = false);
    if (widget.transfer) {
      _completeOnce();
      return;
    }
    if (!widget.transfer &&
        widget.controller.state.status != GroupChatInfoStatus.failed) {
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) => widget.identityCache == null
          ? _buildContent(context)
          : ListenableBuilder(
              listenable: widget.identityCache!,
              builder: (context, _) => _buildContent(context)));
  Widget _buildContent(BuildContext context) {
    final snapshot = widget.controller.state.snapshot!;
    final eligible = snapshot.members
        .where((member) =>
            member.isJoined && member.matrixUserId != snapshot.ownerId)
        .toList(growable: false);
    final byId = {for (final member in eligible) member.matrixUserId: member};
    final validTransferSelection =
        selected.length == 1 && byId.containsKey(selected.single);
    return WeChatPageScaffold.navigation(
        navigationBar: CupertinoNavigationBar(
            middle: Text(widget.transfer ? '转让群主' : '群管理员'),
            trailing: CupertinoButton(
                padding: EdgeInsets.zero,
                onPressed: busy ||
                        widget.controller.state.status ==
                            GroupChatInfoStatus.saving ||
                        (widget.transfer &&
                            (!validTransferSelection ||
                                widget.controller.ownershipTransferPending ||
                                !snapshot.isOwner))
                    ? null
                    : _save,
                child: const Text('完成'))),
        child: SafeArea(
            child: _groupSelection(
                members: eligible,
                cache: widget.identityCache,
                media: widget.avatarMedia,
                selected: selected,
                searchKey: const Key('group-role-search'),
                header: Column(children: [
                  if (widget.controller.state.status ==
                      GroupChatInfoStatus.failed)
                    Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(widget.controller.state.message!,
                            style:
                                const TextStyle(color: WeChatColors.danger))),
                  if (widget.transfer &&
                      widget.controller.ownershipTransfer != null &&
                      widget.controller.ownershipTransfer?['stage'] !=
                          'COMPLETED')
                    Container(
                        key: const Key('group-transfer-status'),
                        margin: const EdgeInsets.all(16),
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                            color: WeChatColors.elevatedSurface(context),
                            borderRadius: BorderRadius.circular(12)),
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(widget.controller.ownershipTransferMessage,
                                  style: TextStyle(
                                      color: WeChatColors.resolveTextPrimary(
                                          context))),
                              const SizedBox(height: 8),
                              CupertinoButton(
                                  padding: EdgeInsets.zero,
                                  onPressed: widget.controller.state.status ==
                                          GroupChatInfoStatus.saving
                                      ? null
                                      : _refreshPendingStatus,
                                  child: const Text('刷新状态')),
                            ])),
                ]),
                onTap: busy ||
                        (widget.transfer &&
                            widget.controller.ownershipTransferPending)
                    ? null
                    : (member) => setState(() {
                          final id = member.matrixUserId;
                          if (selected.remove(id)) return;
                          if (widget.transfer) selected.clear();
                          if (selected.length < 3) selected.add(id);
                        }))));
  }
}

final class GroupMemberSearchPage extends StatefulWidget {
  const GroupMemberSearchPage(
      {super.key, required this.snapshot, this.identityCache});
  final GroupChatInfoSnapshot snapshot;
  final ProfileRepository? identityCache;
  @override
  State<GroupMemberSearchPage> createState() => _GroupMemberSearchPageState();
}

final class _GroupMemberSearchPageState extends State<GroupMemberSearchPage> {
  String query = '';
  @override
  Widget build(BuildContext context) => widget.identityCache == null
      ? _buildContent(context)
      : ListenableBuilder(
          listenable: widget.identityCache!,
          builder: (context, _) => _buildContent(context));
  Widget _buildContent(BuildContext context) {
    // R12 修复：成员搜索统一走拼音排序/过滤服务（A-Z 分组+全拼/首字母
    // 匹配），替换旧的展示名 contains 过滤。
    final entries = [
      for (final member in widget.snapshot.members)
        MemberDirectoryEntry(
          userId: member.matrixUserId,
          nickname: _resolvedMemberName(widget.identityCache, member),
        ),
    ];
    final sorted = sortAndFilterMemberEntries(entries, query);
    return WeChatPageScaffold.navigation(
      navigationBar: CupertinoNavigationBar(
          backgroundColor: WeChatColors.navigationBackground(context),
          automaticBackgroundVisibility: false,
          enableBackgroundFilterBlur: false,
          middle: Text('群成员')),
      child: SafeArea(
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: CupertinoSearchTextField(
              key: const Key('group-member-search'),
              placeholder: '搜索群成员',
              onChanged: (value) => setState(() => query = value),
            ),
          ),
          Expanded(
            child: sorted.isEmpty
                ? const Center(
                    child: Text('未找到群成员',
                        style: TextStyle(
                            fontSize: 14, color: WeChatColors.textSecondary)))
                : ListView(children: [
                    for (final entry in sorted)
                      WeChatListTile(
                        leading: _memberAvatar(
                            widget.identityCache,
                            widget.snapshot.members.firstWhere((member) =>
                                member.matrixUserId == entry.userId)),
                        title: Text(entry.displayName),
                        subtitle: Text(entry.userId == widget.snapshot.ownerId
                            ? '群主'
                            : widget.snapshot.adminIds.contains(entry.userId)
                                ? '群管理员'
                                : ''),
                      ),
                  ]),
          ),
        ]),
      ),
    );
  }
}

final class GroupMemberRemovalPage extends StatefulWidget {
  const GroupMemberRemovalPage(
      {super.key, required this.controller, this.identityCache});
  final GroupChatInfoController controller;
  final ProfileRepository? identityCache;
  @override
  State<GroupMemberRemovalPage> createState() => _GroupMemberRemovalPageState();
}

final class _GroupMemberRemovalPageState extends State<GroupMemberRemovalPage> {
  final selected = <String>{};
  @override
  Widget build(BuildContext context) => widget.identityCache == null
      ? _buildContent(context)
      : ListenableBuilder(
          listenable: widget.identityCache!,
          builder: (context, _) => _buildContent(context));
  Widget _buildContent(BuildContext context) {
    final snapshot = widget.controller.state.snapshot!;
    final removable = snapshot.members.where((member) =>
        member.matrixUserId != snapshot.ownerId &&
        !(snapshot.isAdmin && snapshot.adminIds.contains(member.matrixUserId)));
    return WeChatPageScaffold.navigation(
      navigationBar: CupertinoNavigationBar(
        backgroundColor: WeChatColors.navigationBackground(context),
        automaticBackgroundVisibility: false,
        enableBackgroundFilterBlur: false,
        middle: const Text('移除群成员'),
        trailing: CupertinoButton(
          padding: EdgeInsets.zero,
          onPressed: selected.isEmpty ? null : _confirm,
          child: const Text('移除'),
        ),
      ),
      child: SafeArea(
        child: _groupSelection(
            members: removable,
            cache: widget.identityCache,
            selected: selected,
            onTap: (member) => setState(() {
                  if (!selected.remove(member.matrixUserId)) {
                    selected.add(member.matrixUserId);
                  }
                })),
      ),
    );
  }

  Future<void> _confirm() async {
    final confirmed = await showCupertinoDialog<bool>(
          context: context,
          builder: (context) => CupertinoAlertDialog(
            title: const Text('移除群成员'),
            content: Text('确定移除 ${selected.length} 位群成员吗？'),
            actions: [
              CupertinoDialogAction(
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('取消')),
              CupertinoDialogAction(
                  isDestructiveAction: true,
                  onPressed: () => Navigator.pop(context, true),
                  child: const Text('移除')),
            ],
          ),
        ) ??
        false;
    if (!confirmed) return;
    await widget.controller.removeMembers(selected.toList());
    if (!mounted) return;
    if (widget.controller.state.status != GroupChatInfoStatus.failed) {
      Navigator.pop(context);
    } else {
      await showCupertinoDialog<void>(
          context: context,
          builder: (context) => CupertinoAlertDialog(
                  title: const Text('移除失败'),
                  content: Text(widget.controller.state.message ?? '请重试'),
                  actions: [
                    CupertinoDialogAction(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('确定'))
                  ]));
    }
  }
}

final class _MemberCell extends StatelessWidget {
  const _MemberCell(
      {super.key,
      this.supportIdentities,
      required this.member,
      this.onTap,
      this.identityCache,
      this.avatarMedia});
  final GroupChatMember member;
  final SupportIdentityRepository? supportIdentities;
  final AvatarMediaCapability? avatarMedia;
  final VoidCallback? onTap;
  final ProfileRepository? identityCache;

  @override
  Widget build(BuildContext context) => CupertinoButton(
      padding: EdgeInsets.zero,
      onPressed: onTap,
      child: Column(
        children: [
          _memberAvatar(identityCache, member, size: 48, media: avatarMedia),
          const SizedBox(height: 5),
          WeChatOfficialName(
            name: _resolvedMemberName(identityCache, member),
            matrixUserId: member.matrixUserId,
            supportIdentities: supportIdentities,
            badgeBelow: true,
            nameStyle: const TextStyle(fontSize: 12),
          ),
        ],
      ));
}

final class _AddMemberCell extends StatelessWidget {
  const _AddMemberCell({super.key, required this.onTap});
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => CupertinoButton(
        padding: EdgeInsets.zero,
        onPressed: onTap,
        child: Column(
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                border: Border.all(
                    color: WeChatColors.resolve(context, WeChatColors.divider)),
                borderRadius: BorderRadius.circular(WeChatRadius.control),
              ),
              child: const Icon(CupertinoIcons.person_add, size: 24),
            ),
            const SizedBox(height: 5),
            const Text('添加', style: TextStyle(fontSize: 12)),
          ],
        ),
      );
}

final class _GroupTextEditPage extends StatefulWidget {
  const _GroupTextEditPage({
    required this.title,
    required this.initialValue,
    required this.maxLength,
  });

  final String title;
  final String initialValue;
  final int maxLength;

  @override
  State<_GroupTextEditPage> createState() => _GroupTextEditPageState();
}

final class _GroupTextEditPageState extends State<_GroupTextEditPage> {
  late final TextEditingController input =
      TextEditingController(text: widget.initialValue);

  void _complete() {
    final value = input.text.trim();
    if (value.characters.length > widget.maxLength) {
      showCupertinoDialog<void>(
        context: context,
        builder: (dialogContext) => CupertinoAlertDialog(
          content: Text('${widget.title}最多支持${widget.maxLength}个字符'),
          actions: [
            CupertinoDialogAction(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('知道了'),
            ),
          ],
        ),
      );
      return;
    }
    Navigator.pop(context, value);
  }

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => WeChatPageScaffold.navigation(
        navigationBar: CupertinoNavigationBar(
          backgroundColor: WeChatColors.navigationBackground(context),
          automaticBackgroundVisibility: false,
          enableBackgroundFilterBlur: false,
          middle: Text(widget.title),
          trailing: CupertinoButton(
            padding: EdgeInsets.zero,
            onPressed: _complete,
            child: const Text('完成'),
          ),
        ),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: CupertinoTextField(
              controller: input,
              maxLength: widget.maxLength,
              maxLines: widget.maxLength > 20 ? 8 : 1,
              autofocus: true,
              padding: const EdgeInsets.all(14),
            ),
          ),
        ),
      );
}

final class GroupMemberPickerPage extends StatefulWidget {
  const GroupMemberPickerPage({
    super.key,
    required this.contacts,
    this.identityCache,
    required this.existingMemberIds,
    required this.onInvite,
  });

  final List<ContactSummary> contacts;
  final ProfileRepository? identityCache;
  final Set<String> existingMemberIds;

  /// matrixUserId（Matrix invite）+ userId（业务 id，服务端自动入群）。
  final Future<void> Function(String matrixUserId, String businessUserId)
      onInvite;

  @override
  State<GroupMemberPickerPage> createState() => _GroupMemberPickerPageState();
}

final class _GroupMemberPickerPageState extends State<GroupMemberPickerPage> {
  final selected = <String>{};
  bool saving = false;

  Future<void> _complete() async {
    if (saving || selected.isEmpty) return;
    setState(() => saving = true);
    final byMatrixId = {
      for (final contact in widget.contacts) contact.matrixUserId: contact
    };
    for (final matrixUserId in selected) {
      final contact = byMatrixId[matrixUserId];
      await widget.onInvite(matrixUserId, contact?.userId ?? '');
    }
    if (mounted) Navigator.maybePop(context);
  }

  @override
  Widget build(BuildContext context) => widget.identityCache == null
      ? _buildContent(context)
      : ListenableBuilder(
          listenable: widget.identityCache!,
          builder: (context, _) => _buildContent(context));
  Widget _buildContent(BuildContext context) {
    final available = widget.contacts
        .where(
          (contact) => !widget.existingMemberIds.contains(contact.matrixUserId),
        )
        .toList(growable: false);
    final byId = {for (final c in available) c.matrixUserId: c};
    return WeChatPageScaffold.navigation(
      navigationBar: CupertinoNavigationBar(
        backgroundColor: WeChatColors.navigationBackground(context),
        automaticBackgroundVisibility: false,
        enableBackgroundFilterBlur: false,
        middle: const Text('添加群成员'),
        trailing: CupertinoButton(
          padding: EdgeInsets.zero,
          onPressed: selected.isEmpty || saving ? null : _complete,
          child: saving ? const CupertinoActivityIndicator() : const Text('完成'),
        ),
      ),
      child: SafeArea(
        child: MemberSelectionList(
            entries: [
              for (final c in available)
                MemberDirectoryEntry(
                    userId: c.matrixUserId,
                    remark: widget.identityCache
                            ?.contactsByMatrixId[c.matrixUserId]?.remark ??
                        c.remark,
                    nickname: c.nickname,
                    username: c.username)
            ],
            selectedIds: selected,
            placeholder: '搜索好友',
            emptyText: '未找到好友',
            avatarBuilder: (e) {
              final c = byId[e.userId]!;
              final identity = widget.identityCache
                  ?.resolveIdentity(userId: c.userId, avatarUrl: c.avatarUrl);
              return UserAvatar(
                  nickname: e.displayName,
                  fallbackSeed: identity?.cacheKey ?? c.username,
                  avatarUrl:
                      identity == null ? c.avatarUrl : identity.avatarUrl,
                  size: WeChatDimensions.contactAvatar);
            },
            onTap: saving
                ? null
                : (e) => setState(() {
                      if (!selected.remove(e.userId)) selected.add(e.userId);
                    })),
      ),
    );
  }
}

final class GroupChatHistoryEntry {
  const GroupChatHistoryEntry({
    required this.sender,
    required this.text,
    this.senderId = '',
    this.eventId = '',
    this.timestamp,
    this.kind = LocalChatSearchKind.text,
  });
  final String sender;
  final String text;
  final String senderId;
  final String eventId;
  final DateTime? timestamp;
  final LocalChatSearchKind kind;
}

final class GroupChatHistorySearchPage extends StatefulWidget {
  const GroupChatHistorySearchPage({
    super.key,
    required this.entries,
    this.isGroup = true,
    this.onEntryTap,
  });
  final List<GroupChatHistoryEntry> entries;
  final bool isGroup;
  final ValueChanged<GroupChatHistoryEntry>? onEntryTap;

  @override
  State<GroupChatHistorySearchPage> createState() =>
      _GroupChatHistorySearchPageState();
}

final class _GroupChatHistorySearchPageState
    extends State<GroupChatHistorySearchPage> {
  String query = '';
  ChatSearchCategory? category;
  DateTime? selectedDate;
  String? selectedSender;

  @override
  Widget build(BuildContext context) {
    final normalized = query.trim().toLowerCase();
    final results = widget.entries
        .where(
          (entry) =>
              (normalized.isEmpty ||
                  entry.text.toLowerCase().contains(normalized) ||
                  entry.sender.toLowerCase().contains(normalized)) &&
              (selectedSender == null || entry.sender == selectedSender) &&
              (selectedDate == null ||
                  (entry.timestamp?.year == selectedDate!.year &&
                      entry.timestamp?.month == selectedDate!.month &&
                      entry.timestamp?.day == selectedDate!.day)) &&
              switch (category) {
                ChatSearchCategory.media =>
                  entry.kind == LocalChatSearchKind.image ||
                      entry.kind == LocalChatSearchKind.video,
                ChatSearchCategory.files =>
                  entry.kind == LocalChatSearchKind.file,
                ChatSearchCategory.links =>
                  RegExp(r'https?://[^\s]+').hasMatch(entry.text),
                _ => true,
              },
        )
        .toList(growable: false);
    return WeChatPageScaffold.navigation(
      navigationBar: CupertinoNavigationBar(
          backgroundColor: WeChatColors.navigationBackground(context),
          automaticBackgroundVisibility: false,
          enableBackgroundFilterBlur: false,
          middle: Text('查找聊天记录')),
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(12),
              child: CupertinoSearchTextField(
                placeholder: '搜索群成员或消息',
                onChanged: (value) => setState(() => query = value),
              ),
            ),
            ColoredBox(
              color: WeChatColors.elevatedSurface(context),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 18),
                child: Wrap(
                  alignment: WrapAlignment.spaceEvenly,
                  spacing: 16,
                  runSpacing: 18,
                  children: [
                    for (final item in chatSearchCategories(
                      isGroup: widget.isGroup,
                    ))
                      CupertinoButton(
                        key: Key('history-category-${item.name}'),
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        onPressed: () => _selectCategory(item),
                        child: SizedBox(
                          width: 82,
                          child: Column(children: [
                            Icon(_categoryIcon(item), size: 26),
                            const SizedBox(height: 7),
                            Text(_categoryLabel(item)),
                          ]),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            Expanded(
              child: ListView(
                children: [
                  for (final group in _group(results).entries) ...[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
                      child: Text(_formatDate(group.key),
                          style: const TextStyle(
                              color: WeChatColors.textSecondary)),
                    ),
                    for (final entry in group.value)
                      WeChatListTile(
                        title: Text(entry.sender),
                        subtitle: Text(entry.text),
                        onTap: widget.onEntryTap == null
                            ? null
                            : () => widget.onEntryTap!(entry),
                      ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _selectCategory(ChatSearchCategory value) async {
    if (value == ChatSearchCategory.date) {
      var selected = selectedDate ?? DateTime.now();
      final picked =
          await WeChatDatePicker.show(context, initialDate: selected);
      if (picked != null && mounted) {
        setState(() {
          category = value;
          selectedDate = picked;
          selectedSender = null;
        });
      }
      return;
    }
    if (value == ChatSearchCategory.members) {
      final senders = widget.entries.map((entry) => entry.sender).toSet();
      await showCupertinoModalPopup<void>(
        context: context,
        builder: (context) => CupertinoActionSheet(
          title: const Text('选择群成员'),
          actions: [
            for (final sender in senders)
              CupertinoActionSheetAction(
                onPressed: () {
                  setState(() {
                    category = value;
                    selectedSender = sender;
                    selectedDate = null;
                  });
                  Navigator.pop(context);
                },
                child: Text(sender),
              ),
          ],
          cancelButton: CupertinoActionSheetAction(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
        ),
      );
      return;
    }
    setState(() {
      category = value;
      selectedDate = null;
      selectedSender = null;
    });
  }

  String _categoryLabel(ChatSearchCategory value) => switch (value) {
        ChatSearchCategory.date => '日期',
        ChatSearchCategory.media => '图片与视频',
        ChatSearchCategory.files => '文件',
        ChatSearchCategory.links => '链接',
        ChatSearchCategory.members => '群成员',
      };

  IconData _categoryIcon(ChatSearchCategory value) => switch (value) {
        ChatSearchCategory.date => CupertinoIcons.calendar,
        ChatSearchCategory.media => CupertinoIcons.photo_on_rectangle,
        ChatSearchCategory.files => CupertinoIcons.doc,
        ChatSearchCategory.links => CupertinoIcons.link,
        ChatSearchCategory.members => CupertinoIcons.person_2,
      };

  Map<DateTime, List<GroupChatHistoryEntry>> _group(
      Iterable<GroupChatHistoryEntry> entries) {
    final result = <DateTime, List<GroupChatHistoryEntry>>{};
    for (final entry in entries) {
      final timestamp = entry.timestamp;
      if (timestamp == null) continue;
      final day = DateTime(timestamp.year, timestamp.month, timestamp.day);
      result.putIfAbsent(day, () => []).add(entry);
    }
    final keys = result.keys.toList()..sort((a, b) => b.compareTo(a));
    return {for (final key in keys) key: result[key]!};
  }

  String _formatDate(DateTime date) =>
      '${date.year}年${date.month}月${date.day}日';
}
