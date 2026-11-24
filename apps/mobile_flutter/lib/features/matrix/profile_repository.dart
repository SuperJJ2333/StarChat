import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../core/business_api_client.dart';
import '../../core/local_database_factory.dart';
import '../../ui/foundation/avatar_cache.dart';
import '../contacts/contact_models.dart';
import '../contacts/user_identity.dart';
import '../profile/profile_controller.dart';

/// 好友资料统一投影（BUG 1）：头像按 `avatar:{userId}:{avatarVersion}` 键控，
/// 版本变化即视为新头像并逐出旧缓存。
final class FriendProfile {
  const FriendProfile({
    required this.userId,
    required this.nickname,
    required this.avatarUrl,
    required this.avatarVersion,
    required this.updatedAt,
  });

  factory FriendProfile.fromContact(ContactSummary contact, DateTime at) {
    final nickname = contact.nickname;
    return FriendProfile(
      userId: contact.userId,
      nickname:
          nickname == null || nickname.isEmpty ? contact.username : nickname,
      avatarUrl: contact.avatarUrl,
      avatarVersion: contact.avatarUrl == null
          ? 'none'
          : AvatarCache.avatarVersion(contact.avatarUrl!),
      updatedAt: at,
    );
  }

  final String userId;
  final String nickname;
  final String? avatarUrl;
  final String avatarVersion;
  final DateTime updatedAt;

  /// 统一缓存键（PRD BUG 1：avatar:{userId}:{avatarVersion}）。
  String get avatarCacheKey => 'avatar:$userId:$avatarVersion';
}

/// The non-sensitive identity metadata required to paint chat avatars before a
/// network refresh. It deliberately excludes business and Matrix credentials.
final class ProfileSnapshot {
  const ProfileSnapshot({
    required this.profile,
    required this.contacts,
    this.contactsRevision = 0,
  });

  // The contacts request can succeed before the owner profile is available.
  final ProfileData? profile;
  final List<ContactSummary> contacts;

  /// 好友数据修订号：任何好友集合/资料变化时递增（BUG 3）。
  final int contactsRevision;

  Map<String, dynamic> toJson() => {
        'profile': switch (profile) {
          null => null,
          final ProfileData owner => {
              'username': owner.username,
              'nickname': owner.nickname,
              'masked_email': owner.maskedEmail,
              'masked_phone': owner.maskedPhone,
              'fallback_seed': owner.fallbackSeed,
              'signature': owner.signature,
              'nudge_suffix': owner.nudgeSuffix,
              'avatar_url': owner.avatarUrl,
            },
        },
        'contacts': [
          for (final contact in contacts)
            {
              'user_id': contact.userId,
              'username': contact.username,
              'matrix_user_id': contact.matrixUserId,
              'nickname': contact.nickname,
              'remark': contact.remark,
              if (contact.avatarIsKnown) 'avatar_url': contact.avatarUrl,
              'moments_permission': contact.momentsPermission,
              'tags': contact.tags,
              'starred': contact.starred,
              'support_chat_pinned': contact.supportChatPinned,
              if (contact.lastSeenKnown)
                'last_seen_at': contact.lastSeenAt?.toIso8601String(),
            },
        ],
        'contacts_revision': contactsRevision,
      };

  static ProfileSnapshot? fromJson(Object? encoded) {
    if (encoded is! Map<String, dynamic>) return null;
    final profileJson = encoded['profile'];
    final contactsJson = encoded['contacts'];
    if (!encoded.containsKey('profile') || contactsJson is! List) {
      return null;
    }
    ProfileData? profile;
    if (profileJson != null) {
      if (profileJson is! Map<String, dynamic>) return null;
      final username = profileJson['username'];
      final nickname = profileJson['nickname'];
      final maskedEmail = profileJson['masked_email'];
      final maskedPhone = profileJson['masked_phone'];
      final fallbackSeed = profileJson['fallback_seed'];
      if (username is! String ||
          nickname is! String ||
          maskedEmail is! String ||
          (maskedPhone != null && maskedPhone is! String) ||
          fallbackSeed is! String) {
        return null;
      }
      profile = ProfileData(
        username: username,
        nickname: nickname,
        maskedEmail: maskedEmail,
        maskedPhone: maskedPhone as String?,
        fallbackSeed: fallbackSeed,
        signature: profileJson['signature']?.toString(),
        nudgeSuffix: profileJson['nudge_suffix']?.toString(),
        avatarUrl: profileJson['avatar_url']?.toString(),
      );
    }
    final contacts = <ContactSummary>[];
    for (final raw in contactsJson) {
      if (raw is! Map) return null;
      try {
        contacts.add(ContactSummary.fromJson(Map<String, dynamic>.from(raw)));
      } on FormatException {
        return null;
      } on TypeError {
        return null;
      }
    }
    final revision = encoded['contacts_revision'];
    return ProfileSnapshot(
      profile: profile,
      contacts: List.unmodifiable(contacts),
      contactsRevision: revision is int ? revision : 0,
    );
  }
}

