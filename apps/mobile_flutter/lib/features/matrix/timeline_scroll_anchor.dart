import 'dart:math' as math;

import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/widgets.dart';
import '../../ui/chat/message_scroll_locator.dart';

/// A reverse lazy timeline whose overlapping windows retain their painted rows.
///
/// Replacing the newest half of a bounded ListView changes the pixel origin.
/// Seeking back after paint exposes unrelated rows for several frames. Instead,
/// use a currently visible retained row as the center of two slivers and rebase
/// its scroll coordinate before layout. Only the bounded window is built; no
/// height estimates, post-frame jumps, or gesture cancellation are required.
///
/// [eventIds] are newest first. With a center sliver the newest edge can be
/// negative: callers must use minScrollExtent/extentBefore rather than zero.
class AnchoredTimelineList extends StatefulWidget {
  const AnchoredTimelineList({
    super.key,
    required this.controller,
    required this.eventIds,
    required this.messageKeys,
    required this.itemBuilder,
    this.padding = EdgeInsets.zero,
    this.followLatest = true,
    this.latestFollowRequested,
    this.returnToLatestRequested,
    this.onOriginRebased,
  });

  final ScrollController controller;
  final List<String> eventIds;
  final Map<String, GlobalKey> messageKeys;
  final IndexedWidgetBuilder itemBuilder;
  final EdgeInsets padding;

  /// Only enable for the live window, excluding explicit window transitions.
  final bool followLatest;

  /// Explicit local send keeps lazy layout refinements at the newest edge.
  /// The owner cancels this intent when the user navigates away.
  final bool Function()? latestFollowRequested;

  /// A tap on the return button takes precedence over a pending window shift.
  final bool Function()? returnToLatestRequested;

  /// Coordinate correction only; owners must not count it as reader movement.
  final ValueChanged<double>? onOriginRebased;

  @override
  State<AnchoredTimelineList> createState() => _AnchoredTimelineListState();
}

class _AnchoredTimelineListState extends State<AnchoredTimelineList> {
  final _viewportKey = GlobalKey();
  String? _centerId;
  bool _followLatestBeforePaint = false;
  double? _viewportHeight;
  double? _distanceFromLatestBeforeUpdate;
  double _spaceBelowLatest = 0;
  bool _userScrolled = false;

  bool _shouldFollowLatest() =>
      (widget.returnToLatestRequested?.call() ?? false) ||
      (widget.followLatest &&
          (_followLatestBeforePaint ||
              (widget.latestFollowRequested?.call() ?? false)));

  void _correctLayoutPosition(ScrollPosition position, double pixels,
      {bool originRebase = true}) {
    if (!position.hasPixels) {
      position.correctPixels(pixels);
      return;
    }
    // Mark the correction for the next layout even if its extents stay equal.
    // Flutter then rebases ballistic motion at the current velocity, while a
    // held drag retains its activity and gesture.
    final delta = pixels - position.pixels;
    position.correctBy(delta);
    if (originRebase && delta != 0) widget.onOriginRebased?.call(delta);
  }

