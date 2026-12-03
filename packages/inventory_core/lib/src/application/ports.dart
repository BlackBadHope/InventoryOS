import 'dart:math' as math;

import 'package:meta/meta.dart';

import '../contracts/crypto.dart';
import '../contracts/event_envelope.dart';
import '../contracts/sync_protocol.dart';
import '../domain/errors.dart';

/// Strict security boundary mode. Production MUST use [SecurityMode.secured].
/// Actorless mutations are only allowed when explicitly opting into [SecurityMode.bootstrap].
enum SecurityMode {
  secured,
  bootstrap,
}

/// Caller context threaded through every read and write operation.
@immutable
final class RequestContext {
  final String? actorId;
  final String deviceId;
  final String? idempotencyKey;
  final int? baseRevision;
  final int? expectedEntityVersion;

  const RequestContext({
    this.actorId,
    this.deviceId = 'local-device',
    this.idempotencyKey,
    this.baseRevision,
    this.expectedEntityVersion,
  });
}

abstract interface class Clock {
  DateTime nowUtc();
}

final class SystemClock implements Clock {
  const SystemClock();
  @override
  DateTime nowUtc() => DateTime.now().toUtc();
}

final class FixedClock implements Clock {
  DateTime _current;
  FixedClock(DateTime initial) : _current = initial.toUtc();

  @override
  DateTime nowUtc() => _current;

  void advance(Duration delta) {
    _current = _current.add(delta);
  }

  void set(DateTime next) {
    _current = next.toUtc();
  }
}

abstract interface class IdGenerator {
  String nextId(String prefix);
}

final class SequentialIdGenerator implements IdGenerator {
  final Map<String, int> _counters = <String, int>{};

  @override
  String nextId(String prefix) {
    final next = (_counters[prefix] ?? 0) + 1;
    _counters[prefix] = next;
    return '$prefix-$next';
  }
}

final class RandomIdGenerator implements IdGenerator {
  final math.Random _rng = math.Random.secure();

