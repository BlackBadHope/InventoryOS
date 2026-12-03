import 'dart:async';
import 'dart:convert';

import 'package:inventory_core/inventory_core.dart';
import 'package:meta/meta.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'sqlite_schema.dart';

@immutable
final class StorageIntegrityReport {
  final List<IntegrityIssue> issues;
  final int eventCount;
  final int receiptCount;
  final int latestRevision;
  final String headHash;

  StorageIntegrityReport({
    required List<IntegrityIssue> issues,
    required this.eventCount,
    required this.receiptCount,
    required this.latestRevision,
    required this.headHash,
  }) : issues = List<IntegrityIssue>.unmodifiable(issues);

  bool get isValid => issues.isEmpty;

  Map<String, Object?> toJson() => <String, Object?>{
        'isValid': isValid,
        'eventCount': eventCount,
        'receiptCount': receiptCount,
        'latestRevision': latestRevision,
        'headHash': headHash,
        'issues': issues.map((e) => e.toJson()).toList(growable: false),
      };
}

@immutable
final class BackupRestoreResult {
  final int restoredEvents;
  final int restoredReceipts;
  final int latestRevision;
  final String headHash;

  const BackupRestoreResult({
    required this.restoredEvents,
    required this.restoredReceipts,
    required this.latestRevision,
    required this.headHash,
  });
}

/// Authoritative SQLite storage implementing [EventStore], [SnapshotStore], and [ReceiptStore]
/// with append-only event chain, immutable idempotency receipts, signed checkpoints,
/// synchronized materialized read tables, tamper verification, and atomic JSON backup/restore.
final class SqliteInventoryStorage implements EventStore, SnapshotStore, ReceiptStore {
  static const String backupSchemaVersion = 'inventoryos-backup-v1';
  static const String _metaChainHeadKey = 'chain_head';
  static bool _ffiInitialized = false;

  final Database _db;
  final EnvelopeSigner _verifier;
  final String dbPath;
  InventoryState _cachedState = InventoryState();
  bool _cachedStateValid = false;
  int _cachedEventCount = 0;
  bool _ftsAvailable = false;
  bool _closed = false;
  Future<void>? _writeQueue;

  Future<T> _runSerializedWrite<T>(Future<T> Function() action) {
    final prev = _writeQueue;
    final completer = Completer<void>();
    final current = completer.future;
    _writeQueue = current;

    Future<T> execute() async {
      if (prev != null) {
        try {
          await prev;
        } catch (_) {
          // Previous write failed; proceed with the next queued write.
        }
      }
      try {
        return await action();
      } finally {
        if (identical(_writeQueue, current)) {
          _writeQueue = null;
        }
        if (!completer.isCompleted) {
          completer.complete();
        }
      }
    }

    return execute();
  }

  SqliteInventoryStorage._(this._db, this._verifier, this.dbPath);

  EventStore get eventStore => this;
  SnapshotStore get snapshotStore => this;
  ReceiptStore get receiptStore => this;

  @visibleForTesting
  Database get rawDatabaseForTesting => _db;