  void _followLatestForNextLayout() {
    _followLatestBeforePaint = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _followLatestBeforePaint = false;
    });
  }

  bool _handleScroll(Notification notification) {
    if (notification is ScrollMetricsNotification) {
      if (notification.depth == 0) _trimSpaceAfterLayout();
      return false;
    }
    if (notification is! ScrollNotification || notification.depth != 0) {
      return false;
    }
    if ((notification is ScrollStartNotification &&
            notification.dragDetails != null) ||
        (notification is UserScrollNotification &&
            notification.direction != ScrollDirection.idle)) {
      _userScrolled = true;
    }
    if (notification is ScrollEndNotification && _userScrolled) {
      _userScrolled = false;
      _trimSpaceAfterLayout(fromScroll: true);
    }
    return false;
  }

  void _trimSpaceAfterLayout({bool fromScroll = false}) {
    final space = _spaceBelowLatest;
    if (space == 0) return;

    // Use the laid-out bounds. As newer messages fill the gap, remove only
    // space beyond the reader's current offset so no painted row moves.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _spaceBelowLatest != space ||
          !widget.controller.hasClients) {
        return;
      }
      final position = widget.controller.position;
      if (!position.hasContentDimensions ||
          position.isScrollingNotifier.value) {
        return;
      }
      final distance = position.extentBefore;
      final reachLatest = fromScroll && widget.followLatest && distance < .5;
      final remaining =
          reachLatest ? 0.0 : (space - distance).clamp(0.0, space);
      if (space - remaining < .5) return;
      if (reachLatest) _followLatestForNextLayout();
      setState(() => _spaceBelowLatest = remaining);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void initState() {
    super.initState();
    _centerId = widget.eventIds.firstOrNull;
  }

  @override
  void didUpdateWidget(covariant AnchoredTimelineList oldWidget) {
    super.didUpdateWidget(oldWidget);
    final position =
        widget.controller.hasClients ? widget.controller.position : null;
    if (position != null && position.hasContentDimensions) {
      // The old bounds belong to the old center. Remember the real distance
      // before rebasing onto another row in this same frame.
      _distanceFromLatestBeforeUpdate ??= position.extentBefore;
      if (widget.followLatest &&
          _spaceBelowLatest == 0 &&
          position.extentBefore < .5 &&
          !position.isScrollingNotifier.value) {
        // Keep the original sliver and its existing row elements. Changing the
        // center for each new message reparents every bubble and forces its
        // inherited dependencies to rebuild. Physics applies the new minimum
        // during layout, before paint, after new row heights are known.
        _followLatestForNextLayout();
      }
    }
    // Ordinary edits and prepending older rows do not move the coordinate
    // origin. Appending newer rows also preserves it while reading history.
    final readingHistory = position != null &&
        position.hasContentDimensions &&
        (position.extentBefore >= .5 || _spaceBelowLatest > 0) &&
        !position.isScrollingNotifier.value;
    final oldLeading = oldWidget.eventIds.firstOrNull == _centerId
        ? oldWidget.padding.bottom
        : 0.0;
    final newLeading =
        widget.eventIds.firstOrNull == _centerId ? widget.padding.bottom : 0.0;
    if (!readingHistory &&
        _centerId != null &&
        widget.eventIds.contains(_centerId) &&
        (!widget.controller.hasClients ||
            !widget.controller.position.isScrollingNotifier.value ||
            _sameOrderAroundCenter(oldWidget.eventIds, widget.eventIds))) {
      if (oldLeading != newLeading && widget.controller.hasClients) {
        final position = widget.controller.position;
        _correctLayoutPosition(
            position, position.pixels + newLeading - oldLeading);
      }
      return;
    }
    final viewport = _viewportKey.currentContext?.findRenderObject();
    if (viewport is RenderBox &&
        viewport.hasSize &&
        widget.controller.hasClients) {
      final bounds = viewport.localToGlobal(Offset.zero) & viewport.size;
      // Keep an established visible reading origin through sequential metadata
      // updates. Choosing another row each time would accumulate layout drift.
      final centerBox =
          widget.messageKeys[_centerId]?.currentContext?.findRenderObject();
      if (readingHistory &&
          widget.eventIds.contains(_centerId) &&
          widget.padding == oldWidget.padding &&
          centerBox is RenderBox &&
          centerBox.attached &&
          centerBox.hasSize) {
        final centerRect =
            centerBox.localToGlobal(Offset.zero) & centerBox.size;
        if (centerRect.top >= bounds.top &&
            centerRect.bottom <= bounds.bottom) {
          if (oldLeading != newLeading) {
            _correctLayoutPosition(
                position, position.pixels + newLeading - oldLeading);
          }
          return;
        }
      }
      (String, Rect)? retained;
      for (final id in widget.eventIds) {
        final box = widget.messageKeys[id]?.currentContext?.findRenderObject();
        if (box is! RenderBox || !box.attached || !box.hasSize) continue;
        final rect = box.localToGlobal(Offset.zero) & box.size;
        if (!rect.overlaps(bounds)) continue;
        retained ??= (id, rect);
        // Prefer a fully visible reading row over a newer bubble whose bottom
        // lies outside the viewport. Hydration can change that newer bubble's
        // height even when every event ID remains unchanged.
        if (!readingHistory ||
            (rect.top >= bounds.top && rect.bottom <= bounds.bottom)) {
          retained = (id, rect);
          break;
        }
      }
      if (retained != null) {
        final (id, rect) = retained;
        _centerId = id;
        // In reverse layout the center row's bottom is the sliver origin.
        // Rebase layout and its ongoing simulation together. The next tick
        // must not restore pixels from a simulation with the old origin.
        final leadingPadding =
            widget.eventIds.first == id ? widget.padding.bottom : 0.0;
        _correctLayoutPosition(widget.controller.position,
            rect.bottom - bounds.bottom + leadingPadding);
        return;
      }
    }
    // A non-overlapping navigation (latest/date/search) has no retained anchor.
    // Start at its newest edge; explicit message locating remains the caller's
    // responsibility.
    _centerId = widget.eventIds.firstOrNull;
    _spaceBelowLatest = 0;
    _distanceFromLatestBeforeUpdate = 0;
    if (widget.controller.hasClients) {
      _correctLayoutPosition(widget.controller.position, 0,
          originRebase: false);
    }
  }

  // An edge-only addition leaves distances to the existing origin unchanged.
  // Filling a gap inside a page can move the reader even if the origin survives.
  bool _sameOrderAroundCenter(List<String> oldIds, List<String> newIds) {
    final oldOrigin = oldIds.indexOf(_centerId!);
    final newOrigin = newIds.indexOf(_centerId!);
    if (oldOrigin < 0 || newOrigin < 0) return false;
    for (var i = oldOrigin - 1, j = newOrigin - 1; i >= 0 && j >= 0; i--, j--) {
      if (oldIds[i] != newIds[j]) return false;
    }
    for (var i = oldOrigin + 1, j = newOrigin + 1;
        i < oldIds.length && j < newIds.length;
        i++, j++) {
      if (oldIds[i] != newIds[j]) return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final center = widget.eventIds.indexOf(_centerId ?? '');
    final split = center < 0 ? 0 : center;
    final centerKey = ValueKey(('timeline-center', _centerId));
    Widget sliver({required bool before}) {
      final count = before ? split : widget.eventIds.length - split;
      int sourceIndex(int index) => before ? split - index - 1 : split + index;
      return SliverPadding(
        key: before ? ValueKey(('timeline-before', _centerId)) : centerKey,
        padding: EdgeInsets.only(
          left: widget.padding.left,
          right: widget.padding.right,
          top: before ? 0 : widget.padding.top,
          bottom: before || split == 0 ? widget.padding.bottom : 0,
        ),
        sliver: SliverList(
          delegate: SliverChildBuilderDelegate(
            (context, index) => widget.itemBuilder(context, sourceIndex(index)),
            childCount: count,
            findChildIndexCallback: (key) {
              if (key is! ValueKey<String>) return null;
              final index = widget.eventIds.indexOf(key.value);
              if (index < 0 || (before ? index >= split : index < split)) {
                return null;
              }
              return before ? split - index - 1 : index - split;
            },
          ),
        ),
      );
    }

    return SizedBox(
      key: _viewportKey,
      child: LayoutBuilder(builder: (context, constraints) {
        final previousHeight = _viewportHeight;
        _viewportHeight = constraints.maxHeight;
        final savedDistance = _distanceFromLatestBeforeUpdate;
        _distanceFromLatestBeforeUpdate = null;
        if (_shouldFollowLatest()) {
          _spaceBelowLatest = 0;
        } else if (previousHeight != null &&
            previousHeight != constraints.maxHeight &&
            widget.controller.hasClients) {
          final position = widget.controller.position;
          final distance = savedDistance ?? position.extentBefore;
          if (position.hasContentDimensions &&
              (distance >= .5 || _spaceBelowLatest > 0)) {
            // Reverse layout is positioned from the bottom. Apply the change
            // once before layout, rebasing both an active simulation and the
            // owner's reading coordinates without cancelling a held drag.
            final growth = constraints.maxHeight - previousHeight;
            // Keep the old reading position when the expanded viewport has
            // more space than the newer rows can fill. This lets the framework
            // keep the adjusted offset inside its valid scroll range.
            final newPixels = position.pixels - growth;
            var space = _spaceBelowLatest + growth - distance;
            if (savedDistance != null && growth > 0) {
              // The new rows can shrink or disappear in this layout. Reserve
              // enough for the rebased offset even if their extent is zero.
              space = math.max(space, -newPixels);
            }
            _spaceBelowLatest = space.clamp(0.0, constraints.maxHeight);
            _correctLayoutPosition(position, newPixels);
          }
        }
        _trimSpaceAfterLayout();
        return NotificationListener<Notification>(
          onNotification: _handleScroll,
          child: CustomScrollView(
            controller: widget.controller,
            physics:
                _FollowTimelineLatestPhysics(shouldFollow: _shouldFollowLatest),
            reverse: true,
            center: centerKey,
            slivers: [
              if (_spaceBelowLatest > 0)
                SliverToBoxAdapter(child: SizedBox(height: _spaceBelowLatest)),
              if (split > 0) sliver(before: true),
              sliver(before: false),
            ],
          ),
        );
      }),
    );
  }
}