abstract interface class ProfileStore {
  Future<ProfileSnapshot?> read(String accountKey);
  Future<void> write(String accountKey, ProfileSnapshot snapshot);
}

/// SQLite 快照存储（BUG 1 整改：替换 SharedPreferences）。
final class SqliteProfileStore implements ProfileStore {
  SqliteProfileStore({
    String? databasePath,
    DatabaseFactory? factory,
    Future<String> Function()? supportDirectory,
  })  : _databasePath = databasePath,
        _factory = factory ?? localMetadataDatabaseFactory,
        _supportDirectory = supportDirectory ?? _defaultSupportDirectory;

  static const _databaseName = 'chatflow_profile_v1.db';
  static const _table = 'profile_snapshots';
  static const _legacyPrefix = 'changliao.chat_identity.v1.';

  /// Android 上 databaseFactoryFfi.getDatabasesPath() 返回的目录不可写
  /// （SQLITE_CANTOPEN 14，Mi 6 实测）。与 Matrix SDK 本地库同源，
  /// 使用 path_provider 的应用支持目录。
  static Future<String> _defaultSupportDirectory() async =>
      (await getApplicationSupportDirectory()).path;

  final String? _databasePath;
  final DatabaseFactory _factory;
  final Future<String> Function() _supportDirectory;
  Database? _database;

  /// 探活：打开并建表。ProfileRepository.create 用它决定是否降级。
  Future<void> probe() => _open();

