import 'package:flutter/cupertino.dart';

import '../../ui/components/user_avatar.dart';
import '../contacts/member_directory_service.dart';
import '../contacts/member_selection_list.dart';
import 'matrix_user_avatar.dart';

/// A member from the current joined Matrix room snapshot plus an optional,
/// verified business identity. Matrix IDs are only display/routing identities;
/// financial requests must use [businessUserId].
final class GroupMemberIdentity {
  const GroupMemberIdentity({
    required this.matrixUserId,
    required this.displayName,
    this.matrixAvatarUri,
    this.businessUserId,
    this.businessAvatarUrl,
  });

  final String matrixUserId;
  final String displayName;
  final Uri? matrixAvatarUri;
  final String? businessUserId;
  final String? businessAvatarUrl;

  GroupMemberIdentity withBusinessIdentity({
    required String userId,
    String? avatarUrl,
  }) =>
      GroupMemberIdentity(
        matrixUserId: matrixUserId,
        displayName: displayName,
        matrixAvatarUri: matrixAvatarUri,
        businessUserId: userId,
        businessAvatarUrl: avatarUrl ?? businessAvatarUrl,
      );
}

/// Shared, joined-members-only presentation for group transfer and exclusive
/// red-packet recipients. It never owns or loads a full contacts directory.
final class GroupMemberPicker extends StatelessWidget {
  const GroupMemberPicker({
    super.key,
    required this.title,
    required this.members,
    this.selectedMatrixUserId,
    this.avatarMedia,
    this.avatarCacheKeyForMember,
    this.itemKeyPrefix = 'group-member',
    this.onSelected,
  });

  final String title;
  final List<GroupMemberIdentity> members;
  final String? selectedMatrixUserId;
  final AvatarMediaCapability? avatarMedia;
  final String? Function(GroupMemberIdentity)? avatarCacheKeyForMember;
  final String itemKeyPrefix;
  final ValueChanged<GroupMemberIdentity>? onSelected;

  static Future<GroupMemberIdentity?> show(
    BuildContext context, {
    required String title,
    required List<GroupMemberIdentity> members,
    String? selectedMatrixUserId,
    AvatarMediaCapability? avatarMedia,
    String? Function(GroupMemberIdentity)? avatarCacheKeyForMember,
    required String itemKeyPrefix,
  }) =>
      showCupertinoModalPopup<GroupMemberIdentity>(
        context: context,
        builder: (popupContext) => CupertinoPopupSurface(
          child: SafeArea(
            child: SizedBox(
              height: 400,
              child: GroupMemberPicker(
                title: title,
                members: members,
                selectedMatrixUserId: selectedMatrixUserId,
                avatarMedia: avatarMedia,
                avatarCacheKeyForMember: avatarCacheKeyForMember,
                itemKeyPrefix: itemKeyPrefix,
                onSelected: (member) => Navigator.pop(popupContext, member),
              ),
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final byId = {for (final member in members) member.matrixUserId: member};
    return Column(children: [
      Expanded(
          child: MemberSelectionList(
        header: Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(title,
                style: const TextStyle(
                    fontSize: 15, fontWeight: FontWeight.w600))),
        entries: [
          for (final m in members)
            MemberDirectoryEntry(
                userId: m.matrixUserId,
                nickname: m.displayName,
                username: m.matrixUserId)
        ],
        selectedIds: {if (selectedMatrixUserId != null) selectedMatrixUserId!},
        searchKey: const Key('group-member-picker-search'),
        placeholder: '搜索成员',
        emptyText: members.isEmpty ? '群成员尚未加载，请稍后再试' : '没有匹配的群成员',
        listKey: Key('$itemKeyPrefix-list'),
        rowKey: (e) => Key('$itemKeyPrefix-${e.userId}'),
        avatarBuilder: (e) => GroupMemberAvatar(
            member: byId[e.userId]!,
            avatarMedia: avatarMedia,
            avatarCacheKey: avatarCacheKeyForMember?.call(byId[e.userId]!)),
        onTap: onSelected == null ? null : (e) => onSelected!(byId[e.userId]!),
      )),
      CupertinoButton(
          onPressed: () => Navigator.maybePop(context), child: const Text('取消'))
    ]);
  }
}

/// Renders a selected member consistently in pickers and form headers.
final class GroupMemberAvatar extends StatelessWidget {
  const GroupMemberAvatar(
      {super.key,
      required this.member,
      required this.avatarMedia,
      this.avatarCacheKey,
      this.size = 36});
  final GroupMemberIdentity member;
  final AvatarMediaCapability? avatarMedia;
  final String? avatarCacheKey;
  final double size;

  @override
  Widget build(BuildContext context) {
    if (avatarCacheKey != null &&
        member.businessAvatarUrl != null &&
        member.businessAvatarUrl!.startsWith(RegExp(r'https?://'))) {
      return UserAvatar(
          avatarCacheKey: avatarCacheKey,
          nickname: member.displayName,
          fallbackSeed: member.businessUserId ?? member.matrixUserId,
          avatarUrl: member.businessAvatarUrl,
          size: size);
    }
    if (member.matrixAvatarUri != null && avatarMedia != null) {
      return MatrixUserAvatar(
          avatarMedia: avatarMedia!,
          nickname: member.displayName,
          fallbackSeed: member.matrixUserId,
          matrixAvatarUri: member.matrixAvatarUri,
          size: size,
          diagnosticSource: 'group-member-picker');
    }
    return UserAvatar(
        nickname: member.displayName,
        fallbackSeed: member.matrixUserId,
        size: size);
  }
}
