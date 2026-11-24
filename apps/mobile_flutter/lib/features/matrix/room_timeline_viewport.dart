import 'room_timeline_controller.dart';

/// The source holds authoritative SDK references, not a second message store.
/// Only [snapshot] retains presentation models; explicit queries are transient.
final class RoomTimelineViewport<T> {
  RoomTimelineViewport(
      {required this.idOf,
      required this.project,
      this.initialCount = 40,
      this.maximumCount = 200})
      : _count = initialCount;
  final String Function(T) idOf;
  final RoomMessageViewModel Function(T) project;
  final int initialCount;
  final int maximumCount;
  List<T> _source = const [];
  final _indices = <String, int>{};
  List<RoomMessageViewModel> _models = const [];
  int _start = 0;
  int _count;
  List<int> _sectionStarts = const [];
  int _earliest = 0, _end = 0;
  String? _locatedId;
  bool _latest = true;
  String? _startId;
  int get total => _source.length;
  int get _latestStart => (_end - _count).clamp(_earliest, _end);
  bool get hasEarlier => _start > _earliest;
  bool get hasLater => _start + _count < _end;
  int get retainedModels => _models.length;
  bool get followsLatest => _latest;
  T? get firstInSection => _earliest < _end ? _source[_earliest] : null;
  T? get firstInNewerSection => _end < total ? _source[_end] : null;

  /// Each ascending section start marks an unfinished source page. Stored rows
  /// stay queryable, but a displayed window stays inside one connected section.
  void update(List<T> source, {List<int> sectionStarts = const []}) {
    var firstChanged = 0;
    var sourceChanged = source.length != _source.length;
    final common =
        source.length < _source.length ? source.length : _source.length;
    while (firstChanged < common) {
      if (!identical(source[firstChanged], _source[firstChanged])) {
        sourceChanged = true;
        if (idOf(source[firstChanged]) != idOf(_source[firstChanged])) break;
      }
      firstChanged++;
    }
    // Content replacement preserves its O(1) index. Structural changes update
    // only the changed suffix; append never clears the entire history index.
    if (firstChanged < _source.length || source.length != _source.length) {
      for (var i = firstChanged; i < _source.length; i++) {
        _indices.remove(idOf(_source[i]));
      }
      for (var i = firstChanged; i < source.length; i++) {
        _indices[idOf(source[i])] = i;
      }
    }
    if (sourceChanged) _source = List.unmodifiable(source);
    _sectionStarts = sectionStarts;
    _selectSection();
    if (_latest) {
      _start = _latestStart;
    } else {
      _start = (_indices[_startId] ?? _start.clamp(_earliest, _latestStart))
          .clamp(_earliest, _end);
    }
    _remember();
  }

  void _selectSection() {
    final target = _indices[_locatedId] ?? total;
    _earliest = 0;
    _end = total;
    for (final boundary in _sectionStarts) {
      if (boundary > target) {
        _end = boundary;
        break;
      }
      _earliest = boundary;
    }
  }

  void _remember() {
    _startId = _start < total ? idOf(_source[_start]) : null;
  }

  void pin() {
    _latest = false;
    _remember();
  }

  void latest() {
    _latest = true;
    _locatedId = null;
    _selectSection();
    _start = _latestStart;
    _remember();
  }

  bool anchor(String id) {
    final index = _indices[id];
    if (index == null) return false;
    _locatedId = id;
    _selectSection();
    _latest = false;
    _count = maximumCount;
    _start = (index - maximumCount ~/ 2).clamp(_earliest, _latestStart);
    _remember();
    return true;
  }

  /// Keep the exact bounded page when a single room becomes a merged conversation.
  void retainWindow(List<RoomMessageViewModel> rows) {
    final start = rows.map((row) => _indices[row.id]).nonNulls.firstOrNull;
    if (start == null) return;
    _count = rows.length.clamp(initialCount, maximumCount);
    _start = start;
    _latest = false;
    if (start < _earliest || start >= _end) {
      _locatedId = idOf(_source[start]);
      _selectSection();
    }
    _remember();
  }

  void earlier({String? retainEventId}) {
    final previousStart = _start;
    final end = (_start + _count).clamp(_earliest, _end);
    _count = maximumCount;
    _start = (_start - maximumCount ~/ 2).clamp(_earliest, _end);
    if (end - _start < maximumCount) {
      _start = (end - maximumCount).clamp(_earliest, _end);
    }
    // Pixel proximity to an edge does not imply a fixed number of rows.
    // Keep the newest visible row even when a tall bubble spans the overlap.
    final retained = _indices[retainEventId];
    if (retained != null &&
        retained >= previousStart &&
        retained < end &&
        retained >= _start + _count) {
      _start = retained - _count + 1;
    }
    _latest = false;
    _remember();
  }

  void later({String? retainEventId}) {
    final previousStart = _start;
    final previousEnd = (_start + _count).clamp(_earliest, _end);
    _count = maximumCount;
    _start = (_start + maximumCount ~/ 2).clamp(_earliest, _latestStart);
    final retained = _indices[retainEventId];
    if (retained != null &&
        retained >= previousStart &&
        retained < previousEnd &&
        retained < _start) {
      _start = retained;
    }
    _latest = _end == total && _start + _count >= total;
    if (_latest) {
      _locatedId = null;
      _selectSection();
      _start = _latestStart;
    }
    _remember();
  }

  RoomMessageViewModel? find(String id) {
    final index = _indices[id];
    return index == null ? null : project(_source[index]);
  }

  DateTime? previousTimestamp(String id) {
    final index = _indices[id];
    return index == null || index == 0
        ? null
        : project(_source[index - 1]).timestamp;
  }

  RoomMessageViewModel? get newest =>
      _source.isEmpty ? null : project(_source.last);
  Iterable<RoomMessageViewModel> get all sync* {
    for (final entry in _source) {
      yield project(entry);
    }
  }

  /// Capture references, not projections; each consumer controls its work budget.
  Iterable<RoomMessageViewModel> get newestFirst => historyNewestFirst();

  Iterable<RoomMessageViewModel> historyNewestFirst({String? beforeEventId}) {
    final source = _source;
    final before = beforeEventId == null ? null : _indices[beforeEventId];
    return _projectReverse(source, (before ?? source.length) - 1);
  }

  Iterable<RoomMessageViewModel> _projectReverse(
      List<T> source, int start) sync* {
    for (var index = start; index >= 0; index--) {
      yield project(source[index]);
    }
  }

  List<RoomMessageViewModel> snapshot() {
    final next = <RoomMessageViewModel>[];
    final old = {for (final message in _models) message.id: message};
    for (var i = _start; i < (_start + _count).clamp(_earliest, _end); i++) {
      final model = project(_source[i]);
      final before = old[model.id];
      next.add(
          before != null && before.samePresentation(model) ? before : model);
    }
    if (next.length == _models.length) {
      var same = true;
      for (var i = 0; i < next.length; i++) {
        if (!identical(next[i], _models[i])) {
          same = false;
          break;
        }
      }
      if (same) return _models;
    }
    return _models = List.unmodifiable(next);
  }
}