  Future<Database> _open() async {
    final existing = _database;
    if (existing != null && existing.isOpen) return existing;
    String path = _databasePath ?? '';
    if (path.isEmpty) {
      path = p.join(await _supportDirectory(), _databaseName);
    }
    _database = await _factory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, version) async {
          await db.execute('''
            create table $_table(
              account_key text primary key,
              payload text not null,
              revision integer not null,
              updated_at integer not null
            )
          ''');
        },
      ),
    );
    return _database!;
  }

  @override
  Future<ProfileSnapshot?> read(String accountKey) async {
    final db = await _open();
    final rows = await db.query(
      _table,
      columns: ['payload'],
      where: 'account_key = ?',
      whereArgs: [accountKey],
      limit: 1,
    );
    if (rows.isNotEmpty) {
      final payload = rows.first['payload'];
      if (payload is! String) return null;
      try {
        return ProfileSnapshot.fromJson(jsonDecode(payload));
      } on FormatException {
        // Preserve the store so the next successful refresh can repair it.
        return null;
      }
    }
    // 迁移：旧版 SharedPreferences 快照一次性搬入 SQLite。
    final legacy = await _readLegacy(accountKey);
    if (legacy != null) {
      await write(accountKey, legacy);
    }
    return legacy;
  }

  Future<ProfileSnapshot?> _readLegacy(String accountKey) async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final raw = preferences.getString(
          '$_legacyPrefix${base64UrlEncode(utf8.encode(accountKey))}');
      if (raw == null) return null;
      return ProfileSnapshot.fromJson(jsonDecode(raw));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> write(String accountKey, ProfileSnapshot snapshot) async {
    final db = await _open();
    await db.insert(
      _table,
      {
        'account_key': accountKey,
        'payload': jsonEncode(snapshot.toJson()),
        'revision': snapshot.contactsRevision,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }
}

/// 降级存储：SQLite 不可用（目录不可写等）时兜底，保证身份加载
/// 永不因存储问题被阻断（Mi 6 SQLITE_CANTOPEN 实测教训）。
final class SharedPreferencesProfileStore implements ProfileStore {
  SharedPreferencesProfileStore(this._preferences);

  static const _prefix = 'changliao.chat_identity.v1.';
  final SharedPreferences _preferences;

  String _key(String accountKey) =>
      '$_prefix${base64UrlEncode(utf8.encode(accountKey))}';

  @override
  Future<ProfileSnapshot?> read(String accountKey) async {
    final raw = _preferences.getString(_key(accountKey));
    if (raw == null) return null;
    try {
      return ProfileSnapshot.fromJson(jsonDecode(raw));
    } on FormatException {
      return null;
    }
  }

  @override
  Future<void> write(String accountKey, ProfileSnapshot snapshot) =>
      _preferences.setString(_key(accountKey), jsonEncode(snapshot.toJson()));
}

/// 统一资料仓库（BUG 1）：消息页、通讯录、朋友圈的唯一好友资料来源。
///
/// - [hydrate] 在任何聊天路由构建前恢复磁盘快照（旧头像 URL 立即可用）；
/// - [preload]/[refresh] 从业务 API 整表刷新；
/// - [refreshContactsQuietly] 静默拉取好友列表：仅在有变化（昵称/头像/
///   备注等）时更新 SQLite、逐出旧头像缓存并 notify——供回前台与
///   好友申请轮询周期触发，通讯录实时重绘、禁止等待重启；
/// - [contactsRevision] 随任何好友数据变化递增，供消费方判断数据新旧。
final class ProfileRepositoryError {
  const ProfileRepositoryError({
    required this.operation,
    required this.errorType,
    required this.accountKeyHash,
    required this.stackTrace,
  });

  final String operation;
  final String errorType;
  final String accountKeyHash;
  final StackTrace stackTrace;

  String toDiagnosticString() =>
      'operation=$operation account=$accountKeyHash error_type=$errorType';
}

typedef ProfileErrorReporter = void Function(ProfileRepositoryError error);

/// A disposable view of one contact. Repositories retain it only while its
/// consumer owns it, so opening many different profiles does not leave a
/// permanent notifier behind for each user.
final class ContactSelection implements ValueListenable<ContactSummary?> {
  ContactSelection._(this._value, this._onDispose);

  ContactSummary? _value;
  VoidCallback? _onDispose;
  final Set<VoidCallback> _listeners = {};
  bool _isDisposed = false;

  bool get isDisposed => _isDisposed;

  @override
  ContactSummary? get value => _value;

  @override
  void addListener(VoidCallback listener) {
    if (!_isDisposed) _listeners.add(listener);
  }

  @override
  void removeListener(VoidCallback listener) => _listeners.remove(listener);

  void _setOnDispose(VoidCallback onDispose) => _onDispose = onDispose;

  void _replace(ContactSummary? next) {
    if (_sameContact(_value, next)) return;
    _value = next;
    for (final listener in List<VoidCallback>.of(_listeners)) {
      if (_isDisposed) return;
      if (!_listeners.contains(listener)) continue;
      try {
        listener();
      } catch (error, stackTrace) {
        FlutterError.reportError(FlutterErrorDetails(
          exception: error,
          stack: stackTrace,
          library: 'ProfileRepository',
          context: ErrorDescription('while notifying a selected contact'),
        ));
      }
    }
  }

  void _disposeFromRepository() {
    _onDispose = null;
  }

  void dispose() {
    if (_isDisposed) return;
    _isDisposed = true;
    final onDispose = _onDispose;
    _onDispose = null;
    onDispose?.call();
    _listeners.clear();
  }
}

final class ProfileRepository extends ChangeNotifier {
  ProfileRepository(BusinessApiClient api,
      {String? accountKey, ProfileStore? store})
      : api = api,
        _sessionEpoch = api.sessionEpoch,
        _accountKey = accountKey,
        _store = store,
        _loadProfile = api.loadProfile,
        _loadContacts = api.listContacts,
        _onError = null;

  ProfileRepository.forTesting({
    required String accountKey,
    required ProfileStore store,
    Future<ProfileData> Function()? loadProfile,
    Future<List<ContactSummary>> Function()? loadContacts,
    ProfileErrorReporter? onError,
  })  : api = null,
        _sessionEpoch = null,
        _accountKey = accountKey,
        _store = store,
        _loadProfile = loadProfile,
        _loadContacts = loadContacts,
        _onError = onError;

  static Future<ProfileRepository> create({
    required BusinessApiClient api,
    required String accountKey,
  }) async {
    final epoch = api.sessionEpoch;
    // 存储策略：SQLite（应用支持目录）→ 探活失败降级 SharedPreferences。
    // 任何存储故障都不得阻断身份加载（否则消息/通讯录页永久加载中）。
    ProfileStore store;
    try {
      final sqlite = SqliteProfileStore();
      await sqlite.probe();
      store = sqlite;
    } catch (_) {
      store = SharedPreferencesProfileStore(
        await SharedPreferences.getInstance(),
      );
    }
    if (api.sessionEpoch != epoch) {
      throw StateError('Profile repository session changed');
    }
    return ProfileRepository(api, accountKey: accountKey, store: store);
  }

  final BusinessApiClient? api;
  final int? _sessionEpoch;
  final String? _accountKey;

  /// Stable namespace of this account-scoped projection; never credentials.
  String? get accountKey => _accountKey;
  final ProfileStore? _store;
  final Future<ProfileData> Function()? _loadProfile;
  final Future<List<ContactSummary>> Function()? _loadContacts;
  final ProfileErrorReporter? _onError;
  Future<void>? _hydrate;
  Future<void>? _preload;
  DateTime? _lastContactsRefreshAt;
  // Local successful mutations supersede reads started before those mutations.
  int _contactsMutation = 0;
  // Shared across full and quiet reads: the latest initiated request owns the
  // next contacts snapshot, even if it fails or older requests finish later.
  int _remoteReadGeneration = 0;
  int _profileReadGeneration = 0;
  bool _disposed = false;
  bool get _isCurrent => !_disposed && api?.sessionEpoch == _sessionEpoch;
  // An optimistic edit alone is not a complete contacts snapshot.
  bool _hasContactsSnapshot = false;
  Future<void> _persistTail = Future.value();

  ProfileData? profile;
  List<ContactSummary> contacts = const [];
  Map<String, ContactDetails> contactsByMatrixId = const {};
  Map<String, ContactSummary> contactsByUserId = const {};
  final Map<String, Set<ContactSelection>> _contactSelections = {};
  bool wasHydratedFromDisk = false;
  int contactsRevision = 0;

  /// Select one contact through the existing O(1) user-ID projection. The
  /// caller owns the returned selection and must dispose it with its widget.
  ContactSelection selectContact(String userId) {
    if (_disposed) {
      throw StateError('ProfileRepository has been disposed');
    }
    final selection = ContactSelection._(contactsByUserId[userId], null);
    selection._setOnDispose(() {
      final selections = _contactSelections[userId];
      selections?.remove(selection);
      if (selections != null && selections.isEmpty) {
        _contactSelections.remove(userId);
      }
    });
    (_contactSelections[userId] ??= {}).add(selection);
    return selection;
  }

  /// Resolve at paint time and subscribe to this repository for later changes.
  /// Incoming public names are fallbacks, never a replacement for a local remark.
  /// 按 业务 userId 解析权威联系人详情（发消息统一入口用）。
  /// 权威顺序：本地缓存（业务 friends 快照，含备注/标签）→
  /// 无缓存条目或 matrixUserId 为空白时返回 null，由调用方走目录刷新。
  ContactDetails? contactDetailsByUserId(String userId) {
    final details = contactsByUserId[userId];
    if (details == null) return null;
    if (details.matrixUserId.trim().isEmpty) return null;
    return details.toDetails();
  }

  /// 覆盖写入单条好友缓存（含 contactsByUserId/contactsByMatrixId 双索引）。
  Future<void> upsertContactDetails(ContactDetails details) =>
      applyUpdatedContact(details.toSummary());

  UserIdentity resolveIdentity({
    String? userId,
    String? matrixUserId,
    String? username,
    String? nickname,
    String? displayName,
    String? avatarUrl,
  }) {
    final contact = contactsByUserId[nonBlankIdentityValue(userId)] ??
        contactsByMatrixId[nonBlankIdentityValue(matrixUserId)]?.toSummary();
    final own = profile;
    final ownerMatrixId = _accountKey?.startsWith('matrix:') == true
        ? _accountKey!.substring(7)
        : _accountKey;
    final isOwn = contact == null &&
        own != null &&
        ((nonBlankIdentityValue(username) != null &&
                username!.trim() == own.username) ||
            (nonBlankIdentityValue(matrixUserId) != null &&
                matrixUserId == ownerMatrixId));
    final knownNickname = isOwn ? own.nickname : contact?.nickname;
    final knownUsername = isOwn ? own.username : contact?.username;
    final publicName = identityDisplayName(
      nickname: nonBlankIdentityValue(knownNickname) ?? nickname,
      displayName: displayName,
      username: knownUsername ?? username,
      matrixUserId: matrixUserId,
      userId: userId,
    );
    final hasAvatar = isOwn || (contact?.avatarIsKnown ?? false);
    final stableId = contact?.userId ??
        (isOwn ? own.username : null) ??
        nonBlankIdentityValue(userId) ??
        nonBlankIdentityValue(matrixUserId) ??
        nonBlankIdentityValue(username) ??
        'unknown';
    return UserIdentity(
      displayName:
          identityDisplayName(remark: contact?.remark, nickname: publicName),
      publicDisplayName: publicName,
      avatarUrl: nonBlankIdentityValue(
          hasAvatar ? (isOwn ? own.avatarUrl : contact?.avatarUrl) : avatarUrl),
      avatarIsKnown: hasAvatar,
      cacheKey: _scopedIdentityKey(stableId),
    );
  }

  String _scopedIdentityKey(String userId) =>
      'identity:${Uri.encodeComponent(_accountKey ?? 'memory-${identityHashCode(this)}')}:${Uri.encodeComponent(userId)}';

  Future<void> hydrate() => _hydrate ??= _hydrateNow();

  Future<void> _hydrateNow() async {
    final store = _store;
    final key = _accountKey;
    if (!_isCurrent || store == null || key == null) return;
    final mutation = _contactsMutation;
    final profileGeneration = _profileReadGeneration;
    final snapshot = await store.read(key);
    if (!_isCurrent || snapshot == null) return;
    _hasContactsSnapshot = true;
    final hydrated = _preserveContactMutations(snapshot, mutation);
    // An editor save can win while disk hydration is pending. Keep that newer
    // owner profile, but still recover the cached contacts from the same local
    // snapshot (unless a contact mutation also won the race).
    final merged = profileGeneration == _profileReadGeneration
        ? hydrated
        : ProfileSnapshot(
            profile: profile ?? hydrated.profile,
            contacts: hydrated.contacts,
            contactsRevision: hydrated.contactsRevision,
          );
    _apply(merged, invalidateChangedAvatars: false);
    if (mutation != _contactsMutation) {
      await _persist(operation: 'profile.persist');
    }
    wasHydratedFromDisk = true;
    if (profileGeneration != _profileReadGeneration) {
      await _persist(operation: 'profile.persist');
    }
  }

  Future<void> preload() => _preload ??= _load(operation: 'preload')
          .catchError((Object error, StackTrace stackTrace) {
        _preload = null;
        Error.throwWithStackTrace(error, stackTrace);
      });

  Future<void> refresh() => _load(operation: 'refresh');

  /// Publishes a successful owner-profile mutation from the profile editor.
  /// Contacts and their revision remain intact, while reads started before the
  /// edit lose ownership of the profile projection.
  Future<void> applyUpdatedProfile(ProfileData updated) async {
    if (!_isCurrent) return;
    _profileReadGeneration++;
    await _applyAndPersist(ProfileSnapshot(
      profile: updated,
      contacts: contacts,
      contactsRevision: contactsRevision,
    ));
  }

  /// 静默好友刷新：回前台/申请轮询周期触发。有变化才落库+失效+notify；
  /// 失败静默（弱网不打扰），带最小间隔节流。
  Future<void> refreshContactsQuietly({
    Duration minInterval = const Duration(seconds: 15),
    DateTime Function()? now,
  }) async {
    if (!_isCurrent) return;
    final clock = now ?? DateTime.now;
    final last = _lastContactsRefreshAt;
    if (last != null && clock().difference(last) < minInterval) return;
    _lastContactsRefreshAt = clock();
    if (profile == null) {
      // Let the startup load fetch the missing profile as well as contacts.
      // Joining it avoids a second contacts request while that load is pending.
      try {
        await preload();
      } catch (_) {
        // Keep quiet refresh non-blocking; preload resets itself for retry.
      }
      return;
    }
    final loadContacts = _loadContacts;
    if (loadContacts == null) return;
    final generation = ++_remoteReadGeneration;
    final mutation = _contactsMutation;
    try {
      final fresh = _mergeMissingAvatars(await loadContacts());
      if (!_isCurrent ||
          generation != _remoteReadGeneration ||
          mutation != _contactsMutation) {
        return;
      }
      _hasContactsSnapshot = true;
      if (_contactsEqual(contacts, fresh)) return;
      await _applyAndPersist(ProfileSnapshot(
        profile: profile,
        contacts: List.unmodifiable(fresh),
        contactsRevision: contactsRevision + 1,
      ));
    } catch (_) {
      // 静默：下次触发重试。
    }
  }

  Future<void> _load({required String operation}) async {
    if (!_isCurrent) return;
    final generation = ++_remoteReadGeneration;
    final profileGeneration = ++_profileReadGeneration;
    await hydrate();
    if (!_isCurrent || profileGeneration != _profileReadGeneration) return;
    final loadProfile = _loadProfile;
    final loadContacts = _loadContacts;
    if (loadProfile == null || loadContacts == null) return;
    final mutation = _contactsMutation;
    try {
      // Publish each domain as it arrives. Quiet contacts refreshes may
      // supersede contacts, but cannot invalidate an in-flight owner profile.
      await Future.wait<void>([
        Future<ProfileData>.sync(loadProfile).then((fresh) async {
          if (!_isCurrent || profileGeneration != _profileReadGeneration) {
            return;
          }
          await _applyAndPersist(ProfileSnapshot(
            profile: fresh,
            contacts: contacts,
            contactsRevision: contactsRevision,
          ));
        }),
        Future<List<ContactSummary>>.sync(loadContacts).then((incoming) async {
          if (!_isCurrent ||
              generation != _remoteReadGeneration ||
              mutation != _contactsMutation) {
            return;
          }
          final fresh = _mergeMissingAvatars(incoming);
          final hadSnapshot = _hasContactsSnapshot;
          _hasContactsSnapshot = true;
          if (_contactsEqual(contacts, fresh)) {
            if (!hadSnapshot && profile == null) {
              await _persist(operation: 'profile.persist');
            }
            return;
          }
          _applyContacts(fresh, contactsRevision + 1);
          await _persist(operation: 'profile.persist');
        }),
      ]);
    } catch (error, stackTrace) {
      _report(operation, error, stackTrace);
      rethrow;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    if (_accountKey case final accountKey?) {
      AvatarCache.clearRetainedForAccount(accountKey);
    }
    _remoteReadGeneration++;
    _profileReadGeneration++;
    for (final selection
        in _contactSelections.values.expand((items) => items)) {
      selection._disposeFromRepository();
    }
    _contactSelections.clear();
    super.dispose();
  }

  /// BUG 3：accept 后乐观写入（也用于备注/标签等单点更新）。
  Future<void> applyUpdatedContact(ContactSummary updated) async {
    if (!_isCurrent) return;
    _contactsMutation += 1;
    updated = _mergeMissingAvatars([updated]).single;
    final next = <ContactSummary>[];
    var replaced = false;
    for (final contact in contacts) {
      if (contact.userId == updated.userId ||
          contact.matrixUserId == updated.matrixUserId) {
        next.add(updated);
        replaced = true;
      } else {
        next.add(contact);
      }
    }
    if (!replaced) next.add(updated);
    await _applyAndPersist(ProfileSnapshot(
      profile: profile,
      contacts: List.unmodifiable(next),
      contactsRevision: contactsRevision + 1,
    ));
  }

  /// Updates only the friend-presence projection returned by the authorized
  /// friend-detail endpoint. This never creates a contact from a detail read.
  Future<void> applyContactPresence(
    String userId, {
    required bool lastSeenKnown,
    required DateTime? lastSeenAt,
  }) async {
    final current = contactsByUserId[userId];
    if (current == null) return;
    final updated = current.copyWith(
      lastSeenAt: lastSeenAt,
      lastSeenKnown: lastSeenKnown,
      clearLastSeen: true,
    );
    if (_sameContact(current, updated)) return;
    await applyUpdatedContact(updated);
  }

  Future<void> removeContact(String userId) async {
    if (!_isCurrent) return;
    _contactsMutation += 1;
    final next = [
      for (final contact in contacts)
        if (contact.userId != userId) contact,
    ];
    if (next.length == contacts.length) return;
    await _applyAndPersist(ProfileSnapshot(
      profile: profile,
      contacts: List.unmodifiable(next),
      contactsRevision: contactsRevision + 1,
    ));
  }

  /// 当前全部好友的规范资料投影。
  List<FriendProfile> friendProfiles({DateTime Function()? now}) {
    final at = (now ?? DateTime.now)();
    return [
      for (final contact in contacts) FriendProfile.fromContact(contact, at),
    ];
  }

  ProfileSnapshot _preserveContactMutations(
      ProfileSnapshot snapshot, int startedMutation) {
    if (startedMutation == _contactsMutation) return snapshot;
    return ProfileSnapshot(
      profile: snapshot.profile,
      contacts: contacts,
      contactsRevision: contactsRevision,
    );
  }

  List<ContactSummary> _mergeMissingAvatars(List<ContactSummary> incoming) => [
        for (final contact in incoming)
          if (!contact.avatarIsKnown &&
              (contactsByUserId[contact.userId]?.avatarIsKnown ?? false))
            contact.copyWith(
              avatarUrl: contactsByUserId[contact.userId]!.avatarUrl,
              avatarIsKnown: true,
            )
          else
            contact,
      ];

  Future<void> _applyAndPersist(ProfileSnapshot snapshot) async {
    _apply(snapshot);
    await _persist(operation: 'profile.persist');
  }

  Future<void> _persist({required String operation}) {
    final store = _store;
    final key = _accountKey;
    if (!_isCurrent ||
        store == null ||
        key == null ||
        (profile == null && !_hasContactsSnapshot)) {
      return Future.value();
    }
    final snapshot = ProfileSnapshot(
      profile: profile,
      contacts: contacts,
      contactsRevision: contactsRevision,
    );
    // Profile, contacts and local mutations can publish concurrently. Preserve
    // publication order on disk even if the storage implementation is async.
    return _persistTail = _persistTail.then((_) async {
      if (!_isCurrent) return;
      try {
        await store.write(key, snapshot);
      } catch (error, stackTrace) {
        _report(operation, error, stackTrace);
      }
    });
  }

  void _apply(ProfileSnapshot snapshot,
      {bool invalidateChangedAvatars = true}) {
    if (!_isCurrent) return;
    profile = snapshot.profile;
    _applyContacts(snapshot.contacts, snapshot.contactsRevision,
        invalidateChangedAvatars: invalidateChangedAvatars);
  }

  void _applyContacts(List<ContactSummary> fresh, int revision,
      {bool invalidateChangedAvatars = true}) {
    final previous = contacts;
    contacts = List.unmodifiable(fresh);
    contactsByUserId = {
      for (final contact in contacts) contact.userId: contact
    };
    contactsByMatrixId = {
      for (final contact in contacts) contact.matrixUserId: contact.toDetails(),
    };
    if (invalidateChangedAvatars) {
      _invalidateChangedContactAvatars(previous, contacts);
    }
    if (!_contactsEqual(previous, contacts)) contactsRevision = revision;
    _notifyContactSelections();
    notifyListeners();
  }

  void _notifyContactSelections() {
    for (final entry in List<MapEntry<String, Set<ContactSelection>>>.of(
        _contactSelections.entries)) {
      final next = contactsByUserId[entry.key];
      for (final selection in List<ContactSelection>.of(entry.value)) {
        if (selection.isDisposed) continue;
        selection._replace(next);
      }
    }
  }

  void _invalidateChangedContactAvatars(
      List<ContactSummary> previous, List<ContactSummary> current) {
    final old = {for (final contact in previous) contact.userId: contact};
    for (final contact in current) {
      final before = old[contact.userId];
      if ((before?.avatarUrl == null
                  ? null
                  : AvatarCache.avatarVersion(before!.avatarUrl!)) !=
              (contact.avatarUrl == null
                  ? null
                  : AvatarCache.avatarVersion(contact.avatarUrl!)) ||
          before?.avatarIsKnown != contact.avatarIsKnown) {
        for (final key in [
          contact.username,
          _scopedIdentityKey(contact.userId)
        ]) {
          unawaited(AvatarCache.invalidateUser(key,
                  retainLastSuccessful: contact.avatarUrl != null)
              .catchError((_) {}));
        }
      }
    }
  }

  void _report(String operation, Object error, StackTrace stackTrace) {
    final cacheError = ProfileRepositoryError(
      operation: operation,
      errorType: error.runtimeType.toString(),
      accountKeyHash:
          (_accountKey ?? 'unknown').hashCode.toUnsigned(32).toRadixString(16),
      stackTrace: stackTrace,
    );
    _onError?.call(cacheError);
    developer.log(
      'Profile repository operation failed ${cacheError.toDiagnosticString()}',
      name: 'ProfileRepository',
      stackTrace: stackTrace,
    );
  }

  /// Decodes known profile/contact avatar bytes before a chat route transition.
  /// Failed prewarming is non-blocking: the route still uses its metadata URL.
  Future<void> precacheAvatarImages(BuildContext context,
      {double size = 40,
      Iterable<String> matrixUserIds = const [],
      int maxImages = 9,
      Future<void> Function(String key, String url)? prefetch,
      bool Function()? shouldContinue}) async {
    if (_disposed ||
        !context.mounted ||
        maxImages <= 0 ||
        shouldContinue?.call() == false) {
      return;
    }
    final images = <(String, String)>[];
    final seen = <String>{};
    void add(String key, String? url) {
      if (url == null || images.length >= maxImages || !seen.add(key)) return;
      images.add((key, url));
    }

    if (profile?.avatarUrl case final url?) {
      add(resolveIdentity(username: profile!.username).cacheKey, url);
    }
    for (final matrixUserId in matrixUserIds.take(maxImages)) {
      if (_disposed || !context.mounted || images.length >= maxImages) break;
      final contact = contactsByMatrixId[matrixUserId];
      if (contact != null) {
        add(resolveIdentity(userId: contact.userId).cacheKey,
            contact.avatarUrl);
      }
    }
    for (final image in images) {
      if (_disposed || !context.mounted || shouldContinue?.call() == false) {
        return;
      }
      try {
        final override = prefetch;
        if (override != null) {
          await override(image.$1, image.$2);
        } else {
          await precacheImage(
            AvatarCache.imageProvider(
              userId: image.$1,
              avatarUrl: image.$2,
              size: size,
            ),
            context,
            onError: (_, __) {},
          );
        }
      } catch (_) {
        // A subsequent network attempt and the retained image cache handle it.
      }
    }
  }
}

bool _contactsEqual(List<ContactSummary> a, List<ContactSummary> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i].userId != b[i].userId ||
        a[i].username != b[i].username ||
        a[i].matrixUserId != b[i].matrixUserId ||
        a[i].nickname != b[i].nickname ||
        a[i].remark != b[i].remark ||
        a[i].avatarUrl != b[i].avatarUrl ||
        a[i].avatarIsKnown != b[i].avatarIsKnown ||
        a[i].nudgeSuffix != b[i].nudgeSuffix ||
        a[i].momentsPermission != b[i].momentsPermission ||
        a[i].starred != b[i].starred ||
        a[i].supportChatPinned != b[i].supportChatPinned ||
        // 在线状态变化必须视为差异：否则静默刷新永远不落地，
        // 好友资料页停留在“暂无在线记录”。
        a[i].lastSeenAt != b[i].lastSeenAt ||
        a[i].lastSeenKnown != b[i].lastSeenKnown) {
      return false;
    }
    if (a[i].tags.length != b[i].tags.length) return false;
    for (var j = 0; j < a[i].tags.length; j++) {
      if (a[i].tags[j] != b[i].tags[j]) return false;
    }
  }
  return true;
}

bool _sameContact(ContactSummary? a, ContactSummary? b) {
  if (identical(a, b)) return true;
  if (a == null || b == null) return false;
  return _contactsEqual([a], [b]);
}
