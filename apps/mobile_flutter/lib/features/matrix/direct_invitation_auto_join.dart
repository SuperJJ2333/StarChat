import 'package:matrix/matrix.dart';

import '../../core/permissions/blocked_contacts.dart';
import 'direct_chat_account_data.dart';

final _pendingRegistrations =
    Expando<Map<String, ({String self, String peer})>>();

String? directInvitationPeer(Room room, String self) {
  if (room.membership != Membership.invite || !room.encrypted) return null;
  final invite = room.getState(EventTypes.RoomMember, self);
  final peer = invite?.senderId;
  if (peer == null ||
      peer == self ||
      invite?.content['membership'] != 'invite' ||
      invite?.content['is_direct'] != true ||
      room.directChatMatrixID != peer ||
      blockedContacts.isMatrixIdBlocked(peer)) {
    return null;
  }
  final members = room.getParticipants();
  return members.length == 2 &&
          members.any((user) =>
              user.id == self && user.content['membership'] == 'invite') &&
          members.any(
              (user) => user.id == peer && user.content['membership'] == 'join')
      ? peer
      : null;
}

Future<Room?> finishFriendDirectInvitation(Room room, String self, String peer,
    {bool Function()? ownerCurrent,
    Duration timeout = const Duration(seconds: 15)}) async {
  final client = room.client;
  bool eligible() =>
      ownerCurrent?.call() != false &&
      client.userID == self &&
      !blockedContacts.isMatrixIdBlocked(peer);
  if (!eligible()) {
    return null;
  }
  if (room.membership == Membership.invite) {
    if (directInvitationPeer(room, self) != peer) return null;
    // Room.join() writes m.direct before joining, when the recipient cannot
    // yet inspect the full roster. Only issue the membership request here.
    await client.joinRoomById(room.id).timeout(timeout);
    if (!eligible()) return null;
    if (client.getRoomById(room.id)?.membership != Membership.join) {
      await client.waitForRoomInSync(room.id, join: true).timeout(timeout);
    }
  }
  final joined = client.getRoomById(room.id);
  if (!eligible()) {
    return null;
  }
  if (joined == null ||
      !joined.encrypted ||
      joined.membership != Membership.join) {
    throw StateError('Joined direct chat state is still synchronizing');
  }
  try {
    await recordDirectChat(joined, peer,
        self: self, ownerCurrent: ownerCurrent, timeout: timeout);
  } on DirectChatRosterMismatch catch (error) {
    if (error.retryable) rethrow;
    return null;
  }
  return joined;
}

/// Accept only encrypted direct invitations from current business contacts.
/// Invite-state members come from stripped sync state: /members is forbidden
/// until join. Full member verification follows join before marking the DM.
Future<Set<String>> autoJoinFriendDirectInvites({
  required Client client,
  required Set<String> friendMatrixIds,
  required Set<String> inFlight,
  bool Function()? ownerCurrent,
  bool Function(String peer)? isCurrentFriend,
  Duration operationTimeout = const Duration(seconds: 15),
}) async {
  final self = client.userID;
  if (self == null || ownerCurrent?.call() == false) return {};
  bool friendCurrent(String peer) =>
      friendMatrixIds.contains(peer) && isCurrentFriend?.call(peer) != false;
  final pending = _pendingRegistrations[client] ??= {};
  pending.removeWhere((id, previous) =>
      previous.self != self ||
      !friendCurrent(previous.peer) ||
      blockedContacts.isMatrixIdBlocked(previous.peer) ||
      ![Membership.invite, Membership.join]
          .contains(client.getRoomById(id)?.membership));
  final joined = <String>{};
  final operations = <Future<void>>[];
  for (final room in List<Room>.of(client.rooms)) {
    if (inFlight.contains(room.id)) continue;
    final peer = room.membership == Membership.join
        ? pending[room.id]?.peer
        : directInvitationPeer(room, self);
    if (peer == null || !friendCurrent(peer)) continue;
    pending[room.id] = (self: self, peer: peer);
    inFlight.add(room.id);
    operations.add(() async {
      try {
        final current = await finishFriendDirectInvitation(room, self, peer,
            ownerCurrent: () =>
                ownerCurrent?.call() != false && friendCurrent(peer),
            timeout: operationTimeout);
        if (current != null) joined.add(current.id);
        pending.remove(room.id);
      } catch (_) {
        // A later sync can finish this specific invite even if /join succeeded.
      } finally {
        inFlight.remove(room.id);
      }
    }());
  }
  await Future.wait(operations);
  return joined;
}
