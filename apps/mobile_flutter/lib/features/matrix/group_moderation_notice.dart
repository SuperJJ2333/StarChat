import 'group_chat_info_controller.dart';

const groupMemberMuteEventType = 'com.changliao.group.member_mute';

String? groupModerationNoticeText(
    String type,
    String? key,
    Map<String, dynamic> content,
    Map<String, dynamic>? previous,
    String Function(String) name) {
  if (type == groupMemberMuteEventType) {
    final duration = groupMuteDurations[content['seconds']];
    if (key == null || !key.startsWith('member.@') || duration == null) {
      return null;
    }
    return '${name(key.substring('member.'.length))}被禁言了$duration';
  }
  if (type != 'm.room.power_levels' || key != '' || previous == null) {
    return null;
  }
  final before = previous['users'] as Map? ?? const {};
  final after = content['users'] as Map? ?? const {};
  int role(Map users, String id, Map state) {
    final value = users[id] ?? state['users_default'];
    return value is int ? value : 0;
  }

  final changes = <String>[];
  final promotedOwners = <String>[];
  final formerOwners = <String>[];
  for (final id in {...before.keys, ...after.keys}.whereType<String>()) {
    final oldLevel = role(before, id, previous);
    final newLevel = role(after, id, content);
    if (newLevel >= 100 && oldLevel < 100) {
      promotedOwners.add(id);
    } else if (oldLevel >= 100 && newLevel < 100) {
      formerOwners.add(id);
    } else if (oldLevel < 50 && newLevel >= 50) {
      changes.add('${name(id)}已成为管理员');
    } else if (oldLevel >= 50 && newLevel < 50) {
      changes.add('${name(id)}的管理员身份已解除');
    }
  }
  if (promotedOwners.length == 1 && formerOwners.length == 1) {
    changes.insert(
        0, '群主已由${name(formerOwners.single)}转让给${name(promotedOwners.single)}');
  }
  return changes.isEmpty ? null : changes.join('，');
}
