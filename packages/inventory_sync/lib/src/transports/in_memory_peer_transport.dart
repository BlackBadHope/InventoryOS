import 'package:inventory_core/inventory_core.dart';

import '../causal_sync_engine.dart';
import '../sync_transport.dart';

/// In-process peer hub connecting multiple [CausalSyncEngine] nodes with optional
/// network partition simulation for deterministic multi-device integration tests.
final class InMemoryPeerHub {
  final Map<String, CausalSyncEngine> _nodes = <String, CausalSyncEngine>{};
  final Set<String> _partitionedNodes = <String>{};

  void register(String peerId, CausalSyncEngine node) {
    _nodes[peerId] = node;
  }

  void unregister(String peerId) {
    _nodes.remove(peerId);
    _partitionedNodes.remove(peerId);
  }

  void setPartitioned(String peerId, {required bool offline}) {
    if (offline) {
      _partitionedNodes.add(peerId);
    } else {
      _partitionedNodes.remove(peerId);
    }
  }

  bool isOffline(String peerId) => _partitionedNodes.contains(peerId);

  CausalSyncEngine resolvePeer(String localDeviceId, String targetPeerId) {
    assertDomain(
      !isOffline(localDeviceId) && !isOffline(targetPeerId),
      'PEER_OFFLINE',
      'Network partition active between $localDeviceId and $targetPeerId',
    );
    final node = _nodes[targetPeerId];
    assertDomain(node != null, 'PEER_NOT_FOUND', 'Unknown peer: $targetPeerId');
    return node!;
  }

  InMemoryPeerTransport transportTo({
    required String localDeviceId,
    required String targetPeerId,
  }) =>
      InMemoryPeerTransport(
        hub: this,
        localDeviceId: localDeviceId,
        targetPeerId: targetPeerId,
      );
}

/// Working multi-device in-memory [SyncTransport] backed by [InMemoryPeerHub].
final class InMemoryPeerTransport implements SyncTransport {
  final InMemoryPeerHub hub;
  final String localDeviceId;
  final String targetPeerId;
  bool _closed = false;

  InMemoryPeerTransport({
    required this.hub,
    required this.localDeviceId,
    required this.targetPeerId,
  });

  @override
  SyncTransportCapabilities get capabilities => SyncTransportCapabilities(
        kind: SyncTransportKind.inMemory,
        maxPayloadBytes: 64 * 1024 * 1024,
        supportsStreaming: true,
        supportsMediaChunks: true,
        supportsWifiUpgrade: false,
        platformNotes: <String>['local=$localDeviceId', 'target=$targetPeerId'],
      );

  CausalSyncEngine _peer() {
    assertDomain(!_closed, 'TRANSPORT_CLOSED', 'InMemoryPeerTransport is closed');
    return hub.resolvePeer(localDeviceId, targetPeerId);
  }

  @override
  Future<SyncHandshakeResponse> handshake(SyncHandshakeRequest request) =>
      _peer().handleHandshake(request);

  @override
  Future<SyncPullResponse> pull(
    SyncPullRequest request, {
    required String authToken,
  }) =>
      _peer().handlePull(request, authToken: authToken);

  @override
  Future<SyncPushResponse> push(
    SyncPushRequest request, {
    required String authToken,
  }) =>
      _peer().handlePush(request, authToken: authToken);

  @override
  Future<MediaChunkAck> transferMediaChunk(
    MediaChunk chunk, {
    required String authToken,
  }) =>
      _peer().handleMediaChunk(chunk, authToken: authToken);

  @override
  Future<void> close() async {
    _closed = true;
  }
}