class _FollowTimelineLatestPhysics extends ScrollPhysics {
  const _FollowTimelineLatestPhysics(
      {required this.shouldFollow, super.parent});
  final bool Function() shouldFollow;

  @override
  _FollowTimelineLatestPhysics applyTo(ScrollPhysics? ancestor) =>
      _FollowTimelineLatestPhysics(
          shouldFollow: shouldFollow, parent: buildParent(ancestor));

  @override
  double adjustPositionForNewDimensions({
    required ScrollMetrics oldPosition,
    required ScrollMetrics newPosition,
    required bool isScrolling,
    required double velocity,
  }) {
    // Lazy slivers refine their estimates in multiple layout passes. Keep the
    // latest edge through all of them, including same-ID media geometry changes.
    if (!isScrolling && shouldFollow()) {
      return newPosition.minScrollExtent;
    }
    return super.adjustPositionForNewDimensions(
        oldPosition: oldPosition,
        newPosition: newPosition,
        isScrolling: isScrolling,
        velocity: velocity);
  }
}

/// Pixel position of an actually laid-out row, independent of estimated row
/// heights. Used only across explicit overlapping viewport changes.
final class TimelineScrollAnchor {
  TimelineScrollAnchor(this.eventId, this.globalY);
  final String eventId;
  final double globalY;

