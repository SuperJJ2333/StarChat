import 'dart:async';
import 'bounded_history_search.dart';
import 'chat_search_query_controller.dart';
import 'local_room_history_snapshot.dart';
import 'local_search_id_snapshot.dart';

/// Bounded device-local scan. SQLCipher pages never enter the rendered timeline
/// and never trigger SDK remote pagination. Each source retains one 512-row
/// page and one matching head; a k-way merge retains result ordering across
/// historical direct rooms without collecting all matching plaintext.
final class LocalRoomHistorySearch {
  LocalRoomHistorySearch(
      {required this.roomIds,
      required this.readPage,
      this.openIds,
      this.readByIds,
      this.visibleEventIds,
      this.recentFragmentRows,
      this.onResult,
      required this.project,
      this.sourceRevision,
      LocalRoomHistorySnapshot? snapshot,
      this.pageSize = 512})
      : assert((openIds == null) == (readByIds == null)),
        snapshot = snapshot ??
            LocalRoomHistorySnapshot(
                roomIds: roomIds,
                readPage: readPage,
                sourceRevision: sourceRevision,
                pageSize: pageSize);
  final LocalRoomHistorySnapshot snapshot;
  final List<String> Function() roomIds;
  final Future<List<ChatSearchMessage>> Function(
      String roomId, int offset, int limit) readPage;
  final Future<LocalSearchIdSnapshot> Function(String roomId)? openIds;
  final Future<List<ChatSearchMessage>> Function(
      String roomId, List<String> eventIds)? readByIds;

  /// IDs already in the room's bounded window. Only current database rows
  /// from permitted sources may become results before the full index opens.
  final Map<String, List<String>> Function()? visibleEventIds;
  final Stream<LocalHistoryPage<ChatSearchMessage>> Function(
      String roomId, int limit, bool Function() isCurrent)? recentFragmentRows;
  final void Function(String sourceRoomId, ChatSearchMessage row)? onResult;
  final ChatSearchMessage? Function(String roomId, ChatSearchMessage message)
      project;
  final int pageSize;
  final int Function()? sourceRevision;
  int? _sourceRevision;
  int _generation = 0, _page = 0;
  (String?, String?, ChatSearchMediaCategory?)? _query;
  _LocalFragmentProbe? _fragmentProbe;
  final _sources = <String, _LocalSourceCursor>{};
  final _seen = <String>{};
  bool _coverageIncomplete = false;
  Completer<void>? _cancelOpening;

  void cancel() {
    _generation++;
    _query = null;
    _fragmentProbe?.stop();
    _fragmentProbe = null;
    _cancelOpening?.complete();
    _cancelOpening = null;
    _page = 0;
    for (final source in _sources.values) {
      source.ids?.dispose();
    }
    _sources.clear();
    _seen.clear();
    _coverageIncomplete = false;
  }

