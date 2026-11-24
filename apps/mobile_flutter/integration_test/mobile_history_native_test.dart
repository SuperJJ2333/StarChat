import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:integration_test/integration_test.dart';
import 'package:liuhetong_mobile/core/business_api_client.dart';
import 'package:liuhetong_mobile/core/maintenance_activity.dart';
import 'package:liuhetong_mobile/core/outbox/media_outbox_store.dart';
import 'package:liuhetong_mobile/core/session_store.dart';
import 'package:liuhetong_mobile/features/matrix/cooperative_matrix_database.dart';
import 'package:liuhetong_mobile/features/matrix/matrix_e2ee_client.dart';
import 'package:liuhetong_mobile/features/matrix/matrix_room_timeline_adapter.dart';
import 'package:liuhetong_mobile/features/matrix/room_page.dart';
import 'package:liuhetong_mobile/features/matrix/room_timeline_controller.dart';
import 'package:liuhetong_mobile/features/matrix/timeline_scroll_anchor.dart';
import 'package:liuhetong_mobile/features/matrix/timeline_migration_reader.dart';
import 'package:matrix/matrix.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

// Synthetic identity/HTTP only. The database, cipher, SDK Room/Timeline, room
// leases, presentation controller and anchored list are production code.
class _Client extends Client {
  _Client(this.store)
      : super('native-history', httpClient: MockClient((request) async {
          throw StateError('Native local history attempted network access');
        })) {
    homeserver = Uri.parse('https://native-history.invalid');
    backgroundSync = false;
  }
  final MatrixSdkDatabase store;
  final localRooms = <Room>[];
  @override
  DatabaseApi get database => store;
  @override
  List<Room> get rooms => localRooms;
  @override
  String get userID => '@synthetic:native-history.invalid';
  @override
  String get deviceID => 'SYNTHETIC';
  @override
  bool isLogged() => true;
}

class _Database extends CooperativeMatrixDatabase {
  _Database(Database sql, DatabaseFactory factory,
      {super.timelineLegacyPageReader,
      super.timelineMigrationReader,
      super.timelineMaintenanceLease,
      TimelineSearchMigrationReader? reader})
      : super('native-history',
            database: sql,
            sqfliteFactory: factory,
            timelineSearchMigrationReader: reader);
  Completer<void>? holdRead;
  Completer<void>? readEntered;
  final optionalEntered = Completer<void>();
  final optionalRelease = Completer<void>();
  int initialReadLimit = -1;
  Completer<void>? searchIndexGate;
  bool delayVisibleWindow = false;
  int delayedWindowReads = 0;
  final searchIndexOpenMs = <int>[];
  final searchBodyReadMs = <int>[];

  @override
  Future<MatrixSearchEventIds> openSearchEventIds(Room room,
      {int maxBytes = 32 * 1024 * 1024,
      MatrixSearchSnapshotBudget? budget}) async {
    await searchIndexGate?.future;
    final watch = Stopwatch()..start();
    try {
      return await super
          .openSearchEventIds(room, maxBytes: maxBytes, budget: budget);
    } finally {
      searchIndexOpenMs.add(watch.elapsedMilliseconds);
    }
  }