  /// Opens a persistent SQLite database at [path].
  /// Defaults to `sqflite_common_ffi` (`databaseFactoryFfi`) for desktop/headless Dart tests;
  /// Flutter Android/iOS callers can pass `sqflite`'s native [databaseFactory].
  static Future<SqliteInventoryStorage> open({
    required String path,
    required EnvelopeSigner verifier,
    DatabaseFactory? databaseFactory,
    bool verifyOnOpen = true,
    bool strictActorMode = true,
  }) async {
    final factory = databaseFactory ?? _defaultFfiFactory();
    final db = await factory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: SqliteSchema.schemaVersion,
        singleInstance: false,
        onCreate: (db, version) async {
          for (final stmt in SqliteSchema.createStatements) {
            await db.execute(stmt);
          }
        },
        onOpen: (db) async {
          if (path != inMemoryDatabasePath) {
            await _applyPerformancePragmas(db);
          }
          for (final stmt in SqliteSchema.createStatements) {
            await db.execute(stmt);
          }
        },
      ),
    );

    final storage = SqliteInventoryStorage._(db, verifier, path);
    storage._ftsAvailable = await _tryInitFts(db);
    if (verifyOnOpen) {
      final report = await storage.verifyIntegrity(strictActorMode: strictActorMode);
      if (!report.isValid) {
        await storage.close();
        final summary = report.issues.map((i) => '${i.code}: ${i.message}').join('; ');
        throw DomainError('STORAGE_INTEGRITY_FAILED', 'SQLite integrity verification failed on open: $summary');
      }
      storage._cachedStateValid = true;
      storage._cachedEventCount = report.eventCount;
    } else {
      await storage._hydrateStateFast();
    }
    if (storage._ftsAvailable && storage._cachedState.items.isNotEmpty) {
      await storage._ensureFtsPopulated();
    }
    return storage;
  }

  static Future<void> _applyPerformancePragmas(Database db) async {
    await db.rawQuery('PRAGMA journal_mode = WAL');
    await db.execute('PRAGMA synchronous = NORMAL');
    await db.execute('PRAGMA temp_store = MEMORY');
    await db.execute('PRAGMA cache_size = -64000');
    await db.execute('PRAGMA mmap_size = 268435456');
  }

  static Future<bool> _tryInitFts(Database db) async {
    try {
      await db.execute(SqliteSchema.createCatalogFtsStatement);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<int> _queryEventCount() async {
    final rows = await _db.rawQuery('SELECT COUNT(*) AS cnt FROM events');
    if (rows.isEmpty) return 0;
    final v = rows.first['cnt'];
    return v is int ? v : 0;
  }

  Future<void> _hydrateStateFast() async {
    final snapshot = await loadLatest();
    if (snapshot != null && await snapshot.verifyIntegrity(_verifier)) {
      final latestRev = await latestRevision();
      var anchorValid = snapshot.revision >= 0 && snapshot.revision <= latestRev;
      if (anchorValid) {
        if (snapshot.revision == 0) {
          anchorValid = snapshot.headHash == HashChainConstants.genesisHash;
        } else {
          final anchorList = await readAfterRevision(snapshot.revision - 1, limit: 1);
          if (anchorList.isEmpty ||
              anchorList.first.revision != snapshot.revision ||
              anchorList.first.eventHash != snapshot.headHash ||
              !(await anchorList.first.verifyIntegrity(_verifier))) {
            anchorValid = false;
          }
        }
      }
      if (anchorValid) {
        final tail = await readAfterRevision(snapshot.revision);
        var tailValid = true;
        var expectedPrev = snapshot.headHash;
        var expectedRev = snapshot.revision + 1;
        for (final env in tail) {
          if (env.revision != expectedRev ||
              env.prevHash != expectedPrev ||
              !(await env.verifyIntegrity(_verifier))) {
            tailValid = false;
            break;
          }
          expectedPrev = env.eventHash;
          expectedRev++;
        }
        if (tailValid && expectedRev - 1 == latestRev) {
          final hydrated = InventoryState.fromSnapshotJson(snapshot.stateJson);
          for (final env in tail) {
            hydrated.apply(env);
          }
          _cachedState = hydrated;
          _cachedStateValid = true;
          _cachedEventCount = await _queryEventCount();
          return;
        }
      }
    }
    final events = await readAll();
    _cachedState = InventoryState.replay(events);
    _cachedStateValid = true;
    _cachedEventCount = events.length;
  }

  Future<void> _ensureFtsPopulated() async {
    final rows = await _db.rawQuery('SELECT COUNT(*) AS cnt FROM read_catalog_fts');
    final cnt = rows.isEmpty ? 0 : (rows.first['cnt'] as int? ?? 0);
    if (cnt > 0) return;
    await _db.transaction((txn) async {
      await _rebuildCatalogFts(txn, _cachedState);
    });
  }

  static Future<SqliteInventoryStorage> openInMemory({
    required EnvelopeSigner verifier,
    DatabaseFactory? databaseFactory,
    bool strictActorMode = true,
  }) =>
      open(
        path: inMemoryDatabasePath,
        verifier: verifier,
        databaseFactory: databaseFactory,
        verifyOnOpen: true,
        strictActorMode: strictActorMode,
      );

  static DatabaseFactory _defaultFfiFactory() {
    if (!_ffiInitialized) {
      sqfliteFfiInit();
      _ffiInitialized = true;
    }
    return databaseFactoryFfi;
  }

  void _ensureOpen() {
    assertDomain(!_closed, 'STORAGE_CLOSED', 'SqliteInventoryStorage is already closed');
  }

  Future<void> close() async {
    if (!_closed) {
      _closed = true;
      await _db.close();
    }
  }

  @override
  Future<List<EventEnvelope>> readAll() async {
    _ensureOpen();
    final rows = await _db.query('events', orderBy: 'revision ASC');
    return List<EventEnvelope>.unmodifiable(rows.map(_envelopeFromRow));
  }

  @override
  Future<List<EventEnvelope>> readAfterRevision(int sinceRevision, {int? limit}) async {
    _ensureOpen();
    final rows = await _db.query(
      'events',
      where: 'revision > ?',
      whereArgs: <Object?>[sinceRevision],
      orderBy: 'revision ASC',
      limit: limit,
    );
    return List<EventEnvelope>.unmodifiable(rows.map(_envelopeFromRow));
  }

  Future<List<EventEnvelope>> readAfterHlc(Hlc sinceHlc, {int? limit}) async {
    _ensureOpen();
    final rows = await _db.query(
      'events',
      where: 'hlc_canonical > ?',
      whereArgs: <Object?>[sinceHlc.toCanonicalString()],
      orderBy: 'hlc_canonical ASC, revision ASC',
      limit: limit,
    );
    return List<EventEnvelope>.unmodifiable(rows.map(_envelopeFromRow));
  }

  @override
  Future<int> latestRevision() async {
    _ensureOpen();
    final rows = await _db.rawQuery('SELECT MAX(revision) AS max_rev FROM events');
    if (rows.isEmpty) return 0;
    final val = rows.first['max_rev'];
    return val is int ? val : 0;
  }

  @override
  Future<String> headHash() async {
    _ensureOpen();
    final rows = await _db.query(
      'events',
      columns: <String>['event_hash'],
      orderBy: 'revision DESC',
      limit: 1,
    );
    if (rows.isEmpty) return HashChainConstants.genesisHash;
    return rows.first['event_hash'] as String;
  }

  @override
  Future<void> appendBatch(
    List<EventEnvelope> envelopes, {
    required int expectedBaseRevision,
  }) =>
      _runSerializedWrite(() async {
        _ensureOpen();
        if (envelopes.isEmpty) return;

        for (final env in envelopes) {
          final valid = await env.verifyIntegrity(_verifier);
          assertDomain(
            valid,
            'EVENT_SIGNATURE_INVALID',
            'Refusing to append event ${env.eventId}: hash or signature verification failed',
          );
        }

        final currentRev = await latestRevision();
        assertDomain(
          currentRev == expectedBaseRevision,
          'EVENT_STORE_CONCURRENCY_CONFLICT',
          'Expected revision $expectedBaseRevision but store is at $currentRev',
        );
        var expectedPrev = await headHash();
        var expectedRev = currentRev + 1;
        for (final env in envelopes) {
          assertDomain(
            env.revision == expectedRev,
            'INVALID_REVISION_SEQUENCE',
            'Expected revision $expectedRev but got ${env.revision}',
          );
          assertDomain(
            env.prevHash == expectedPrev,
            'HASH_CHAIN_BROKEN',
            'Envelope prevHash does not match current chain head',
          );
          expectedPrev = env.eventHash;
          expectedRev++;
        }

        if (!_cachedStateValid || _cachedState.revision != currentRev) {
          await _hydrateStateFast();
        }

        final touched = _TouchedEntities();
        try {
          for (final env in envelopes) {
            _recordTouchedBeforeApply(env, _cachedState, touched);
            _cachedState.apply(env);
            _recordTouchedAfterApply(env, _cachedState, touched);
          }

          final nextEventCount = _cachedEventCount + envelopes.length;
          final headMeta = await _sealChainHeadMeta(
            revision: envelopes.last.revision,
            headHash: envelopes.last.eventHash,
            eventCount: nextEventCount,
            signer: _verifier,
          );

          await _db.transaction((txn) async {
            final batch = txn.batch();
            for (final env in envelopes) {
              batch.insert(
                'events',
                _envelopeToRow(env),
                conflictAlgorithm: ConflictAlgorithm.abort,
              );
            }
            batch.insert(
              'store_meta',
              <String, Object?>{
                'key': _metaChainHeadKey,
                'value': CanonicalJson.encode(headMeta),
              },
              conflictAlgorithm: ConflictAlgorithm.replace,
            );
            _upsertTouchedMaterializedRows(batch, _cachedState, touched);
            await batch.commit(noResult: true);
          });

          _cachedEventCount = nextEventCount;
          _cachedStateValid = true;
        } catch (_) {
          // Invalidate cached state on any apply/transaction error or rollback.
          _cachedStateValid = false;
          _cachedState = InventoryState();
          rethrow;
        }
      });

  @override
  Future<OperationReceipt?> getByKey(String receiptKey) async {
    _ensureOpen();
    final rows = await _db.query(
      'operation_receipts',
      where: 'receipt_key = ?',
      whereArgs: <Object?>[receiptKey],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return _receiptFromRow(rows.first);
  }

  @override
  Future<void> saveIfAbsent(OperationReceipt receipt) async {
    _ensureOpen();
    final valid = await receipt.verifyIntegrity(_verifier);
    assertDomain(
      valid,
      'RECEIPT_SIGNATURE_INVALID',
      'Refusing to store unsigned or tampered receipt ${receipt.receiptKey}',
    );
    final existing = await getByKey(receipt.receiptKey);
    if (existing != null) {
      throw const DomainError(
        'RECEIPT_ALREADY_EXISTS',
        'Original success receipt is immutable and cannot be overwritten',
      );
    }
    await _db.insert(
      'operation_receipts',
      _receiptToRow(receipt),
      conflictAlgorithm: ConflictAlgorithm.abort,
    );
  }

  @override
  Future<List<OperationReceipt>> listAll() async {
    _ensureOpen();
    final rows = await _db.query('operation_receipts', orderBy: 'created_at ASC, receipt_key ASC');
    return List<OperationReceipt>.unmodifiable(rows.map(_receiptFromRow));
  }

  @override
  Future<void> save(SignedStateSnapshot snapshot) async {
    _ensureOpen();
    final valid = await snapshot.verifyIntegrity(_verifier);
    assertDomain(
      valid,
      'SNAPSHOT_SIGNATURE_INVALID',
      'Refusing to store tampered or unsigned checkpoint snapshot',
    );
    await _db.insert('checkpoints', <String, Object?>{
      'revision': snapshot.revision,
      'head_hash': snapshot.headHash,
      'state_hash': snapshot.stateHash,
      'created_at': snapshot.createdAt,
      'state_json': CanonicalJson.encode(snapshot.stateJson),
      'signature_json': CanonicalJson.encode(snapshot.signature.toJson()),
    });
  }

  Future<SignedStateSnapshot> createAndSaveCheckpoint({
    EnvelopeSigner? signer,
    String? createdAt,
  }) async {
    _ensureOpen();
    final currentRev = await latestRevision();
    final InventoryState state;
    if (_cachedStateValid && _cachedState.revision == currentRev) {
      state = _cachedState;
    } else {
      final events = await readAll();
      state = InventoryState.replay(events);
      _cachedState = state;
      _cachedStateValid = true;
      _cachedEventCount = events.length;
    }
    final snapshot = await state.exportSignedSnapshot(
      signer: signer ?? _verifier,
      createdAt: createdAt ?? DateTime.now().toUtc().toIso8601String(),
    );
    await save(snapshot);
    return snapshot;
  }

  @override
  Future<SignedStateSnapshot?> loadLatest() async {
    _ensureOpen();
    final rows = await _db.query('checkpoints', orderBy: 'id DESC', limit: 1);
    if (rows.isEmpty) return null;
    return _snapshotFromRow(rows.first);
  }

  Future<List<Map<String, Object?>>> queryNodes({String? parentId}) async {
    _ensureOpen();
    final rows = parentId == null
        ? await _db.query('read_nodes', orderBy: 'name ASC')
        : await _db.query(
            'read_nodes',
            where: 'parent_id = ?',
            whereArgs: <Object?>[parentId],
            orderBy: 'name ASC',
          );
    return rows.map((r) => _decodeMap(r['raw_json'] as String)).toList(growable: false);
  }

  Future<List<Map<String, Object?>>> queryItems({String? search, String? status}) async {
    _ensureOpen();
    final trimmed = search?.trim() ?? '';
    if (trimmed.isEmpty) {
      final rows = await _db.query(
        'read_items',
        where: status == null ? null : 'status = ?',
        whereArgs: status == null ? null : <Object?>[status],
        orderBy: 'id ASC',
      );
      return rows.map((r) => _decodeMap(r['raw_json'] as String)).toList(growable: false);
    }

    if (_ftsAvailable) {
      final ftsQuery = _buildFtsPrefixQuery(trimmed);
      if (ftsQuery.isNotEmpty) {
        final args = <Object?>[ftsQuery];
        final statusClause = status == null ? '' : ' AND ri.status = ?';
        if (status != null) args.add(status);
        try {
          final rows = await _db.rawQuery(
            '''
            SELECT ri.raw_json
            FROM read_catalog_fts f
            JOIN read_items ri ON ri.id = f.item_id
            WHERE read_catalog_fts MATCH ?$statusClause
            ORDER BY ri.id ASC
            ''',
            args,
          );
          if (rows.isNotEmpty) {
            return rows.map((r) => _decodeMap(r['raw_json'] as String)).toList(growable: false);
          }
        } catch (_) {
          // Fall back cleanly to parameterized infix LIKE search on any FTS5 parser error.
        }
      }
    }

    // Automatic fallback when FTS5 is unavailable or query has no indexable tokens.
    final like = '%${trimmed.toLowerCase()}%';
    final args = <Object?>[like, like, like, like, like, like];
    final statusClause = status == null ? '' : ' AND ri.status = ?';
    if (status != null) args.add(status);
    final rows = await _db.rawQuery(
      '''
      SELECT DISTINCT ri.id, ri.raw_json
      FROM read_items ri
      LEFT JOIN read_item_types rit ON rit.id = ri.type_id
      LEFT JOIN read_codes rc
        ON rc.status = 'active'
        AND ((rc.target_kind = 'item' AND rc.target_id = ri.id)
          OR (rc.target_kind = 'itemType' AND rc.target_id = ri.type_id))
      WHERE (
        LOWER(ri.id) LIKE ?
        OR LOWER(COALESCE(ri.label, '')) LIKE ?
        OR LOWER(ri.type_id) LIKE ?
        OR LOWER(COALESCE(rit.sku, '')) LIKE ?
        OR LOWER(COALESCE(rit.name, '')) LIKE ?
        OR LOWER(COALESCE(rc.value, '')) LIKE ?
      )$statusClause
      ORDER BY ri.id ASC
      ''',
      args,
    );
    return rows.map((r) => _decodeMap(r['raw_json'] as String)).toList(growable: false);
  }

  static String _buildFtsPrefixQuery(String raw) {
    final tokens = raw
        .split(RegExp(r'[\s\-_/:;,."()\[\]{}*]+'))
        .map((t) => t.trim())
        .where((t) => t.isNotEmpty)
        .toList(growable: false);
    if (tokens.isEmpty) return '';
    return tokens.map((t) => '"${t.replaceAll('"', '""')}"*').join(' ');
  }

  Future<List<Map<String, Object?>>> queryPlacements({
    String? itemId,
    String? nodeId,
    bool activeOnly = true,
  }) async {
    _ensureOpen();
    final clauses = <String>[];
    final args = <Object?>[];
    if (activeOnly) {
      clauses.add('is_active = 1');
    }
    if (itemId != null) {
      clauses.add('item_id = ?');
      args.add(itemId);
    }
    if (nodeId != null) {
      clauses.add('node_id = ?');
      args.add(nodeId);
    }
    final rows = await _db.query(
      'read_placements',
      where: clauses.isEmpty ? null : clauses.join(' AND '),
      whereArgs: args.isEmpty ? null : args,
      orderBy: 'id ASC',
    );
    return rows.map((r) => _decodeMap(r['raw_json'] as String)).toList(growable: false);
  }

  Future<List<Map<String, Object?>>> queryTasks({String? status, String? kind}) async {
    _ensureOpen();
    final clauses = <String>[];
    final args = <Object?>[];
    if (status != null) {
      clauses.add('status = ?');
      args.add(status);
    }
    if (kind != null) {
      clauses.add('kind = ?');
      args.add(kind);
    }
    final rows = await _db.query(
      'read_tasks',
      where: clauses.isEmpty ? null : clauses.join(' AND '),
      whereArgs: args.isEmpty ? null : args,
      orderBy: 'id ASC',
    );
    return rows.map((r) => _decodeMap(r['raw_json'] as String)).toList(growable: false);
  }

  Future<List<Map<String, Object?>>> queryUsers() async {
    _ensureOpen();
    final rows = await _db.query('read_users', orderBy: 'id ASC');
    return rows.map((r) => _decodeMap(r['raw_json'] as String)).toList(growable: false);
  }

  Future<List<Map<String, Object?>>> queryRoles() async {
    _ensureOpen();
    final rows = await _db.query('read_roles', orderBy: 'id ASC');
    return rows.map((r) => _decodeMap(r['raw_json'] as String)).toList(growable: false);
  }

  Future<StorageIntegrityReport> verifyIntegrity({bool strictActorMode = true}) async {
    _ensureOpen();
    final issues = <IntegrityIssue>[];

    final rawEventRows = await _db.query('events', orderBy: 'revision ASC');
    final envelopes = <EventEnvelope>[];
    for (final row in rawEventRows) {
      try {
        final env = _envelopeFromRow(row);
        if (row['revision'] != env.revision ||
            row['event_id'] != env.eventId ||
            row['event_type'] != env.eventType.wireName ||
            row['aggregate_type'] != env.aggregateType.wireName ||
            row['aggregate_id'] != env.aggregateId ||
            row['origin_device_id'] != env.originDeviceId ||
            row['actor_id'] != env.actorId ||
            row['prev_hash'] != env.prevHash ||
            row['event_hash'] != env.eventHash ||
            row['payload_json'] != CanonicalJson.encode(env.payload) ||
            row['signature_json'] != CanonicalJson.encode(env.signature.toJson())) {
          issues.add(IntegrityIssue(
            code: 'EVENT_COLUMN_TAMPERED',
            severity: IntegritySeverity.critical,
            entityType: 'eventEnvelope',
            entityId: env.eventId,
            message: 'SQLite events column does not match signed envelope_json at revision ${env.revision}',
          ));
        }
        envelopes.add(env);
      } catch (err) {
        issues.add(IntegrityIssue(
          code: 'EVENT_ROW_CORRUPTED',
          severity: IntegritySeverity.critical,
          entityType: 'eventEnvelope',
          entityId: '${row['event_id'] ?? row['revision']}',
          message: 'Failed to parse event row: $err',
        ));
      }
    }

    final rawReceiptRows = await _db.query('operation_receipts');
    final receipts = <OperationReceipt>[];
    for (final row in rawReceiptRows) {
      try {
        final receipt = _receiptFromRow(row);
        final expectedKey = CollisionResistantKey.receiptKey(
          deviceId: receipt.deviceId,
          idempotencyKey: receipt.idempotencyKey,
        );
        if (receipt.receiptKey != expectedKey) {
          issues.add(IntegrityIssue(
            code: 'RECEIPT_KEY_TAMPERED',
            severity: IntegritySeverity.critical,
            entityType: 'operationReceipt',
            entityId: receipt.receiptKey,
            message: 'Stored receipt_key does not match collision-resistant hash of deviceId+idempotencyKey',
          ));
        }
        receipts.add(receipt);
      } catch (err) {
        issues.add(IntegrityIssue(
          code: 'RECEIPT_ROW_CORRUPTED',
          severity: IntegritySeverity.critical,
          entityType: 'operationReceipt',
          entityId: '${row['receipt_key']}',
          message: 'Failed to parse receipt row: $err',
        ));
      }
    }

    SignedStateSnapshot? latestCheckpoint;
    final rawCpRows = await _db.query('checkpoints', orderBy: 'id DESC', limit: 1);
    if (rawCpRows.isNotEmpty) {
      try {
        latestCheckpoint = _snapshotFromRow(rawCpRows.first);
      } catch (err) {
        issues.add(IntegrityIssue(
          code: 'CHECKPOINT_CORRUPTED',
          severity: IntegritySeverity.critical,
          entityType: 'snapshot',
          entityId: '${rawCpRows.first['id']}',
          message: 'Failed to parse checkpoint row: $err',
        ));
      }
    }

    InventoryState replayed;
    try {
      replayed = InventoryState.replay(envelopes);
    } catch (err) {
      issues.add(IntegrityIssue(
        code: 'PROJECTION_REPLAY_FAILED',
        severity: IntegritySeverity.critical,
        entityType: 'eventLog',
        entityId: 'replay',
        message: 'Replaying event log failed: $err',
      ));
      replayed = InventoryState();
    }

    final coreIssues = await IntegrityValidator.validate(
      eventLog: envelopes,
      state: replayed,
      verifier: _verifier,
      snapshot: latestCheckpoint,
      receipts: receipts,
      strictActorMode: strictActorMode,
    );
    issues.addAll(coreIssues);

    final actualRev = envelopes.isEmpty ? 0 : envelopes.last.revision;
    final actualHead = envelopes.isEmpty ? HashChainConstants.genesisHash : envelopes.last.eventHash;
    final metaRows = await _db.query(
      'store_meta',
      where: 'key = ?',
      whereArgs: <Object?>[_metaChainHeadKey],
      limit: 1,
    );
    if (metaRows.isNotEmpty) {
      try {
        final metaMap = _decodeMap(metaRows.first['value'] as String);
        final sig = EnvelopeSignature.fromJson(_castMap(metaMap['signature']));
        final body = <String, Object?>{
          'revision': metaMap['revision'],
          'headHash': metaMap['headHash'],
          'eventCount': metaMap['eventCount'],
        };
        final sigOk = await _verifier.verify(CanonicalJson.sha256Hex(body), sig);
        if (!sigOk) {
          issues.add(const IntegrityIssue(
            code: 'CHAIN_META_TAMPERED',
            severity: IntegritySeverity.critical,
            entityType: 'storeMeta',
            entityId: _metaChainHeadKey,
            message: 'Signed chain_head metadata failed signature verification',
          ));
        } else if (metaMap['revision'] != actualRev ||
            metaMap['headHash'] != actualHead ||
            metaMap['eventCount'] != envelopes.length) {
          issues.add(IntegrityIssue(
            code: 'EVENT_TAIL_DELETION_DETECTED',
            severity: IntegritySeverity.critical,
            entityType: 'storeMeta',
            entityId: _metaChainHeadKey,
            message:
                'Chain metadata expects rev=${metaMap['revision']} count=${metaMap['eventCount']} head=${metaMap['headHash']} '
                'but events table has rev=$actualRev count=${envelopes.length} head=$actualHead',
          ));
        }
      } catch (err) {
        issues.add(IntegrityIssue(
          code: 'CHAIN_META_CORRUPTED',
          severity: IntegritySeverity.critical,
          entityType: 'storeMeta',
          entityId: _metaChainHeadKey,
          message: 'Corrupted chain_head metadata: $err',
        ));
      }
    } else if (envelopes.isNotEmpty) {
      issues.add(const IntegrityIssue(
        code: 'CHAIN_META_MISSING',
        severity: IntegritySeverity.critical,
        entityType: 'storeMeta',
        entityId: _metaChainHeadKey,
        message: 'Events exist without signed chain_head metadata',
      ));
    }

    await _verifyMaterializedTables(replayed, issues);

    if (issues.isEmpty) {
      _cachedState = replayed;
      _cachedStateValid = true;
      _cachedEventCount = envelopes.length;
    }

    return StorageIntegrityReport(
      issues: issues,
      eventCount: envelopes.length,
      receiptCount: receipts.length,
      latestRevision: actualRev,
      headHash: actualHead,
    );
  }

  Future<String> exportBackup({
    EnvelopeSigner? signer,
    String? exportedAt,
  }) async {
    _ensureOpen();
    final activeSigner = signer ?? _verifier;
    final report = await verifyIntegrity(strictActorMode: false);
    assertDomain(
      report.isValid,
      'CANNOT_EXPORT_TAMPERED_STORAGE',
      'Refusing to export backup from database with integrity errors',
    );

    final events = await readAll();
    final receipts = await listAll();
    final ts = exportedAt ?? DateTime.now().toUtc().toIso8601String();
    final state = InventoryState.replay(events);
    final snapshot = await state.exportSignedSnapshot(signer: activeSigner, createdAt: ts);

    final body = <String, Object?>{
      'schemaVersion': backupSchemaVersion,
      'exportedAt': ts,
      'latestRevision': events.isEmpty ? 0 : events.last.revision,
      'headHash': events.isEmpty ? HashChainConstants.genesisHash : events.last.eventHash,
      'eventCount': events.length,
      'events': events.map((e) => e.toJson()).toList(growable: false),
      'receipts': receipts.map((r) => r.toJson()).toList(growable: false),
      'snapshot': <String, Object?>{
        'revision': snapshot.revision,
        'headHash': snapshot.headHash,
        'stateHash': snapshot.stateHash,
        'createdAt': snapshot.createdAt,
        'stateJson': snapshot.stateJson,
        'signature': snapshot.signature.toJson(),
      },
    };
    final backupHash = CanonicalJson.sha256Hex(body);
    final signature = await activeSigner.sign(backupHash);

    return const JsonEncoder.withIndent('  ').convert(<String, Object?>{
      ...body,
      'backupHash': backupHash,
      'signature': signature.toJson(),
    });
  }

  Future<BackupRestoreResult> restoreBackup(
    String backupJson, {
    EnvelopeSigner? verifier,
    bool strictActorMode = true,
  }) async {
    _ensureOpen();
    final activeVerifier = verifier ?? _verifier;

    final Map<String, Object?> parsed;
    try {
      final decoded = jsonDecode(backupJson);
      if (decoded is! Map<Object?, Object?>) {
        throw const FormatException('Backup root must be a JSON object');
      }
      parsed = _castMap(decoded);
    } catch (err) {
      throw DomainError('INVALID_BACKUP_JSON', 'Malformed backup JSON: $err');
    }

    if (parsed['schemaVersion'] != backupSchemaVersion) {
      throw DomainError(
        'UNSUPPORTED_BACKUP_SCHEMA',
        'Expected $backupSchemaVersion but got ${parsed['schemaVersion']}',
      );
    }

    final backupHash = parsed['backupHash'];
    final sigRaw = parsed['signature'];
    if (backupHash is! String || sigRaw is! Map<Object?, Object?>) {
      throw const DomainError('INVALID_BACKUP_SIGNATURE', 'Backup is missing backupHash or signature');
    }

    final body = <String, Object?>{
      'schemaVersion': parsed['schemaVersion'],
      'exportedAt': parsed['exportedAt'],
      'latestRevision': parsed['latestRevision'],
      'headHash': parsed['headHash'],
      'eventCount': parsed['eventCount'],
      'events': parsed['events'],
      'receipts': parsed['receipts'],
      'snapshot': parsed['snapshot'],
    };
    final recomputedHash = CanonicalJson.sha256Hex(body);
    if (recomputedHash != backupHash) {
      throw const DomainError('BACKUP_TAMPERED', 'Backup payload hash mismatch (file was modified)');
    }
    final signature = EnvelopeSignature.fromJson(_castMap(sigRaw));
    final sigValid = await activeVerifier.verify(backupHash, signature);
    if (!sigValid) {
      throw const DomainError('BACKUP_SIGNATURE_INVALID', 'Backup cryptographic signature verification failed');
    }

    final rawEvents = parsed['events'];
    final rawReceipts = parsed['receipts'];
    if (rawEvents is! List<Object?> || rawReceipts is! List<Object?>) {
      throw const DomainError('INVALID_BACKUP_STRUCTURE', 'Backup events and receipts must be lists');
    }

    final events = <EventEnvelope>[];
    for (final item in rawEvents) {
      if (item is! Map<Object?, Object?>) {
        throw const DomainError('INVALID_BACKUP_EVENT', 'Backup event item is not a JSON object');
      }
      events.add(EventEnvelope.fromJson(_castMap(item)));
    }

    final receipts = <OperationReceipt>[];
    for (final item in rawReceipts) {
      if (item is! Map<Object?, Object?>) {
        throw const DomainError('INVALID_BACKUP_RECEIPT', 'Backup receipt item is not a JSON object');
      }
      receipts.add(_receiptFromJson(_castMap(item)));
    }

    SignedStateSnapshot? snapshot;
    final rawSnap = parsed['snapshot'];
    if (rawSnap != null) {
      if (rawSnap is! Map<Object?, Object?>) {
        throw const DomainError('INVALID_BACKUP_SNAPSHOT', 'Backup snapshot must be a JSON object');
      }
      snapshot = _snapshotFromJson(_castMap(rawSnap));
    }

    final expectedRev = events.isEmpty ? 0 : events.last.revision;
    final expectedHead = events.isEmpty ? HashChainConstants.genesisHash : events.last.eventHash;
    if (parsed['eventCount'] != events.length ||
        parsed['latestRevision'] != expectedRev ||
        parsed['headHash'] != expectedHead) {
      throw const DomainError('BACKUP_METADATA_MISMATCH', 'Backup header counts/hashes do not match events');
    }

    final replayed = InventoryState.replay(events);
    final issues = await IntegrityValidator.validate(
      eventLog: events,
      state: replayed,
      verifier: activeVerifier,
      snapshot: snapshot,
      receipts: receipts,
      strictActorMode: strictActorMode,
    );
    if (issues.isNotEmpty) {
      final summary = issues.map((i) => '${i.code}: ${i.message}').join('; ');
      throw DomainError('BACKUP_INTEGRITY_FAILED', 'Backup failed pre-restore integrity check: $summary');
    }

    final headMeta = await _sealChainHeadMeta(
      revision: expectedRev,
      headHash: expectedHead,
      eventCount: events.length,
      signer: activeVerifier,
    );

    await _db.transaction((txn) async {
      await txn.delete('events');
      await txn.delete('operation_receipts');
      await txn.delete('checkpoints');
      await txn.delete('store_meta');
      for (final table in SqliteSchema.materializedTables) {
        await txn.delete(table);
      }

      for (final env in events) {
        await txn.insert('events', _envelopeToRow(env), conflictAlgorithm: ConflictAlgorithm.abort);
      }
      for (final r in receipts) {
        await txn.insert('operation_receipts', _receiptToRow(r), conflictAlgorithm: ConflictAlgorithm.abort);
      }
      if (snapshot != null) {
        await txn.insert('checkpoints', <String, Object?>{
          'revision': snapshot.revision,
          'head_hash': snapshot.headHash,
          'state_hash': snapshot.stateHash,
          'created_at': snapshot.createdAt,
          'state_json': CanonicalJson.encode(snapshot.stateJson),
          'signature_json': CanonicalJson.encode(snapshot.signature.toJson()),
        });
      }
      await _writeChainHeadMeta(txn, headMeta);
      await _syncMaterializedTables(txn, replayed);
    });

    _cachedState = replayed;
    _cachedStateValid = true;
    _cachedEventCount = events.length;

    final postReport = await verifyIntegrity(strictActorMode: strictActorMode);
    assertDomain(
      postReport.isValid,
      'POST_RESTORE_INTEGRITY_FAILED',
      'Database failed post-restore integrity verification',
    );

    return BackupRestoreResult(
      restoredEvents: events.length,
      restoredReceipts: receipts.length,
      latestRevision: expectedRev,
      headHash: expectedHead,
    );
  }

  InventoryState get cachedProjection => _cachedState;

  Future<Map<String, Object?>> _sealChainHeadMeta({
    required int revision,
    required String headHash,
    required int eventCount,
    required EnvelopeSigner signer,
  }) async {
    final body = <String, Object?>{
      'revision': revision,
      'headHash': headHash,
      'eventCount': eventCount,
    };
    final sig = await signer.sign(CanonicalJson.sha256Hex(body));
    return <String, Object?>{
      ...body,
      'signature': sig.toJson(),
    };
  }

  Future<void> _writeChainHeadMeta(DatabaseExecutor txn, Map<String, Object?> meta) async {
    await txn.insert(
      'store_meta',
      <String, Object?>{
        'key': _metaChainHeadKey,
        'value': CanonicalJson.encode(meta),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  void _recordTouchedBeforeApply(EventEnvelope env, InventoryState state, _TouchedEntities touched) {
    final p = env.payload;
    switch (env.eventType) {
      case DomainEventType.entityRestored:
        final entry = state.trash[env.aggregateId];
        if (entry != null) {
          touched.trash.add(entry.id);
          if (entry.entityType == 'item') {
            touched.items.add(entry.entityId);
            touched.ftsItems.add(entry.entityId);
          } else if (entry.entityType == 'node') {
            touched.nodes.add(entry.entityId);
          }
        }
      case DomainEventType.codeRevoked:
        final existing = state.codes[env.aggregateId];
        if (existing != null) {
          touched.codes.add(existing.id);
          if (existing.target.kind == ObjectCodeTargetKind.item) {
            touched.ftsItems.add(existing.target.id);
          } else if (existing.target.kind == ObjectCodeTargetKind.itemType) {
            touched.ftsItemTypes.add(existing.target.id);
          }
        }
      case DomainEventType.saleCompleted:
        final sale = state.posSales[env.aggregateId];
        if (sale != null) {
          touched.posSales.add(sale.id);
          touched.posShifts.add(sale.shiftId);
        }
      case DomainEventType.refundProcessed:
        final saleId = p['saleId'] as String?;
        final shiftId = p['shiftId'] as String?;
        if (saleId != null) touched.posSales.add(saleId);
        if (shiftId != null) touched.posShifts.add(shiftId);
      default:
        break;
    }
  }

  void _recordTouchedAfterApply(EventEnvelope env, InventoryState state, _TouchedEntities touched) {
    final p = env.payload;
    switch (env.eventType) {
      case DomainEventType.roleCreated:
        touched.roles.add(env.aggregateId);
      case DomainEventType.userCreated:
      case DomainEventType.userRoleAssigned:
      case DomainEventType.userSuspended:
      case DomainEventType.userActivated:
        touched.users.add(env.aggregateId);
      case DomainEventType.nodeCreated:
        touched.nodes.add(env.aggregateId);
      case DomainEventType.itemTypeCreated:
        touched.itemTypes.add(env.aggregateId);
        touched.ftsItemTypes.add(env.aggregateId);
      case DomainEventType.itemCreated:
      case DomainEventType.itemLost:
        touched.items.add(env.aggregateId);
        touched.ftsItems.add(env.aggregateId);
      case DomainEventType.itemPlaced:
        touched.placements.add(p['placementId'] as String);
        touched.items.add(env.aggregateId);
      case DomainEventType.itemMoved:
        touched.placements.add(p['closedPlacementId'] as String);
        final remId = p['remainingPlacementId'] as String?;
        if (remId != null) touched.placements.add(remId);
        final mergedId = p['mergedClosedPlacementId'] as String?;
        if (mergedId != null) touched.placements.add(mergedId);
        touched.placements.add(p['newPlacementId'] as String);
        touched.items.add(env.aggregateId);
      case DomainEventType.itemReceived:
        final closedId = p['closedPlacementId'] as String?;
        if (closedId != null) touched.placements.add(closedId);
        touched.placements.add(p['newPlacementId'] as String);
        touched.items.add(env.aggregateId);
      case DomainEventType.itemConsumed:
        touched.placements.add(p['closedPlacementId'] as String);
        final remId = p['remainingPlacementId'] as String?;
        if (remId != null) touched.placements.add(remId);
        touched.items.add(env.aggregateId);
      case DomainEventType.itemAdjusted:
        touched.placements.add(p['closedPlacementId'] as String);
        final adjId = p['adjustedPlacementId'] as String?;
        if (adjId != null) touched.placements.add(adjId);
        touched.items.add(env.aggregateId);
      case DomainEventType.itemReserved:
        touched.reservations.add(env.aggregateId);
        touched.items.add(p['itemId'] as String);
      case DomainEventType.reservationReleased:
      case DomainEventType.reservationFulfilled:
        touched.reservations.add(env.aggregateId);
      case DomainEventType.codeAssigned:
        touched.codes.add(env.aggregateId);
        final c = state.codes[env.aggregateId];
        if (c != null) {
          if (c.target.kind == ObjectCodeTargetKind.item) {
            touched.ftsItems.add(c.target.id);
          } else if (c.target.kind == ObjectCodeTargetKind.itemType) {
            touched.ftsItemTypes.add(c.target.id);
          }
        }
      case DomainEventType.codeRevoked:
        touched.codes.add(env.aggregateId);
      case DomainEventType.taskCreated:
      case DomainEventType.taskResolved:
      case DomainEventType.taskDismissed:
        touched.tasks.add(env.aggregateId);
      case DomainEventType.entitySoftDeleted:
        touched.trash.add(env.aggregateId);
        final et = p['entityType'] as String;
        final eid = p['entityId'] as String;
        if (et == 'item') {
          touched.items.add(eid);
          touched.ftsItems.add(eid);
        } else if (et == 'node') {
          touched.nodes.add(eid);
        }
      case DomainEventType.entityRestored:
        touched.trash.add(env.aggregateId);
      case DomainEventType.shiftOpened:
      case DomainEventType.shiftClosed:
        touched.posShifts.add(env.aggregateId);
      case DomainEventType.saleCreated:
      case DomainEventType.saleItemAdded:
      case DomainEventType.saleItemRemoved:
      case DomainEventType.saleVoided:
        touched.posSales.add(env.aggregateId);
      case DomainEventType.saleCompleted:
        touched.posSales.add(env.aggregateId);
        final sale = state.posSales[env.aggregateId];
        if (sale != null) touched.posShifts.add(sale.shiftId);
      case DomainEventType.refundProcessed:
        touched.posSales.add(p['saleId'] as String);
        touched.posShifts.add(p['shiftId'] as String);
      default:
        break;
    }
  }

  void _upsertTouchedMaterializedRows(
    Batch batch,
    InventoryState state,
    _TouchedEntities touched,
  ) {
    for (final id in touched.roles) {
      final r = state.roles[id];
      if (r == null) continue;
      batch.insert(
        'read_roles',
        <String, Object?>{
          'id': r.id,
          'name': r.name,
          'permissions_json': CanonicalJson.encode(r.permissions),
          'version': r.version,
          'raw_json': CanonicalJson.encode(r.toJson()),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    for (final id in touched.users) {
      final u = state.users[id];
      if (u == null) continue;
      batch.insert(
        'read_users',
        <String, Object?>{
          'id': u.id,
          'display_name': u.displayName,
          'status': u.status.name,
          'role_ids_json': CanonicalJson.encode(u.roleIds),
          'version': u.version,
          'raw_json': CanonicalJson.encode(u.toJson()),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    for (final id in touched.nodes) {
      final n = state.nodes[id];
      if (n == null) continue;
      batch.insert(
        'read_nodes',
        <String, Object?>{
          'id': n.id,
          'name': n.name,
          'kind': n.kind.name,
          'parent_id': n.parentId,
          'version': n.version,
          'raw_json': CanonicalJson.encode(n.toJson()),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    for (final id in touched.itemTypes) {
      final it = state.itemTypes[id];
      if (it == null) continue;
      batch.insert(
        'read_item_types',
        <String, Object?>{
          'id': it.id,
          'sku': it.sku,
          'name': it.name,
          'tracking_mode': it.trackingMode.name,
          'unit': it.unit,
          'version': it.version,
          'raw_json': CanonicalJson.encode(it.toJson()),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    for (final id in touched.items) {
      final item = state.items[id];
      if (item == null) continue;
      batch.insert(
        'read_items',
        <String, Object?>{
          'id': item.id,
          'type_id': item.typeId,
          'quantity': item.quantity,
          'status': item.status.name,
          'label': item.label,
          'version': item.version,
          'raw_json': CanonicalJson.encode(item.toJson()),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    for (final id in touched.placements) {
      final pl = state.placements[id];
      if (pl == null) continue;
      batch.insert(
        'read_placements',
        <String, Object?>{
          'id': pl.id,
          'item_id': pl.itemId,
          'node_id': pl.nodeId,
          'quantity': pl.quantity,
          'is_active': pl.isActive ? 1 : 0,
          'version': pl.version,
          'raw_json': CanonicalJson.encode(pl.toJson()),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    for (final id in touched.reservations) {
      final res = state.reservations[id];
      if (res == null) continue;
      batch.insert(
        'read_reservations',
        <String, Object?>{
          'id': res.id,
          'item_id': res.itemId,
          'node_id': res.nodeId,
          'quantity': res.quantity,
          'status': res.status.name,
          'version': res.version,
          'raw_json': CanonicalJson.encode(res.toJson()),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    for (final id in touched.codes) {
      final c = state.codes[id];
      if (c == null) continue;
      batch.insert(
        'read_codes',
        <String, Object?>{
          'id': c.id,
          'value': c.value,
          'kind': c.kind.name,
          'target_kind': c.target.kind.name,
          'target_id': c.target.id,
          'status': c.status.name,
          'version': c.version,
          'raw_json': CanonicalJson.encode(c.toJson()),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    for (final id in touched.tasks) {
      final t = state.tasks[id];
      if (t == null) continue;
      batch.insert(
        'read_tasks',
        <String, Object?>{
          'id': t.id,
          'kind': t.kind.wireName,
          'severity': t.severity.name,
          'status': t.status.name,
          'title': t.title,
          'related_item_id': t.relatedItemId,
          'related_node_id': t.relatedNodeId,
          'version': t.version,
          'raw_json': CanonicalJson.encode(t.toJson()),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    for (final id in touched.trash) {
      final tr = state.trash[id];
      if (tr == null) continue;
      batch.insert(
        'read_trash',
        <String, Object?>{
          'id': tr.id,
          'entity_type': tr.entityType,
          'entity_id': tr.entityId,
          'restored': tr.restored ? 1 : 0,
          'raw_json': CanonicalJson.encode(tr.toJson()),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    for (final id in touched.posShifts) {
      final sh = state.posShifts[id];
      if (sh == null) continue;
      batch.insert(
        'read_pos_shifts',
        <String, Object?>{
          'id': sh.id,
          'opened_by': sh.openedBy,
          'status': sh.status.name,
          'version': sh.version,
          'raw_json': CanonicalJson.encode(sh.toJson()),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    for (final id in touched.posSales) {
      final sa = state.posSales[id];
      if (sa == null) continue;
      batch.insert(
        'read_pos_sales',
        <String, Object?>{
          'id': sa.id,
          'shift_id': sa.shiftId,
          'status': sa.status.name,
          'total_minor': sa.totalMinor,
          'version': sa.version,
          'raw_json': CanonicalJson.encode(sa.toJson()),
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }

    if (_ftsAvailable && (touched.ftsItems.isNotEmpty || touched.ftsItemTypes.isNotEmpty)) {
      final targetItemIds = <String>{...touched.ftsItems};
      if (touched.ftsItemTypes.isNotEmpty) {
        for (final item in state.items.values) {
          if (touched.ftsItemTypes.contains(item.typeId)) {
            targetItemIds.add(item.id);
          }
        }
      }
      if (targetItemIds.isNotEmpty) {
        final barcodesByItem = <String, List<String>>{};
        final barcodesByType = <String, List<String>>{};
        for (final c in state.codes.values) {
          if (c.status != ObjectCodeStatus.active) continue;
          if (c.target.kind == ObjectCodeTargetKind.item && targetItemIds.contains(c.target.id)) {
            (barcodesByItem[c.target.id] ??= <String>[]).add(c.value);
          } else if (c.target.kind == ObjectCodeTargetKind.itemType) {
            (barcodesByType[c.target.id] ??= <String>[]).add(c.value);
          }
        }
        for (final itemId in targetItemIds) {
          batch.delete('read_catalog_fts', where: 'item_id = ?', whereArgs: <Object?>[itemId]);
          final item = state.items[itemId];
          if (item == null) continue;
          final it = state.itemTypes[item.typeId];
          final codes = <String>[
            ...?barcodesByItem[item.id],
            ...?barcodesByType[item.typeId],
          ];
          batch.insert('read_catalog_fts', <String, Object?>{
            'item_id': item.id,
            'type_id': item.typeId,
            'sku': it?.sku ?? '',
            'type_name': it?.name ?? '',
            'label': item.label ?? '',
            'barcodes': codes.join(' '),
          });
        }
      }
    }
  }

  Future<void> _rebuildCatalogFts(DatabaseExecutor txn, InventoryState state) async {
    if (!_ftsAvailable) return;
    final barcodesByItem = <String, List<String>>{};
    final barcodesByType = <String, List<String>>{};
    for (final c in state.codes.values) {
      if (c.status != ObjectCodeStatus.active) continue;
      if (c.target.kind == ObjectCodeTargetKind.item) {
        (barcodesByItem[c.target.id] ??= <String>[]).add(c.value);
      } else if (c.target.kind == ObjectCodeTargetKind.itemType) {
        (barcodesByType[c.target.id] ??= <String>[]).add(c.value);
      }
    }
    final batch = txn.batch();
    batch.delete('read_catalog_fts');
    for (final item in state.items.values) {
      final it = state.itemTypes[item.typeId];
      final codes = <String>[
        ...?barcodesByItem[item.id],
        ...?barcodesByType[item.typeId],
      ];
      batch.insert('read_catalog_fts', <String, Object?>{
        'item_id': item.id,
        'type_id': item.typeId,
        'sku': it?.sku ?? '',
        'type_name': it?.name ?? '',
        'label': item.label ?? '',
        'barcodes': codes.join(' '),
      });
    }
    await batch.commit(noResult: true);
  }

  Future<void> _syncMaterializedTables(DatabaseExecutor txn, InventoryState state) async {
    final batch = txn.batch();
    for (final table in SqliteSchema.materializedTables) {
      batch.delete(table);
    }

    for (final r in state.roles.values) {
      batch.insert('read_roles', <String, Object?>{
        'id': r.id,
        'name': r.name,
        'permissions_json': CanonicalJson.encode(r.permissions),
        'version': r.version,
        'raw_json': CanonicalJson.encode(r.toJson()),
      });
    }
    for (final u in state.users.values) {
      batch.insert('read_users', <String, Object?>{
        'id': u.id,
        'display_name': u.displayName,
        'status': u.status.name,
        'role_ids_json': CanonicalJson.encode(u.roleIds),
        'version': u.version,
        'raw_json': CanonicalJson.encode(u.toJson()),
      });
    }
    for (final n in state.nodes.values) {
      batch.insert('read_nodes', <String, Object?>{
        'id': n.id,
        'name': n.name,
        'kind': n.kind.name,
        'parent_id': n.parentId,
        'version': n.version,
        'raw_json': CanonicalJson.encode(n.toJson()),
      });
    }
    for (final it in state.itemTypes.values) {
      batch.insert('read_item_types', <String, Object?>{
        'id': it.id,
        'sku': it.sku,
        'name': it.name,
        'tracking_mode': it.trackingMode.name,
        'unit': it.unit,
        'version': it.version,
        'raw_json': CanonicalJson.encode(it.toJson()),
      });
    }
    for (final item in state.items.values) {
      batch.insert('read_items', <String, Object?>{
        'id': item.id,
        'type_id': item.typeId,
        'quantity': item.quantity,
        'status': item.status.name,
        'label': item.label,
        'version': item.version,
        'raw_json': CanonicalJson.encode(item.toJson()),
      });
    }
    for (final pl in state.placements.values) {
      batch.insert('read_placements', <String, Object?>{
        'id': pl.id,
        'item_id': pl.itemId,
        'node_id': pl.nodeId,
        'quantity': pl.quantity,
        'is_active': pl.isActive ? 1 : 0,
        'version': pl.version,
        'raw_json': CanonicalJson.encode(pl.toJson()),
      });
    }
    for (final res in state.reservations.values) {
      batch.insert('read_reservations', <String, Object?>{
        'id': res.id,
        'item_id': res.itemId,
        'node_id': res.nodeId,
        'quantity': res.quantity,
        'status': res.status.name,
        'version': res.version,
        'raw_json': CanonicalJson.encode(res.toJson()),
      });
    }
    for (final c in state.codes.values) {
      batch.insert('read_codes', <String, Object?>{
        'id': c.id,
        'value': c.value,
        'kind': c.kind.name,
        'target_kind': c.target.kind.name,
        'target_id': c.target.id,
        'status': c.status.name,
        'version': c.version,
        'raw_json': CanonicalJson.encode(c.toJson()),
      });
    }
    for (final t in state.tasks.values) {
      batch.insert('read_tasks', <String, Object?>{
        'id': t.id,
        'kind': t.kind.wireName,
        'severity': t.severity.name,
        'status': t.status.name,
        'title': t.title,
        'related_item_id': t.relatedItemId,
        'related_node_id': t.relatedNodeId,
        'version': t.version,
        'raw_json': CanonicalJson.encode(t.toJson()),
      });
    }
    for (final tr in state.trash.values) {
      batch.insert('read_trash', <String, Object?>{
        'id': tr.id,
        'entity_type': tr.entityType,
        'entity_id': tr.entityId,
        'restored': tr.restored ? 1 : 0,
        'raw_json': CanonicalJson.encode(tr.toJson()),
      });
    }
    for (final sh in state.posShifts.values) {
      batch.insert('read_pos_shifts', <String, Object?>{
        'id': sh.id,
        'opened_by': sh.openedBy,
        'status': sh.status.name,
        'version': sh.version,
        'raw_json': CanonicalJson.encode(sh.toJson()),
      });
    }
    for (final sa in state.posSales.values) {
      batch.insert('read_pos_sales', <String, Object?>{
        'id': sa.id,
        'shift_id': sa.shiftId,
        'status': sa.status.name,
        'total_minor': sa.totalMinor,
        'version': sa.version,
        'raw_json': CanonicalJson.encode(sa.toJson()),
      });
    }
    await batch.commit(noResult: true);
    await _rebuildCatalogFts(txn, state);
  }

  Future<void> _verifyMaterializedTables(
    InventoryState expected,
    List<IntegrityIssue> issues,
  ) async {
    Future<void> checkTable(
      String table,
      Map<String, Map<String, Object?>> expectedRows,
    ) async {
      final actualRows = await _db.query(table);
      if (actualRows.length != expectedRows.length) {
        issues.add(IntegrityIssue(
          code: 'MATERIALIZED_VIEW_TAMPERED',
          severity: IntegritySeverity.critical,
          entityType: table,
          entityId: table,
          message:
              'Materialized table $table has ${actualRows.length} rows but authoritative replay expects ${expectedRows.length}',
        ));
        return;
      }
      for (final row in actualRows) {
        final id = row['id'] as String?;
        final exp = id == null ? null : expectedRows[id];
        if (exp == null) {
          issues.add(IntegrityIssue(
            code: 'MATERIALIZED_VIEW_TAMPERED',
            severity: IntegritySeverity.critical,
            entityType: table,
            entityId: '$id',
            message: 'Unexpected row $id in materialized table $table',
          ));
          continue;
        }
        for (final entry in exp.entries) {
          final actualVal = row[entry.key];
          final expVal = entry.value;
          final equal = (actualVal is num && expVal is num)
              ? actualVal.toDouble() == expVal.toDouble()
              : actualVal == expVal;
          if (!equal) {
            issues.add(IntegrityIssue(
              code: 'MATERIALIZED_VIEW_TAMPERED',
              severity: IntegritySeverity.critical,
              entityType: table,
              entityId: id!,
              message: 'Column ${entry.key} in $table[$id] diverged from authoritative event log',
            ));
            break;
          }
        }
      }
    }

    await checkTable('read_roles', <String, Map<String, Object?>>{
      for (final r in expected.roles.values)
        r.id: <String, Object?>{
          'name': r.name,
          'permissions_json': CanonicalJson.encode(r.permissions),
          'version': r.version,
          'raw_json': CanonicalJson.encode(r.toJson()),
        },
    });
    await checkTable('read_users', <String, Map<String, Object?>>{
      for (final u in expected.users.values)
        u.id: <String, Object?>{
          'display_name': u.displayName,
          'status': u.status.name,
          'role_ids_json': CanonicalJson.encode(u.roleIds),
          'version': u.version,
          'raw_json': CanonicalJson.encode(u.toJson()),
        },
    });
    await checkTable('read_nodes', <String, Map<String, Object?>>{
      for (final n in expected.nodes.values)
        n.id: <String, Object?>{
          'name': n.name,
          'kind': n.kind.name,
          'parent_id': n.parentId,
          'version': n.version,
          'raw_json': CanonicalJson.encode(n.toJson()),
        },
    });
    await checkTable('read_items', <String, Map<String, Object?>>{
      for (final i in expected.items.values)
        i.id: <String, Object?>{
          'type_id': i.typeId,
          'quantity': i.quantity,
          'status': i.status.name,
          'label': i.label,
          'version': i.version,
          'raw_json': CanonicalJson.encode(i.toJson()),
        },
    });
    await checkTable('read_placements', <String, Map<String, Object?>>{
      for (final p in expected.placements.values)
        p.id: <String, Object?>{
          'item_id': p.itemId,
          'node_id': p.nodeId,
          'quantity': p.quantity,
          'is_active': p.isActive ? 1 : 0,
          'version': p.version,
          'raw_json': CanonicalJson.encode(p.toJson()),
        },
    });
    await checkTable('read_tasks', <String, Map<String, Object?>>{
      for (final t in expected.tasks.values)
        t.id: <String, Object?>{
          'kind': t.kind.wireName,
          'severity': t.severity.name,
          'status': t.status.name,
          'title': t.title,
          'related_item_id': t.relatedItemId,
          'related_node_id': t.relatedNodeId,
          'version': t.version,
          'raw_json': CanonicalJson.encode(t.toJson()),
        },
    });
    await checkTable('read_item_types', <String, Map<String, Object?>>{
      for (final it in expected.itemTypes.values)
        it.id: <String, Object?>{
          'sku': it.sku,
          'name': it.name,
          'tracking_mode': it.trackingMode.name,
          'unit': it.unit,
          'version': it.version,
          'raw_json': CanonicalJson.encode(it.toJson()),
        },
    });
    await checkTable('read_reservations', <String, Map<String, Object?>>{
      for (final res in expected.reservations.values)
        res.id: <String, Object?>{
          'item_id': res.itemId,
          'node_id': res.nodeId,
          'quantity': res.quantity,
          'status': res.status.name,
          'version': res.version,
          'raw_json': CanonicalJson.encode(res.toJson()),
        },
    });
    await checkTable('read_codes', <String, Map<String, Object?>>{
      for (final c in expected.codes.values)
        c.id: <String, Object?>{
          'value': c.value,
          'kind': c.kind.name,
          'target_kind': c.target.kind.name,
          'target_id': c.target.id,
          'status': c.status.name,
          'version': c.version,
          'raw_json': CanonicalJson.encode(c.toJson()),
        },
    });
    await checkTable('read_trash', <String, Map<String, Object?>>{
      for (final tr in expected.trash.values)
        tr.id: <String, Object?>{
          'entity_type': tr.entityType,
          'entity_id': tr.entityId,
          'restored': tr.restored ? 1 : 0,
          'raw_json': CanonicalJson.encode(tr.toJson()),
        },
    });
    await checkTable('read_pos_shifts', <String, Map<String, Object?>>{
      for (final sh in expected.posShifts.values)
        sh.id: <String, Object?>{
          'opened_by': sh.openedBy,
          'status': sh.status.name,
          'version': sh.version,
          'raw_json': CanonicalJson.encode(sh.toJson()),
        },
    });
    await checkTable('read_pos_sales', <String, Map<String, Object?>>{
      for (final sa in expected.posSales.values)
        sa.id: <String, Object?>{
          'shift_id': sa.shiftId,
          'status': sa.status.name,
          'total_minor': sa.totalMinor,
          'version': sa.version,
          'raw_json': CanonicalJson.encode(sa.toJson()),
        },
    });
    if (_ftsAvailable) {
      final ftsRows = await _db.rawQuery('SELECT COUNT(*) AS cnt FROM read_catalog_fts');
      final ftsCount = ftsRows.isEmpty ? 0 : (ftsRows.first['cnt'] as int? ?? 0);
      if (ftsCount != expected.items.length) {
        issues.add(IntegrityIssue(
          code: 'MATERIALIZED_VIEW_TAMPERED',
          severity: IntegritySeverity.critical,
          entityType: 'read_catalog_fts',
          entityId: 'read_catalog_fts',
          message:
              'FTS5 table read_catalog_fts has $ftsCount rows but authoritative replay expects ${expected.items.length}',
        ));
      }
    }
  }

  static Map<String, Object?> _envelopeToRow(EventEnvelope env) => <String, Object?>{
        'revision': env.revision,
        'event_id': env.eventId,
        'schema_version': env.schemaVersion,
        'event_type': env.eventType.wireName,
        'aggregate_type': env.aggregateType.wireName,
        'aggregate_id': env.aggregateId,
        'hlc_canonical': env.hlc.toCanonicalString(),
        'hlc_json': CanonicalJson.encode(env.hlc.toJson()),
        'occurred_at': env.occurredAt,
        'origin_device_id': env.originDeviceId,
        'actor_id': env.actorId,
        'bootstrap_mode': env.bootstrapMode ? 1 : 0,
        'causal_transaction_id': env.causalTransactionId,
        'base_revision': env.baseRevision,
        'entity_version': env.entityVersion,
        'idempotency_key': env.idempotencyKey,
        'prev_hash': env.prevHash,
        'event_hash': env.eventHash,
        'signature_json': CanonicalJson.encode(env.signature.toJson()),
        'payload_json': CanonicalJson.encode(env.payload),
        'envelope_json': CanonicalJson.encode(env.toJson()),
      };

  static EventEnvelope _envelopeFromRow(Map<String, Object?> row) =>
      EventEnvelope.fromJson(_decodeMap(row['envelope_json'] as String));

  static Map<String, Object?> _receiptToRow(OperationReceipt receipt) => <String, Object?>{
        'receipt_key': receipt.receiptKey,
        'device_id': receipt.deviceId,
        'idempotency_key': receipt.idempotencyKey,
        'operation_type': receipt.operationType,
        'request_hash': receipt.requestHash,
        'revision': receipt.revision,
        'response_json': CanonicalJson.encode(receipt.response),
        'created_at': receipt.createdAt,
        'signature_json': CanonicalJson.encode(receipt.signature.toJson()),
      };

  static OperationReceipt _receiptFromRow(Map<String, Object?> row) => OperationReceipt(
        receiptKey: row['receipt_key'] as String,
        deviceId: row['device_id'] as String,
        idempotencyKey: row['idempotency_key'] as String,
        operationType: row['operation_type'] as String,
        requestHash: row['request_hash'] as String,
        revision: row['revision'] as int,
        response: _decodeMap(row['response_json'] as String),
        createdAt: row['created_at'] as String,
        signature: EnvelopeSignature.fromJson(_decodeMap(row['signature_json'] as String)),
      );

  static OperationReceipt _receiptFromJson(Map<String, Object?> json) => OperationReceipt(
        receiptKey: json['receiptKey'] as String,
        deviceId: json['deviceId'] as String,
        idempotencyKey: json['idempotencyKey'] as String,
        operationType: json['operationType'] as String,
        requestHash: json['requestHash'] as String,
        revision: json['revision'] as int,
        response: _castMap(json['response']),
        createdAt: json['createdAt'] as String,
        signature: EnvelopeSignature.fromJson(_castMap(json['signature'])),
      );

  static SignedStateSnapshot _snapshotFromRow(Map<String, Object?> row) => SignedStateSnapshot(
        revision: row['revision'] as int,
        headHash: row['head_hash'] as String,
        stateHash: row['state_hash'] as String,
        createdAt: row['created_at'] as String,
        stateJson: _decodeMap(row['state_json'] as String),
        signature: EnvelopeSignature.fromJson(_decodeMap(row['signature_json'] as String)),
      );

  static SignedStateSnapshot _snapshotFromJson(Map<String, Object?> json) => SignedStateSnapshot(
        revision: json['revision'] as int,
        headHash: json['headHash'] as String,
        stateHash: json['stateHash'] as String,
        createdAt: json['createdAt'] as String,
        stateJson: _castMap(json['stateJson']),
        signature: EnvelopeSignature.fromJson(_castMap(json['signature'])),
      );

  static Map<String, Object?> _decodeMap(String raw) => _castMap(jsonDecode(raw));

  static Map<String, Object?> _castMap(Object? raw) {
    if (raw is! Map<Object?, Object?>) {
      throw DomainError('INVALID_JSON_OBJECT', 'Expected JSON object, got ${raw.runtimeType}');
    }
    return raw.map((k, v) => MapEntry(k.toString(), _deepNormalize(v)));
  }

  static Object? _deepNormalize(Object? val) {
    if (val is Map<Object?, Object?>) {
      return val.map((k, v) => MapEntry(k.toString(), _deepNormalize(v)));
    }
    if (val is List<Object?>) {
      return val.map(_deepNormalize).toList(growable: false);
    }
    return val;
  }
}


final class _TouchedEntities {
  final Set<String> roles = <String>{};
  final Set<String> users = <String>{};
  final Set<String> nodes = <String>{};
  final Set<String> itemTypes = <String>{};
  final Set<String> items = <String>{};
  final Set<String> placements = <String>{};
  final Set<String> reservations = <String>{};
  final Set<String> codes = <String>{};
  final Set<String> tasks = <String>{};
  final Set<String> trash = <String>{};
  final Set<String> posShifts = <String>{};
  final Set<String> posSales = <String>{};
  final Set<String> ftsItems = <String>{};
  final Set<String> ftsItemTypes = <String>{};
}