  Future<ChatSearchSlice> search(ChatSearchFilters filters,
      {ChatSearchCursor? cursor, int limit = 50}) async {
    if (limit <= 0) return const ChatSearchSlice(items: [], nextCursor: null);
    final query =
        (filters.keyword, filters.senderUserId, filters.mediaCategory);
    if (cursor == null) {
      cancel();
      _query = query;
      for (final roomId in roomIds().toSet()) {
        _sources[roomId] = _LocalSourceCursor();
      }
      _sourceRevision = sourceRevision?.call();
    } else if (_query != query ||
        cursor.eventId != 'local:$_generation' ||
        cursor.order != _page) {
      throw const HistorySearchCancelled();
    }
    final snapshotGeneration = snapshot.generation;
    if (cursor != null &&
        sourceRevision != null &&
        _sourceRevision != sourceRevision!()) {
      _fragmentProbe?.stop();
      for (final source in _sources.values) {
        source.ids?.dispose();
      }
      _sources.clear();
      for (final roomId in roomIds().toSet()) {
        _sources[roomId] = _LocalSourceCursor();
      }
      _sourceRevision = sourceRevision!();
    }
    final generation = _generation;
    final revision = _sourceRevision;
    final beforeSources = {
      for (final entry in _sources.entries) entry.key: entry.value.copy()
    };
    final beforeCoverage = _coverageIncomplete;
    final checkpoints = <LocalSearchIdSnapshot>{};
    final added = <String>[], evicted = <String>[];
    bool current() =>
        generation == _generation &&
        snapshotGeneration == snapshot.generation &&
        (sourceRevision == null || revision == sourceRevision!());
    void check() {
      if (!current()) throw const HistorySearchCancelled();
    }

    var visited = 0;
    var rawVisited = 0;
    var scannedPages = 0;
    final found = <ChatSearchMessage>[];
    var fragmentHit = false;
    final sliceClock = Stopwatch()..start();
    bool sliceFull() =>
        visited >= 1024 ||
        rawVisited >= 1024 ||
        ((visited > 0 || rawVisited > 0) &&
            sliceClock.elapsed >= const Duration(milliseconds: 100));

    var fragmentPages = 0, fragmentRows = 0;
    Future<(String, List<ChatSearchMessage>)?> peekFragments(
        _LocalFragmentProbe probe) async {
      bool active() => probe.active;
      var remaining = 384;
      for (final roomId in _sources.keys.toList(growable: false)) {
        if (!active() || remaining == 0) break;
        try {
          await for (final page
              in recentFragmentRows!(roomId, remaining, active)) {
            if (!active()) return null;
            check();
            final count = page.rawCount.clamp(0, remaining);
            remaining -= count;
            probe.pages++;
            probe.rows += count;
            final matches = <ChatSearchMessage>[];
            for (final row in page.take(count)) {
              if (_seen.contains(row.eventId) || !filters.matches(row)) {
                continue;
              }
              final visible = project(roomId, row);
              if (visible != null &&
                  (identical(row, visible) || filters.matches(visible))) {
                matches.add(visible);
              }
            }
            if (matches.isNotEmpty) {
              return (roomId, matches..sort(compareLocalHistoryResults));
            }
            if (remaining == 0) break;
          }
        } catch (_) {
          // A failed raw read has unknown cost. End this bounded probe and
          // leave coverage, errors and continuation to the full reader.
          probe.stop();
          return null;
        }
      }
      probe.stop();
      return null;
    }

    Future<void> openSource(String roomId, _LocalSourceCursor state) async {
      // The initiating query and its continuation can run in different
      // Dart error zones. Only share completion; rethrow in the active reader.
      bool ownsSource() =>
          generation == _generation && identical(_sources[roomId], state);
      late final LocalSearchIdSnapshot ids;
      try {
        ids = await openIds!(roomId);
      } catch (error, stack) {
        if (ownsSource()) state.openFailure = (error: error, stack: stack);
        return;
      }
      if (ownsSource()) {
        state.ids = ids;
      } else {
        ids.dispose();
      }
    }

    Future<void> prepareHead(String roomId, _LocalSourceCursor state) async {
      check();
      while (state.head == null && !state.done) {
        if (sliceFull()) return;
        if (state.index >= state.buffer.length) {
          if (state.lastPage) {
            state.done = true;
            state.buffer = const [];
            break;
          }
          // A verified hit can be shown without waiting for another disk page.
          // Continue through the current page for dense results, then resume
          // the frozen scan on the next UI request.
          if (found.isNotEmpty) return;
          List<ChatSearchMessage> page;
          if (openIds == null) {
            page = await snapshot.page(roomId, state.offset, pageSize);
          } else {
            var ids = state.ids;
            if (ids == null) {
              final opening = state.opening ??= openSource(roomId, state);
              final canceled = _cancelOpening ??= Completer<void>();
              // Reading the painted IDs may have used the first time slice.
              // Share one bounded probe until the query has its local indexes.
              final probe = recentFragmentRows == null
                  ? null
                  : _fragmentProbe ??= _LocalFragmentProbe(current);
              if (probe != null && probe.active) {
                final matches =
                    await Future.any<(String, List<ChatSearchMessage>)?>([
                  opening.then((_) => null),
                  probe.result ??= peekFragments(probe),
                  canceled.future.then((_) => null),
                ]);
                check();
                if (matches != null) {
                  fragmentPages = probe.pages;
                  fragmentRows = probe.rows;
                  probe.stop();
                  for (final row in matches.$2) {
                    if (!_seen.add(row.eventId)) continue;
                    added.add(row.eventId);
                    found.add(row);
                    onResult?.call(matches.$1, row);
                    if (found.length == limit) break;
                  }
                  if (found.isNotEmpty) {
                    fragmentHit = true;
                    return;
                  }
                }
              }
              await Future.any([opening, canceled.future]);
              check();
              final failure = state.openFailure;
              if (failure != null) {
                Error.throwWithStackTrace(failure.error, failure.stack);
              }
              ids = state.ids;
              if (ids == null) throw const HistorySearchCancelled();
            }
            final pageIds = await ids.page(state.offset, pageSize);
            check();
            // Search already owns one active page per source. Do not also fill
            // the shared 64 MiB calendar/history projection cache while
            // scanning many old or nonmatching messages.
            page = completeLocalHistoryPage(
                pageIds, await readByIds!(roomId, pageIds));
          }
          check();
          scannedPages++;
          if (page is LocalHistoryPage<ChatSearchMessage>) {
            if (page.hasMore && page.nextOffset <= state.offset) {
              throw StateError('History cursor did not advance');
            }
            state.offset = page.nextOffset;
            state.lastPage = !page.hasMore;
            rawVisited += page.rawCount;
          } else {
            state.offset += page.length;
            state.lastPage = page.length < pageSize;
          }
          state.buffer = page;
          state.index = 0;
          if (page.isEmpty) {
            if (state.lastPage) {
              state.done = true;
              break;
            }
            await Future<void>.delayed(Duration.zero);
            check();
            continue;
          }
        }
        final raw = state.buffer[state.index++];
        _coverageIncomplete = _coverageIncomplete || raw.isUndecrypted;
        if (!_seen.contains(raw.eventId) && filters.matches(raw)) {
          // Rows are already projected from the device database. Only matches
          // need room-level hidden/recall checks before becoming visible.
          final item = project(roomId, raw);
          if (item != null && (identical(item, raw) || filters.matches(item))) {
            state.head = item;
          }
        }
        visited++;
        if (visited % 64 == 0) {
          await Future<void>.delayed(Duration.zero);
          check();
        }
      }
    }

    try {
      if (cursor == null && visibleEventIds != null && readByIds != null) {
        final candidates = <(String, ChatSearchMessage)>[];
        var remaining = 40;
        for (final entry in visibleEventIds!().entries) {
          if (remaining == 0) break;
          if (!_sources.containsKey(entry.key) || entry.value.isEmpty) continue;
          final ids = entry.value.take(remaining).toSet();
          remaining -= ids.length;
          final rows = await readByIds!(entry.key, ids.toList());
          check();
          scannedPages++;
          rawVisited += ids.length;
          for (final row in rows) {
            if (ids.contains(row.eventId) && filters.matches(row)) {
              final visible = project(entry.key, row);
              if (visible != null) candidates.add((entry.key, visible));
            }
          }
        }
        candidates.sort((a, b) => compareLocalHistoryResults(a.$2, b.$2));
        check();
        for (final (source, row) in candidates) {
          if (!_seen.add(row.eventId)) continue;
          added.add(row.eventId);
          found.add(row);
          onResult?.call(source, row);
          if (found.length == limit) break;
        }
        if (found.isNotEmpty) {
          return ChatSearchSlice(
              items: found,
              isWindowPreview: true,
              scannedPages: scannedPages,
              scannedRows: rawVisited,
              nextCursor: ChatSearchCursor(
                  order: ++_page, eventId: 'local:$_generation'));
        }
      }
      for (final source in beforeSources.values) {
        final ids = source.ids;
        if (ids is LocalSearchIdSnapshotCheckpoint) {
          final saved =
              await (ids as LocalSearchIdSnapshotCheckpoint).checkpoint();
          source.ids = saved;
          checkpoints.add(saved);
          check();
        }
      }
      while (found.length < limit) {
        for (final entry in _sources.entries.toList(growable: false)) {
          await prepareHead(entry.key, entry.value);
          if (fragmentHit) {
            return ChatSearchSlice(
                items: found,
                isWindowPreview: true,
                scannedPages: scannedPages + fragmentPages,
                scannedRows: rawVisited + fragmentRows,
                nextCursor: ChatSearchCursor(
                    order: ++_page, eventId: 'local:$_generation'));
          }
        }
        check();
        // A source without a matching head may still contain a newer hit.
        // Defer the merge until every source has a head or is exhausted.
        if (_sources.values.any((s) => !s.done && s.head == null)) {
          if (found.isNotEmpty || sliceFull()) break;
          continue;
        }
        _LocalSourceCursor? best;
        String? bestRoomId;
        for (final entry in _sources.entries) {
          final source = entry.value;
          if (source.head == null) continue;
          if (best == null ||
              compareLocalHistoryResults(source.head!, best.head!) < 0) {
            best = source;
            bestRoomId = entry.key;
          }
        }
        if (best == null) break;
        final item = best.head!;
        best.head = null;
        if (_seen.add(item.eventId)) {
          found.add(item);
          added.add(item.eventId);
          onResult?.call(bestRoomId!, item);
        }
        while (_seen.length > 60000) {
          final id = _seen.first;
          evicted.add(id);
          _seen.remove(id);
        }
      }
      check();
      _page++;
      return ChatSearchSlice(
          items: found,
          coverageIncomplete: _coverageIncomplete,
          scannedPages: scannedPages,
          scannedRows: rawVisited > visited ? rawVisited : visited,
          nextCursor: _sources.values.every((s) => s.done && s.head == null)
              ? null
              : ChatSearchCursor(order: _page, eventId: 'local:$_generation'));
    } catch (_) {
      if (generation == _generation) {
        for (final entry in _sources.entries) {
          final old = beforeSources[entry.key]?.ids;
          if (!identical(entry.value.ids, old)) entry.value.ids?.dispose();
        }
        _sources
          ..clear()
          ..addAll(beforeSources);
        for (final source in beforeSources.values) {
          checkpoints.remove(source.ids);
        }
        _coverageIncomplete = beforeCoverage;
        _seen.removeAll(added);
        _seen.addAll(evicted);
        if (sourceRevision != null && revision != sourceRevision!()) {
          _fragmentProbe?.stop();
          // Release stale copied plaintext immediately. The same continuation
          // cursor can retry the latest source, skipping already published IDs.
          for (final source in _sources.values) {
            source.ids?.dispose();
          }
          _sources.clear();
          for (final roomId in roomIds().toSet()) {
            _sources[roomId] = _LocalSourceCursor();
          }
          _sourceRevision = sourceRevision!();
        }
      }
      rethrow;
    } finally {
      if (generation == _generation &&
          _sources.values
              .every((source) => source.done || source.ids != null)) {
        _fragmentProbe?.stop();
      }
      for (final saved in checkpoints) {
        saved.dispose();
      }
    }
  }
}

final class _LocalFragmentProbe {
  _LocalFragmentProbe(this._current);
  bool Function()? _current;
  bool get active => _current?.call() ?? false;
  Future<(String, List<ChatSearchMessage>)?>? result;
  int pages = 0, rows = 0;

  void stop() {
    _current = null;
    result = null;
  }
}

final class _LocalSourceCursor {
  int offset = 0, index = 0;
  bool lastPage = false, done = false;
  List<ChatSearchMessage> buffer = const [];
  ChatSearchMessage? head;
  LocalSearchIdSnapshot? ids;
  Future<void>? opening;
  ({Object error, StackTrace stack})? openFailure;
  _LocalSourceCursor copy() => _LocalSourceCursor()
    ..offset = offset
    ..index = index
    ..lastPage = lastPage
    ..done = done
    ..buffer = buffer
    ..head = head
    ..ids = ids;
}