  @override
  Future<List<Event?>> getSearchEventsByIds(
      Room room, List<String> eventIds) async {
    final watch = Stopwatch()..start();
    try {
      if (delayVisibleWindow &&
          eventIds.length == 40 &&
          eventIds.contains('native-0')) {
        delayedWindowReads++;
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
      return await super.getSearchEventsByIds(room, eventIds);
    } finally {
      searchBodyReadMs.add(watch.elapsedMilliseconds);
    }
  }

  @override
  Future<List<Event>> getEventList(Room room,
      {int start = 0, bool onlySending = false, int? limit}) async {
    initialReadLimit = limit ?? -1;
    final held = holdRead;
    if (held != null) {
      if (!readEntered!.isCompleted) readEntered!.complete();
      await held.future;
    }
    return super.getEventList(room,
        start: start, onlySending: onlySending, limit: limit);
  }

  @override
  Future<Map<String, int>> getTimelineEventPositions(
      Room room, Iterable<String> ids) async {
    if (!optionalEntered.isCompleted) optionalEntered.complete();
    await optionalRelease.future;
    return super.getTimelineEventPositions(room, ids);
  }

  void releaseAll() {
    final search = searchIndexGate;
    if (search != null && !search.isCompleted) search.complete();
    if (!optionalRelease.isCompleted) optionalRelease.complete();
    if (holdRead != null && !holdRead!.isCompleted) holdRead!.complete();
  }
}

class _Fixture {
  _Fixture({required this.nativeSearchReader, required this.nativeTimeline});
  final bool nativeSearchReader;
  final bool nativeTimeline;
  bool recordingSelection = false;
  final selectionReads = <Map<String, Object>>[];
  Directory? _root;
  Database? _sql;
  _Database? _database;
  _Client? _client;
  MatrixSdkE2eeClient? _matrix;
  Directory get root => _root!;
  _Database get database => _database!;
  _Client get client => _client!;
  MatrixSdkE2eeClient get matrix => _matrix!;
  late Room room;
  final leases = <MatrixRoomLease>[];
  final controllers = <RoomTimelineController>[];
  final operations = <Future<void>>[];
  bool _closed = false;
  bool _databaseOpened = false;
  bool _opened = false;

  Future<void> open() async {
    expect(Platform.isAndroid, isTrue);
    final parent = await PendingMediaDirectory.directory();
    _root = await parent.createTemp('native-history-');
    expect(p.isWithin(parent.absolute.path, root.absolute.path), isTrue);
    final factory =
        createDatabaseFactoryFfi(ffiInit: SQfLiteEncryptionHelper.ffiInit);
    const cipher = 'synthetic-native-history-key';
    final encryption = SQfLiteEncryptionHelper(
        factory: factory,
        path: p.join(root.path, 'history.db'),
        cipher: cipher);
    final sql = await factory.openDatabase(encryption.path,
        options: OpenDatabaseOptions(
            singleInstance: false, onConfigure: encryption.applyPragmaKey));
    _sql = sql;
    expect(await sql.rawQuery('PRAGMA cipher_version'), isNotEmpty);
    const userId = '@synthetic:native-history.invalid';
    const deviceId = 'SYNTHETIC';
    _database = _Database(sql, factory,
        timelineMigrationReader: nativeTimeline
            ? (fragment) => readEncryptedTimelineIds(
                path: encryption.path,
                cipher: cipher,
                fragment: fragment,
                userId: userId,
                deviceId: deviceId)
            : null,
        timelineMaintenanceLease: nativeTimeline
            ? (cancellation) async => (await MaintenanceActivity.instance
                    .acquireHeavy(cancellation: cancellation))
                ?.release
            : null,
        timelineLegacyPageReader: nativeTimeline
            ? (fragment, identity,
                {int start = 0,
                int limit = 256,
                List<String>? findEventIds,
                bool reverse = false,
                bool Function()? isCancelled}) async {
                final watch =
                    recordingSelection ? (Stopwatch()..start()) : null;
                try {
                  return await readEncryptedTimelinePage(
                      path: encryption.path,
                      cipher: cipher,
                      fragment: fragment,
                      sourceIdentity: identity,
                      start: start,
                      limit: limit,
                      findEventIds: findEventIds,
                      reverse: reverse,
                      isCancelled: isCancelled,
                      userId: userId,
                      deviceId: deviceId);
                } finally {
                  if (watch != null) {
                    selectionReads.add({
                      'seek_ids': findEventIds?.length ?? 0,
                      'page_limit': limit,
                      'reverse': reverse,
                      'elapsed_ms': watch.elapsedMilliseconds,
                    });
                  }
                }
              }
            : null,
        reader: nativeSearchReader
            ? (room, after) => readEncryptedRetainedSearch(
                path: encryption.path,
                cipher: cipher,
                roomId: room,
                afterEventId: after,
                userId: userId,
                deviceId: deviceId)
            : null);
    await database.open();
    _databaseOpened = true;
    _client = _Client(database);
    room = Room(
        id: '!history:native-history.invalid',
        client: client,
        membership: Membership.join);
    client.localRooms.add(room);
    final batch = sql.batch();
    if (nativeSearchReader) {
      batch.insert('box_client', {'k': 'user_id', 'v': client.userID});
      batch.insert('box_client', {'k': 'device_id', 'v': client.deviceID});
    }
    batch.insert('box_timeline_fragments', {
      'k': '${room.id}|',
      'v': jsonEncode(List.generate(360, (i) => 'native-$i')),
    });
    for (var i = 0; i < 360; i++) {
      batch.insert('box_events', {
        'k': '${room.id}|native-$i',
        'v': jsonEncode({
          'event_id': 'native-$i',
          'type': EventTypes.Message,
          'sender': '@peer:native-history.invalid',
          'origin_server_ts': DateTime.utc(2026, 10, 16)
              .subtract(Duration(minutes: i))
              .millisecondsSinceEpoch,
          'content': {'msgtype': 'm.text', 'body': 'Native cached row $i'},
        }),
      });
    }
    await batch.commit(noResult: true);
    _matrix = MatrixSdkE2eeClient(client,
        homeserver: Uri.parse('https://native-history.invalid'),
        suspendClient: (_) async {},
        readContinuityMetadata: (_) async => MatrixClientContinuityMetadata(
            isLoggedIn: true,
            userId: client.userID,
            deviceId: client.deviceID,
            ed25519Fingerprint: 'synthetic',
            databaseGeneration: root.path));
    _opened = true;
  }