  @override
  String nextId(String prefix) {
    final buf = StringBuffer(prefix)..write('-');
    for (var i = 0; i < 16; i++) {
      buf.write(_rng.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buf.toString();
  }
}

/// Authoritative append-only EventStore port (implemented in SQLite/Drift by storage-sync).
abstract interface class EventStore {
  Future<List<EventEnvelope>> readAll();
  Future<List<EventEnvelope>> readAfterRevision(int sinceRevision, {int? limit});
  Future<int> latestRevision();
  Future<String> headHash();

  /// Atomically appends a contiguous batch of envelopes (all-or-nothing) checking [expectedBaseRevision].
  Future<void> appendBatch(List<EventEnvelope> envelopes, {required int expectedBaseRevision});
}

/// Pure-Dart in-memory authoritative EventStore reference implementation.
final class InMemoryEventStore implements EventStore {
  final List<EventEnvelope> _events = <EventEnvelope>[];

  /// Exposed only for adversarial tamper tests (simulating external disk corruption/deletion).
  @visibleForTesting
  List<EventEnvelope> get rawMutableLogForTesting => _events;

  @override
  Future<List<EventEnvelope>> readAll() async => List<EventEnvelope>.unmodifiable(_events);

  @override
  Future<List<EventEnvelope>> readAfterRevision(int sinceRevision, {int? limit}) async {
    final filtered = _events.where((e) => e.revision > sinceRevision);
    if (limit != null) {
      return List<EventEnvelope>.unmodifiable(filtered.take(limit));
    }
    return List<EventEnvelope>.unmodifiable(filtered);
  }

  @override
  Future<int> latestRevision() async => _events.isEmpty ? 0 : _events.last.revision;

  @override
  Future<String> headHash() async =>
      _events.isEmpty ? HashChainConstants.genesisHash : _events.last.eventHash;

  @override
  Future<void> appendBatch(List<EventEnvelope> envelopes, {required int expectedBaseRevision}) async {
    if (envelopes.isEmpty) return;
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
    _events.addAll(envelopes);
  }
}

/// Signed checkpoint snapshot store port (implemented by storage-sync).
@immutable
final class SignedStateSnapshot {
  final int revision;
  final String headHash;
  final String stateHash;
  final String createdAt;
  final Map<String, Object?> stateJson;
  final EnvelopeSignature signature;

  SignedStateSnapshot({
    required this.revision,
    required this.headHash,
    required this.stateHash,
    required this.createdAt,
    required Map<String, Object?> stateJson,
    required this.signature,
  }) : stateJson = Map<String, Object?>.unmodifiable(stateJson);

  Map<String, Object?> signableBody() => <String, Object?>{
        'revision': revision,
        'headHash': headHash,
        'stateHash': stateHash,
        'createdAt': createdAt,
      };

  Future<bool> verifyIntegrity(EnvelopeSigner verifier) async {
    final recomputedStateHash = CanonicalJson.sha256Hex(stateJson);
    if (recomputedStateHash != stateHash) return false;
    return verifier.verify(CanonicalJson.sha256Hex(signableBody()), signature);
  }
}

abstract interface class SnapshotStore {
  Future<void> save(SignedStateSnapshot snapshot);
  Future<SignedStateSnapshot?> loadLatest();
}

final class InMemorySnapshotStore implements SnapshotStore {
  SignedStateSnapshot? _latest;

  @override
  Future<void> save(SignedStateSnapshot snapshot) async {
    _latest = snapshot;
  }

  @override
  Future<SignedStateSnapshot?> loadLatest() async => _latest;
}

/// Idempotency receipt repository port (implemented by storage-sync).
abstract interface class ReceiptStore {
  Future<OperationReceipt?> getByKey(String receiptKey);
  /// Saves receipt ONLY if no receipt already exists for [receipt.receiptKey] (immutability guard).
  Future<void> saveIfAbsent(OperationReceipt receipt);
  Future<List<OperationReceipt>> listAll();
}

final class InMemoryReceiptStore implements ReceiptStore {
  final Map<String, OperationReceipt> _receipts = <String, OperationReceipt>{};

  @visibleForTesting
  Map<String, OperationReceipt> get rawMutableMapForTesting => _receipts;

  @override
  Future<OperationReceipt?> getByKey(String receiptKey) async => _receipts[receiptKey];

  @override
  Future<void> saveIfAbsent(OperationReceipt receipt) async {
    if (_receipts.containsKey(receipt.receiptKey)) {
      throw const DomainError(
        'RECEIPT_ALREADY_EXISTS',
        'Original success receipt is immutable and cannot be overwritten',
      );
    }
    _receipts[receipt.receiptKey] = receipt;
  }

  @override
  Future<List<OperationReceipt>> listAll() async =>
      List<OperationReceipt>.unmodifiable(_receipts.values);
}

/// Authenticated device-to-actor binding (closes Supervisor High-Risk Gap #2 & Security Gap #6).
@immutable
final class AuthenticatedDeviceSession {
  final String deviceId;
  final String actorId;
  final List<String> capabilities;

  AuthenticatedDeviceSession({
    required this.deviceId,
    required this.actorId,
    List<String> capabilities = const <String>[],
  }) : capabilities = List<String>.unmodifiable(capabilities);
}

abstract interface class DeviceAuthProvider {
  Future<AuthenticatedDeviceSession?> authenticate({
    required String deviceId,
    required String authToken,
  });
}

final class InMemoryDeviceAuthProvider implements DeviceAuthProvider {
  final Map<String, ({String token, String actorId, List<String> capabilities})> _tokens =
      <String, ({String token, String actorId, List<String> capabilities})>{};

  void registerToken({
    required String deviceId,
    required String authToken,
    required String actorId,
    List<String> capabilities = const <String>[],
  }) {
    _tokens[deviceId] = (token: authToken, actorId: actorId, capabilities: capabilities);
  }

  void revokeToken(String deviceId) {
    _tokens.remove(deviceId);
  }

  @override
  Future<AuthenticatedDeviceSession?> authenticate({
    required String deviceId,
    required String authToken,
  }) async {
    final entry = _tokens[deviceId];
    if (entry == null || entry.token != authToken) return null;
    return AuthenticatedDeviceSession(
      deviceId: deviceId,
      actorId: entry.actorId,
      capabilities: entry.capabilities,
    );
  }
}
