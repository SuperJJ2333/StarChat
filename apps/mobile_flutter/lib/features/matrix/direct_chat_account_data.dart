import 'package:matrix/matrix.dart';

import '../../core/permissions/blocked_contacts.dart';

final _directWrites = Expando<Future<void>>();

final class DirectChatRosterMismatch extends StateError {
  DirectChatRosterMismatch({this.retryable = false})
      : super('Direct chat membership has changed');
  final bool retryable;
}

/// Confirm the active pair against the homeserver. requestParticipants() can
/// return an apparently complete but stale local roster under lazy loading.
Future<String> confirmDirectRoomMembers(Room room,
    {required String self,
    required String peer,
    required bool allowInvitedPeer,
    required void Function() validateOwner,
    Duration timeout = const Duration(seconds: 15)}) async {
  void requireRoom() {
    validateOwner();
    if (self == peer ||
        room.client.userID != self ||
        !identical(room.client.getRoomById(room.id), room) ||
        room.membership != Membership.join ||
        !room.encrypted) {
      throw DirectChatRosterMismatch();
    }
  }

  requireRoom();
  final before = {
    for (final id in [self, peer]) id: room.getState(EventTypes.RoomMember, id),
  };
  final events = await room.client
      .getMembersByRoom(room.id, notMembership: Membership.leave)
      .timeout(timeout);
  requireRoom();
  if (events == null) throw StateError('Direct chat members are unavailable');
  final active = <String, MatrixEvent>{};
  for (final event in events) {
    final id = event.stateKey;
    final status = event.content['membership'];
    if (status == 'leave') continue;
    if (event.type != EventTypes.RoomMember ||
        (event.roomId != null && event.roomId != room.id) ||
        id == null ||
        (id != self && id != peer) ||
        active.containsKey(id) ||
        (status != 'join' && status != 'invite')) {
      throw DirectChatRosterMismatch();
    }
    active[id] = event;
  }
  final peerStatus = active[peer]?.content['membership'];
  if (active[self]?.content['membership'] != 'join' ||
      (peerStatus != 'join' && !(allowInvitedPeer && peerStatus == 'invite'))) {
    throw DirectChatRosterMismatch(retryable: true);
  }
  _requireLocalPair(room, self, peer, peerStatus as String, allowMissing: true);
  for (final entry in active.entries) {
    requireRoom();
    if (room.getState(EventTypes.RoomMember, entry.key) != null) continue;
    if (before[entry.key] != null) {
      // A newer local sync removed a member during the request.
      throw DirectChatRosterMismatch(retryable: true);
    }
    room.setState(Event.fromMatrixEvent(entry.value, room).asUser);
  }
  requireRoom();
  _requireLocalPair(room, self, peer, peerStatus);
  return peerStatus;
}

void _requireLocalPair(Room room, String self, String peer, String peerStatus,
    {bool allowMissing = false}) {
  final members = room.getParticipants();
  if (members.any((user) => user.id != self && user.id != peer)) {
    throw DirectChatRosterMismatch();
  }
  for (final (id, expected) in [(self, 'join'), (peer, peerStatus)]) {
    final event = room.getState(EventTypes.RoomMember, id);
    if (event == null && allowMissing) continue;
    if (event?.content['membership'] != expected) {
      throw DirectChatRosterMismatch(retryable: true);
    }
  }
  final joined = room.summary.mJoinedMemberCount;
  final invited = room.summary.mInvitedMemberCount;
  // Room defaults missing summary counts to zero. A positive reported count
  // carries evidence and must agree with the server's active pair.
  if ((joined ?? 0) + (invited ?? 0) > 0 &&
      ((joined != null && joined != (peerStatus == 'join' ? 2 : 1)) ||
          (invited != null && invited != (peerStatus == 'join' ? 0 : 1)))) {
    throw DirectChatRosterMismatch(retryable: true);
  }
}

/// Record one already-verified room without replacing other rooms with an
/// older /sync snapshot. m.direct is one account-wide document.
Future<void> recordDirectChat(Room room, String peer,
    {required String self,
    bool allowInvitedPeer = false,
    bool Function()? ownerCurrent,
    Duration timeout = const Duration(seconds: 15)}) {
  final client = room.client;
  void requireCurrent() {
    if (ownerCurrent?.call() == false ||
        peer == self ||
        client.userID != self ||
        !identical(client.getRoomById(room.id), room) ||
        room.membership != Membership.join ||
        !room.encrypted ||
        blockedContacts.isMatrixIdBlocked(peer)) {
      throw DirectChatRosterMismatch();
    }
  }

  final previous = _directWrites[client] ?? Future<void>.value();
  final write = previous.then((_) async {
    requireCurrent();
    final before = client.accountData['m.direct'];
    Map<String, Object?> document;
    try {
      document = await client.getAccountData(self, 'm.direct').timeout(timeout);
    } on MatrixException catch (error) {
      if (error.error != MatrixError.M_NOT_FOUND) rethrow;
      document = {};
    }
    final peerStatus = await confirmDirectRoomMembers(room,
        self: self,
        peer: peer,
        allowInvitedPeer: allowInvitedPeer,
        validateOwner: requireCurrent,
        timeout: timeout);
    requireCurrent();
    _requireLocalPair(room, self, peer, peerStatus);
    if (!identical(client.accountData['m.direct'], before)) {
      // A newer sync arrived while this GET was pending. Retry from the
      // server on the next sync/open instead of PUTting this older document.
      throw StateError('Direct chat account data changed during refresh');
    }
    final existing = document[peer];
    if (existing != null && existing is! List) {
      throw StateError('Invalid direct chat account data');
    }
    final roomsForPeer = existing as List?;
    if (roomsForPeer?.contains(room.id) != true) {
      document = {
        ...document,
        peer: [...?roomsForPeer, room.id],
      };
      // The caller can time out independently. Keep actual PUTs ordered even
      // if an acknowledgement arrives after the caller's deadline.
      await client.setAccountData(self, 'm.direct', document);
    }
    requireCurrent();
    _requireLocalPair(room, self, peer, peerStatus);
    if (identical(client.accountData['m.direct'], before)) {
      client.accountData['m.direct'] =
          BasicEvent(type: 'm.direct', content: document);
    }
  });
  _directWrites[client] = write.then<void>((_) {}, onError: (Object _) {});
  return write.timeout(timeout);
}