  Future<MatrixRoomLease> lease() async {
    final result = await matrix.openRoomLease(room.id);
    leases.add(result);
    return result;
  }

  Future<RoomTimelineController> timeline(MatrixRoomLease lease) async {
    RoomTimelineController? controller;
    final capability = await lease.openRoomTimeline(
        onUpdate: () => controller?.scheduleRefresh());
    controller = RoomTimelineController(MatrixRoomTimelineAdapter(capability),
        windowed: true);
    controllers.add(controller);
    return controller;
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _database?.releaseAll();
    // Every intentionally held operation has an observer before its release.
    await Future.wait(operations);
    for (final controller in controllers) {
      controller.dispose();
    }
    for (final lease in leases) {
      await lease.cancel();
    }
    await _matrix?.suspend();
    await _client?.dispose(closeDatabase: false);
    if (_databaseOpened) {
      await _database!.close();
    } else {
      await _sql?.close();
    }
    if (_root == null) return;
    try {
      if (_opened) {
        final header = await File(p.join(root.path, 'history.db'))
            .openRead(0, 16)
            .fold<List<int>>([], (bytes, chunk) => bytes..addAll(chunk));
        expect(header, isNot(utf8.encode('SQLite format 3\u0000')));
      }
    } finally {
      final parent = await PendingMediaDirectory.directory();
      expect(
          p.isWithin(await parent.resolveSymbolicLinks(),
              await root.resolveSymbolicLinks()),
          isTrue);
      await root.delete(recursive: true);
    }
  }
}

class _View extends StatelessWidget {
  const _View(this.timeline, this.scroll, this.keys, this.viewport);
  final RoomTimelineController timeline;
  final ScrollController scroll;
  final Map<String, GlobalKey> keys;
  final GlobalKey viewport;
  @override
  Widget build(BuildContext context) => CupertinoApp(
      home: CupertinoPageScaffold(
          child: SafeArea(
              child: AnimatedBuilder(
                  animation: timeline,
                  builder: (_, __) {
                    final rows = timeline.messages.reversed.toList();
                    return SizedBox(
                        key: viewport,
                        child: AnchoredTimelineList(
                            controller: scroll,
                            followLatest: false,
                            eventIds: rows.map((row) => row.stableId).toList(),
                            messageKeys: keys,
                            itemBuilder: (_, index) {
                              final row = rows[index];
                              return SizedBox(
                                  key: keys.putIfAbsent(
                                      row.stableId, GlobalKey.new),
                                  height: 56,
                                  child: Text(row.text));
                            }));
                  }))));
}

Future<void> _until(
    WidgetTester tester, bool Function() condition, String milestone,
    {String Function()? observed}) async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      final state = observed?.call();
      fail('Native history milestone not reached: $milestone'
          '${state == null ? '' : ' ($state)'}');
    }
    await tester.pump(const Duration(milliseconds: 16));
  }
}

