import 'dart:ui' as ui;
import 'package:flutter/widgets.dart';
import 'dart:typed_data';
import '../../ui/chat/group_avatar_mosaic.dart';
import '../../ui/foundation/wechat_tokens.dart';
import '../../ui/foundation/avatar_cache.dart';
import 'notification_event.dart';

/// Auth headers stay in the local media request; only decoded display bytes
/// reach native presentation. Cache identities contain no bearer credentials.
Future<Uint8List?> loadNotificationAvatar(NotificationEvent event) async {
  if (event.groupAvatarMembers.isNotEmpty) {
    try {
      return await _renderMosaic(event.groupAvatarMembers);
    } catch (_) {
      return null;
    }
  }
  return _loadImage(event.avatarUrl, event.avatarSeed ?? event.conversationId,
      event.avatarHeaders);
}

Future<Uint8List?> _loadImage(
    String? url, String seed, Map<String, String> headers) async {
  if (url == null || url.isEmpty) return null;
  try {
    final key = AvatarCache.cacheKey(userId: seed, avatarUrl: url);
    final cached = await AvatarCache.manager.getFileFromCache(key);
    final file = cached?.file ??
        await AvatarCache.manager
            .getSingleFile(url, key: key, headers: headers);
    if (await file.length() > 512 * 1024) return null;
    return await file.readAsBytes();
  } catch (_) {
    return null;
  }
}

Future<Uint8List?> _renderMosaic(List<NotificationAvatarMember> members) async {
  const size = 96;
  const gap = size * .045;
  final visible = members.take(9).toList();
  final images = await Future.wait(visible.map((member) async {
    final bytes = await _loadImage(member.url, member.seed, member.headers);
    if (bytes == null) return null;
    try {
      final codec = await ui.instantiateImageCodec(bytes,
          targetWidth: size, targetHeight: size);
      try {
        return (await codec.getNextFrame()).image;
      } finally {
        codec.dispose();
      }
    } catch (_) {
      return null;
    }
  }));
  final grid = GroupAvatarLayout.gridDimensionForCount(visible.length);
  final side = (size - (grid + 1) * gap) / grid;
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawColor(const Color(0xffd9dde1), BlendMode.src);
  for (var i = 0; i < visible.length; i++) {
    final rect = Rect.fromLTWH(gap + (i % grid) * (gap + side),
        gap + (i ~/ grid) * (gap + side), side, side);
    final member = visible[i];
    canvas.save();
    canvas.clipRRect(RRect.fromRectAndRadius(rect, Radius.circular(side * .1)));
    final image = images[i];
    if (image != null) {
      paintImage(canvas: canvas, rect: rect, image: image, fit: BoxFit.cover);
    } else {
      final color = [
        WeChatColors.avatarFallbackBlue,
        WeChatColors.avatarFallbackGreen,
        WeChatColors.avatarFallbackOrange,
        WeChatColors.avatarFallbackPurple
      ][member.seed.codeUnits.fold<int>(0, (a, b) => a + b) % 4];
      canvas.drawRect(rect, Paint()..color = color);
      final name = member.name.trim();
      final text = TextPainter(
          text: TextSpan(
              text: name.isEmpty ? '?' : name.characters.first,
              style: TextStyle(
                  color: WeChatColors.lightTextPrimary,
                  fontSize: side * WeChatTypography.avatarInitialScale)),
          textDirection: TextDirection.ltr)
        ..layout();
      text.paint(canvas, rect.center - Offset(text.width / 2, text.height / 2));
      text.dispose();
    }
    canvas.restore();
  }
  final picture = recorder.endRecording();
  try {
    final bitmap = await picture.toImage(size, size);
    try {
      return (await bitmap.toByteData(format: ui.ImageByteFormat.png))
          ?.buffer
          .asUint8List();
    } finally {
      bitmap.dispose();
    }
  } finally {
    picture.dispose();
    for (final image in images) {
      image?.dispose();
    }
  }
}