  /// Select the outer visible row on the side a window shift would discard.
  /// Include partial rows: a tall bubble may have its top outside the viewport.
  static String? visibleBoundaryEventId(Map<String, GlobalKey> keys,
      GlobalKey viewportKey, Iterable<String> newestFirst,
      {required bool earlier}) {
    final viewport = viewportKey.currentContext?.findRenderObject();
    if (viewport is! RenderBox || !viewport.hasSize) return null;
    final bounds = viewport.localToGlobal(Offset.zero) & viewport.size;
    String? oldestVisible;
    for (final id in newestFirst) {
      final box = keys[id]?.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      if (!(box.localToGlobal(Offset.zero) & box.size).overlaps(bounds)) {
        continue;
      }
      if (earlier) return id;
      oldestVisible = id;
    }
    return oldestVisible;
  }

  static TimelineScrollAnchor? capture(
      Map<String, GlobalKey> keys, GlobalKey viewportKey) {
    final viewport = viewportKey.currentContext?.findRenderObject();
    if (viewport is! RenderBox || !viewport.hasSize) return null;
    final bounds = viewport.localToGlobal(Offset.zero) & viewport.size;
    TimelineScrollAnchor? intersecting;
    for (final entry in keys.entries) {
      final box = entry.value.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      final rect = box.localToGlobal(Offset.zero) & box.size;
      if (rect.overlaps(bounds)) {
        intersecting ??= TimelineScrollAnchor(entry.key, rect.top);
      }
      if (rect.top >= bounds.top && rect.top < bounds.bottom) {
        return TimelineScrollAnchor(entry.key, rect.top);
      }
    }
    return intersecting;
  }

  Future<void> restore(
      {required ScrollController controller,
      required Map<String, GlobalKey> keys,
      required List<String> eventIds,
      required bool Function() isMounted,
      bool Function()? canRestore}) async {
    bool active() => isMounted() && (canRestore?.call() ?? true);
    await WidgetsBinding.instance.endOfFrame;
    if (!active() || !controller.hasClients) return;
    var box = keys[eventId]?.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) {
      await revealLazyMessage(
          controller: controller,
          eventIds: eventIds,
          messageKeys: keys,
          eventId: eventId,
          isMounted: isMounted,
          canContinue: canRestore);
    }
    for (var attempt = 0; attempt < 3; attempt++) {
      if (!active() || !controller.hasClients) return;
      box = keys[eventId]?.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) return;
      final delta = globalY - box.localToGlobal(Offset.zero).dy;
      if (delta.abs() < .5) return;
      final position = controller.position;
      // Reversed timelines move rows downward as pixels increase.
      controller.jumpTo((position.pixels + delta)
          .clamp(position.minScrollExtent, position.maxScrollExtent));
      await WidgetsBinding.instance.endOfFrame;
    }
  }
}