Future<void> _typeSearchQuery(
    WidgetTester tester, Finder field, String query) async {
  await tester.showKeyboard(field);
  final editable = tester.state<EditableTextState>(
      find.descendant(of: field, matching: find.byType(EditableText)).first);
  // Integration tests leave the native keyboard connected. Deliver the same
  // edit as the platform TextInputClient in debug and AOT profile binaries.
  editable.updateEditingValue(TextEditingValue(
      text: query, selection: TextSelection.collapsed(offset: query.length)));
  await tester.pump();
  expect(editable.widget.controller.text, query);
}

void _nativeHistoryTest(String description,
    Future<void> Function(WidgetTester tester, _Fixture fixture) exercise,
    {bool nativeSearchReader = false, bool nativeTimeline = false}) {
  testWidgets(description, (tester) async {
    final fixture = _Fixture(
        nativeSearchReader: nativeSearchReader, nativeTimeline: nativeTimeline);
    try {
      await fixture.open();
      await exercise(tester, fixture);
    } finally {
      // Close in the test's error zone, where the SDK created its SQL workers.
      await tester.pumpWidget(const SizedBox());
      await fixture.close();
    }
  });
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  for (final reader in ['worker_cold', 'fallback', 'worker_held']) {
    final cold = reader == 'worker_cold';
    _nativeHistoryTest(
        'room search paints local hits and finds older history with the $reader reader',
        (tester, fixture) async {
      fixture.database.optionalRelease.complete();
      final gate = fixture.database.searchIndexGate = Completer<void>();
      if (cold) gate.complete();
      final lease = await fixture.lease();
      try {
        await tester.pumpWidget(CupertinoApp(
            home: RoomPage(
                api: BusinessApiClient(
                    baseUri: Uri.parse('https://business.invalid'),
                    sessionStore: SecureSessionStore(),
                    client: MockClient((request) async {
                      if (request.url.path.endsWith('/profile/me')) {
                        return http.Response(
                            jsonEncode({
                              'username': 'synthetic',
                              'nickname': 'Synthetic',
                              'masked_email': '',
                              'avatar_fallback_seed': 'synthetic',
                            }),
                            200);
                      }
                      if (request.url.path.endsWith('/friends')) {
                        return http.Response('{"items":[]}', 200);
                      }
                      return http.Response('{}', 404);
                    })),
                roomName: 'Native test room',
                roomLease: lease,
                onCreateGroup: () {})));
        await _until(
            tester,
            () => find.text('Native cached row 0').evaluate().isNotEmpty,
            'room paints its local encrypted history');
        await tester.tap(find.byKey(const Key('chat-details')));
        final history = find.text('查找聊天记录');
        await _until(tester, () => history.hitTestable().evaluate().isNotEmpty,
            'room history action');
        await tester.tap(history);
        final field = find.byType(CupertinoSearchTextField);
        await _until(tester, () => field.hitTestable().evaluate().isNotEmpty,
            'search field');
        final samples = <int>[];
        for (final id in cold ? const <int>[] : const [0, 1, 2, 3, 4]) {
          final timer = Stopwatch()..start();
          await _typeSearchQuery(tester, field.first, 'Native cached row $id');
          final hit = find.byKey(Key('chat-search-result-native-$id'));
          await _until(tester, () => hit.evaluate().isNotEmpty,
              'local hit for current query');
          samples.add(timer.elapsedMilliseconds);
        }
        if (!cold) expect(gate.isCompleted, isFalse);
        if (reader == 'fallback') gate.complete();
        fixture.database.delayVisibleWindow = reader == 'worker_held';
        final older = Stopwatch()..start();
        await _typeSearchQuery(tester, field.first, 'Native cached row 300');
        final olderHit = find.byKey(const Key('chat-search-result-native-300'));
        await _until(tester, () => olderHit.hitTestable().evaluate().isNotEmpty,
            'match outside the painted window', observed: () {
          final edit =
              tester.widget<EditableText>(find.byType(EditableText).first);
          final hits = find.byWidgetPredicate((w) {
            final key = w.key;
            return key is ValueKey<String> &&
                key.value.startsWith('chat-search-result-');
          });
          return 'reader=$reader, inputMatches=${edit.controller.text == "Native cached row 300"}, '
              'rows=${hits.evaluate().length}, targetRows=${olderHit.evaluate().length}, '
              'targetHits=${olderHit.hitTestable().evaluate().length}, '
              'gateComplete=${gate.isCompleted}, bodyReads=${fixture.database.searchBodyReadMs.length}, '
              'empty=${find.textContaining("暂无匹配").evaluate().isNotEmpty}, '
              'retry=${find.textContaining("加载失败").evaluate().isNotEmpty}';
        });
        final olderMs = older.elapsedMilliseconds;
        fixture.database.delayVisibleWindow = false;
        if (reader == 'worker_held') {
          expect(fixture.database.delayedWindowReads, greaterThan(0));
        }
        binding.reportData = {
          ...?binding.reportData,
          reader: {
            'local_search_first_hit_ms': samples,
            'older_local_search_first_hit_ms': olderMs,
            'older_hit_before_full_index': !gate.isCompleted,
            'delayed_visible_window_reads': fixture.database.delayedWindowReads,
            'index_open_ms': fixture.database.searchIndexOpenMs.toList(),
            'body_read_ms': fixture.database.searchBodyReadMs.toList(),
          },
        };
        debugPrint('$reader local_search_first_hit_ms=$samples');
        debugPrint('$reader older_local_search_first_hit_ms=$olderMs');
        if (reader == 'worker_held') {
          expect(gate.isCompleted, isFalse);
          gate.complete();
        }
        final tapToBubble = Stopwatch()..start();
        fixture.recordingSelection = true;
        await tester.tap(olderHit);
        final mountedRoom = find.byType(RoomPage, skipOffstage: false);
        bool roomIsCurrent() =>
            mountedRoom.evaluate().isNotEmpty &&
            ModalRoute.of(tester.element(mountedRoom.first))?.isCurrent == true;
        String roomWindow() {
          if (mountedRoom.evaluate().isEmpty) return 'room unmounted';
          final dynamic page = tester.state(mountedRoom.first);
          final controller = page.controller as RoomTimelineController?;
          final messages = controller?.messages;
          final scroll = page.messageScrollController as ScrollController;
          final keys = page.messageKeys as Map<String, GlobalKey>;
          final model = controller?.findMessage('native-300');
          final targetKey = keys['native-300'];
          Rect? rowBounds(GlobalKey? key) {
            final row = key?.currentContext?.findRenderObject();
            if (row is! RenderBox || !row.attached || !row.hasSize) return null;
            final viewport = RenderAbstractViewport.maybeOf(row);
            return viewport == null
                ? null
                : MatrixUtils.transformRect(
                    row.getTransformTo(viewport), row.paintBounds);
          }

          final targetBounds = rowBounds(targetKey);
          final lists = tester.widgetList<AnchoredTimelineList>(find.descendant(
              of: mountedRoom.first,
              matching: find.byType(AnchoredTimelineList)));
          final rendered = lists.firstOrNull?.eventIds;
          final targetRender = targetKey?.currentContext?.findRenderObject();
          final viewport = targetRender == null
              ? null
              : RenderAbstractViewport.maybeOf(targetRender);
          final inViewport = [
            for (final row in messages ?? const <RoomMessageViewModel>[])
              if (viewport != null &&
                  rowBounds(keys[row.id])?.overlaps(viewport.paintBounds) ==
                      true)
                row.id,
          ];
          final hasLabel = targetKey != null &&
              tester
                  .widgetList<RichText>(find.descendant(
                      of: find.byKey(targetKey),
                      matching: find.byType(RichText)))
                  .any((w) => w.text.toPlainText() == 'Native cached row 300');
          final position = scroll.hasClients ? scroll.position : null;
          final extent = position != null && position.hasContentDimensions
              ? '${position.pixels.round()}/${position.minScrollExtent.round()}/${position.maxScrollExtent.round()}'
              : 'unattached';
          return 'anchor=${controller?.indexOf("native-300")}, '
              'window=${messages?.length} ${messages?.firstOrNull?.id}..${messages?.lastOrNull?.id}, '
              'scroll(pixels/min/max)=$extent, '
              'keyMounted=${targetKey?.currentContext != null}, '
              'model=${model?.kind}/${model?.text == "Native cached row 300"}, '
              'list=${rendered?.length} ${rendered?.firstOrNull}..${rendered?.lastOrNull}, '
              'label=$hasLabel, bounds=$targetBounds, viewport=${viewport?.paintBounds}, '
              'visible=${inViewport.firstOrNull}..${inViewport.lastOrNull} (${inViewport.length})';
        }

        final roomNotices = <String>{};
        var highlighted = false;
        final locatorMessages = [
          '未找到该消息，请稍后重试',
          '消息暂时无法定位，请稍后重试',
          '无权限查看该消息',
        ];
        final stableBubble = Stopwatch();
        await _until(
            tester,
            () {
              if (!roomIsCurrent()) return false;
              final dynamic page = tester.state(mountedRoom.first);
              highlighted |= page.highlightedMessageId == 'native-300';
              for (final notice in locatorMessages) {
                if (find.text(notice).evaluate().isNotEmpty) {
                  roomNotices.add(notice);
                }
              }
              final visible = field.hitTestable().evaluate().isEmpty &&
                  find
                      .text('Native cached row 300')
                      .hitTestable()
                      .evaluate()
                      .isNotEmpty;
              if (!visible) {
                stableBubble
                  ..stop()
                  ..reset();
                return false;
              }
              stableBubble.start();
              return stableBubble.elapsed >= const Duration(milliseconds: 300);
            },
            'offline selection reaches its older room bubble',
            observed: () {
              final roomCurrent = roomIsCurrent();
              final target = find.text('Native cached row 300');
              return 'roomCurrent=$roomCurrent, searchFields=${field.evaluate().length}, '
                  'resultRows=${olderHit.evaluate().length}, targetWidgets=${target.evaluate().length}, '
                  'targetHits=${target.hitTestable().evaluate().length}, ${roomWindow()}, '
                  'highlighted=$highlighted, notices=$roomNotices';
            });
        final captured = binding.reportData!;
        captured[reader] = {
          ...captured[reader] as Map<String, Object?>,
          'selection_to_stable_bubble_ms': tapToBubble.elapsedMilliseconds,
          'legacy_reads_during_selection': fixture.selectionReads.toList(),
          'selected_room_window': roomWindow(),
        };
      } finally {
        if (!gate.isCompleted) gate.complete();
        final navigator =
            tester.state<NavigatorState>(find.byType(Navigator).first);
        navigator.popUntil((route) => route.isFirst);
        await _until(
            tester,
            () => find
                .byKey(const Key('chat-details'))
                .hitTestable()
                .evaluate()
                .isNotEmpty,
            'return from history search to the room');
      }
    }, nativeSearchReader: reader != 'fallback', nativeTimeline: cold);
  }

  _nativeHistoryTest(
      'native cipher history paints, pages and retains a visible anchor',
      (tester, fixture) async {
    final scroll = ScrollController();
    final keys = <String, GlobalKey>{};
    final viewport = GlobalKey();
    addTearDown(scroll.dispose);
    final optional = fixture.database.getTimelineEventPositions(
        fixture.room, ['native-0']).then<void>((_) {});
    fixture.operations.add(optional);
    await fixture.database.optionalEntered.future;
    final lease = await fixture.lease();
    final timeline = await fixture.timeline(lease);
    expect(fixture.database.initialReadLimit, Room.defaultHistoryCount);
    expect(timeline.messages.length, Room.defaultHistoryCount);
    await tester.pumpWidget(_View(timeline, scroll, keys, viewport));
    await _until(
        tester,
        () => find.text('Native cached row 0').evaluate().isNotEmpty,
        'first real encrypted local row');
    expect(fixture.database.optionalRelease.isCompleted, isFalse,
        reason: 'optional position work must not gate first local paint');
    fixture.database.optionalRelease.complete();
    await optional;
    await timeline.loadHistory();
    expect(timeline.messages.length, 40);
    expect(timeline.messages.last.id, 'native-0');
    for (var page = 0; page < 4; page++) {
      await timeline.loadHistory();
      expect(timeline.messages.length, lessThanOrEqualTo(200));
    }
    expect(await timeline.openAnchor('native-150'), isTrue);
    expect(timeline.messages, hasLength(200));
    expect(timeline.hasEarlierWindow, isTrue);
    final beforeIds = timeline.messages.map((row) => row.id).toList();
    final beforeOldest = beforeIds.first;
    await tester.pump();
    await _until(
        tester,
        () => scroll.hasClients && scroll.position.hasContentDimensions,
        'anchored viewport layout');
    scroll.jumpTo(
        (scroll.position.minScrollExtent + scroll.position.maxScrollExtent) /
            2);
    await tester.pump();
    final anchor = TimelineScrollAnchor.capture(keys, viewport);
    expect(anchor, isNotNull);
    expect(beforeIds, contains(anchor!.eventId));
    await timeline.showEarlierWindow(retainEventId: anchor.eventId);
    await tester.pump();
    final afterIds = timeline.messages.map((row) => row.id).toList();
    expect(afterIds, hasLength(200));
    expect(afterIds.first, isNot(beforeOldest),
        reason: 'earlier-window selection must move the oldest boundary');
    expect(afterIds, isNot(orderedEquals(beforeIds)));
    expect(afterIds.toSet().intersection(beforeIds.toSet()),
        contains(anchor.eventId));
    expect(timeline.indexOf(anchor.eventId), isNotNull);
    final retainedY = tester.getTopLeft(find.byKey(keys[anchor.eventId]!)).dy;
    expect(retainedY, closeTo(anchor.globalY, 1));
    binding.reportData = {
      ...?binding.reportData,
      'timeline': {
        'window_after': afterIds.length,
        'anchor_before_y': anchor.globalY,
        'anchor_after_y': retainedY,
      },
    };
    expect(tester.takeException(), isNull);
  });

  _nativeHistoryTest(
      'native held local read retires before a fresh room lease reopens',
      (tester, fixture) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    fixture.database.optionalRelease.complete();
    final oldLease = await fixture.lease();
    fixture.database.holdRead = Completer<void>();
    fixture.database.readEntered = Completer<void>();
    var oldPublished = false;
    Object? oldError;
    final oldRead =
        oldLease.openRoomTimeline(onUpdate: () {}).then<void>((value) {
      oldPublished = true;
      value.dispose();
    }, onError: (Object error, StackTrace _) {
      oldError = error;
    });
    fixture.operations.add(oldRead);
    await fixture.database.readEntered!.future
        .timeout(const Duration(seconds: 10));
    final retiring = oldLease.cancel();
    fixture.database.holdRead!.complete();
    await oldRead;
    await retiring;
    expect(oldPublished, isFalse);
    expect(oldError, isA<StateError>());
    fixture.database.holdRead = null;
    final freshLease = await fixture.lease();
    final fresh = await fixture.timeline(freshLease);
    await tester.pumpWidget(_View(fresh, scroll, {}, GlobalKey()));
    await _until(
        tester,
        () => find.text('Native cached row 0').evaluate().isNotEmpty,
        'fresh lease cached row');
    expect(fresh.messages.length, Room.defaultHistoryCount);
    expect(oldLease.canceled, isTrue);
    expect(freshLease.canceled, isFalse);
    expect(tester.takeException(), isNull);
  });
}
