import '../../core/business_api_error.dart';
import '../contacts/contact_models.dart';
import 'profile_repository.dart';

/// 单聊对端的权威确认结果：friend = 已写入/已存在于本机好友身份缓存；
/// notFriend = 业务 API 给出的确定结论（非好友/不存在/身份不符/被拉黑）。
enum DirectPeerConfirmation { friend, notFriend }

/// 服务端代建的好友关系（自动添加的默认客服）没有客户端 accept 步骤，
/// 本地好友目录可能落后或刷新失败，这里按业务 API 的权威关系补一次确认。
/// 它只修复本地目录投影，不授予任何发送权限——发送仍走既有发送门
/// （好友关系判定 + 拉黑 + 房间租约）。
Future<DirectPeerConfirmation> confirmDirectPeer({
  required ProfileRepository cache,
  required String matrixUserId,
  required Future<Map<String, dynamic>> Function(String matrixUserId) lookup,
  bool Function(String userId)? isBlocked,
}) async {
  final accountKey = cache.accountKey;
  // Same owner-Matrix-ID extraction as ProfileRepository.resolveIdentity.
  final ownerMatrixId = accountKey?.startsWith('matrix:') == true
      ? accountKey!.substring(7)
      : accountKey;
  if (matrixUserId.isEmpty || matrixUserId == ownerMatrixId) {
    return DirectPeerConfirmation.notFriend;
  }
  if (cache.contactsByMatrixId.containsKey(matrixUserId)) {
    return DirectPeerConfirmation.friend;
  }
  Map<String, dynamic> profile;
  try {
    profile = await lookup(matrixUserId);
  } on BusinessApiException catch (error) {
    if (error.statusCode == 404) return DirectPeerConfirmation.notFriend;
    rethrow;
  }
  if (profile['relationship_state']?.toString() != 'FRIEND') {
    return DirectPeerConfirmation.notFriend;
  }
  final userId = profile['user_id']?.toString() ?? '';
  if (userId.isEmpty) return DirectPeerConfirmation.notFriend;
  final returnedMatrixId = profile['matrix_user_id']?.toString() ?? '';
  if (returnedMatrixId.isNotEmpty && returnedMatrixId != matrixUserId) {
    return DirectPeerConfirmation.notFriend;
  }
  if (isBlocked?.call(userId) == true) {
    return DirectPeerConfirmation.notFriend;
  }
  // Only this account's existing contact preferences are trusted here.
  // Older servers may include the peer's private preferences.
  ContactSummary? ownContact;
  for (final contact in cache.contacts) {
    if (contact.userId == userId) {
      ownContact = contact;
      break;
    }
  }
  final nickname = (profile['nickname']?.toString().isNotEmpty ?? false)
      ? profile['nickname'].toString()
      : profile['username']?.toString();
  await cache.applyUpdatedContact(ContactSummary(
    userId: userId,
    username: profile['username']?.toString() ?? '',
    matrixUserId: matrixUserId,
    nickname: nickname,
    avatarUrl: profile['avatar_url']?.toString(),
    remark: ownContact?.remark,
    tags: ownContact?.tags ?? const [],
    momentsPermission: ownContact?.momentsPermission ?? 'DEFAULT',
    starred: ownContact?.starred ?? false,
    nudgeSuffix: ownContact?.nudgeSuffix,
    supportChatPinned: ownContact?.supportChatPinned ?? false,
    lastSeenAt: ownContact?.lastSeenAt,
    lastSeenKnown: ownContact?.lastSeenKnown ?? false,
  ));
  return DirectPeerConfirmation.friend;
}
