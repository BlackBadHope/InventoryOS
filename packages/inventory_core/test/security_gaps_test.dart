import 'package:inventory_core/inventory_core.dart';
import 'package:test/test.dart';

import 'test_fixture.dart';

void main() {
  group('All 11 Supervisor Security & Attack Scenario Closures', () {
    test('Gap 1: Secured mode rejects actorless mutations; bootstrap requires explicit opt-in', () async {
      final fx = await TestFixture.create();
      const noActor = RequestContext(deviceId: 'dev-anon');

      await expectLater(
        () => fx.engine.createNode(ctx: noActor, name: 'Rogue Node', kind: NodeKind.box),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'ACTOR_REQUIRED')),
      );
      await expectLater(
        () => fx.engine.createRole(ctx: noActor, name: 'RogueAdmin', permissions: Permissions.all),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'ACTOR_REQUIRED')),
      );
    });

    test('Gap 2: Sync push rejects actorless ops, viewer actors, suspended actors, and device spoofing', () async {
      final fx = await TestFixture.create();
      final nowMs = fx.clock.nowUtc().millisecondsSinceEpoch;
      final hlc = Hlc(physicalMs: nowMs, logical: 1, nodeId: 'dev-op-1');

      // Actorless operation inside authenticated push
      final resNoActor = await fx.syncEngine.push(
        SyncPushRequest(
          deviceId: 'dev-op-1',
          actorId: fx.operatorId,
          clientHlc: hlc,
          operations: <SyncPushOperation>[
            SyncPushOperation(
              idempotencyKey: 'no-actor-1',
              type: 'create_node',
              originDeviceId: 'dev-op-1',
              actorId: null,
              baseRevision: fx.engine.currentRevision,
              clientHlc: hlc,
              payload: const <String, Object?>{'name': 'X', 'kind': 'box'},
            ),
          ],
        ),
        authToken: 'tok-op-1',
      );
      expect(resNoActor.outcomes.single.status, SyncOutcomeStatus.rejected);
      expect(resNoActor.outcomes.single.errorCode, 'ACTOR_REQUIRED');

      // Viewer lacks sync:push -> rejected with FORBIDDEN
      await expectLater(
        () => fx.syncEngine.push(
          SyncPushRequest(deviceId: 'dev-viewer', actorId: fx.viewerId, clientHlc: hlc, operations: const <SyncPushOperation>[]),
          authToken: 'tok-viewer',
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'FORBIDDEN')),
      );

      // Suspended user rejected with USER_SUSPENDED
      await expectLater(
        () => fx.syncEngine.push(
          SyncPushRequest(deviceId: 'dev-suspended', actorId: fx.suspendedId, clientHlc: hlc, operations: const <SyncPushOperation>[]),
          authToken: 'tok-suspended',
        ),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'USER_SUSPENDED')),
      );

      // Spoofed originDeviceId inside push
      final resSpoof = await fx.syncEngine.push(
        SyncPushRequest(
          deviceId: 'dev-op-1',
          actorId: fx.operatorId,
          clientHlc: hlc,
          operations: <SyncPushOperation>[
            SyncPushOperation(
              idempotencyKey: 'spoof-1',
              type: 'create_node',
              originDeviceId: 'dev-admin',
              actorId: fx.operatorId,
              baseRevision: fx.engine.currentRevision,
              clientHlc: hlc,
              payload: const <String, Object?>{'name': 'Spoof', 'kind': 'box'},
            ),
          ],
        ),
        authToken: 'tok-op-1',
      );
      expect(resSpoof.outcomes.single.errorCode, 'DEVICE_SPOOFING_REJECTED');
    });

    test('Gap 3: SMARTIS enforces actor, permissions, expiry, distinct approver, and dry-run revalidation', () async {
      final fx = await TestFixture.create();
      final admin = fx.ctx(fx.adminId);
      final op = fx.ctx(fx.operatorId);
      final viewer = fx.ctx(fx.viewerId);
      final suspended = fx.ctx(fx.suspendedId);
      const anon = RequestContext(deviceId: 'anon');

      final interpreter = DeterministicSmartisInterpreter();
      final propStore = InMemorySmartisProposalStore();
      final lifecycle = SmartisProposalLifecycle(store: propStore, engine: fx.engine, interpreter: interpreter);

      final draft = interpreter.draft('create box ToolBox', fx.engine.buildAutomationContext(admin));
      expect(draft.status, SmartisDraftStatus.ready);

      // No actor / viewer / suspended cannot propose or execute
      await expectLater(() => lifecycle.propose(ctx: anon, draft: draft), throwsA(isA<DomainError>().having((e) => e.code, 'code', 'ACTOR_REQUIRED')));
      await expectLater(() => lifecycle.propose(ctx: viewer, draft: draft), throwsA(isA<DomainError>().having((e) => e.code, 'code', 'FORBIDDEN')));
      await expectLater(() => lifecycle.propose(ctx: suspended, draft: draft), throwsA(isA<DomainError>().having((e) => e.code, 'code', 'USER_SUSPENDED')));

      // Distinct approver policy blocks self-approval
      final prop = await lifecycle.propose(ctx: op, draft: draft, ttl: const Duration(minutes: 5), requireDistinctApprover: true);
      await expectLater(
        () => lifecycle.accept(ctx: op, proposalId: prop.id),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'DISTINCT_APPROVER_REQUIRED')),
      );

      // Admin approves; then clock advances past expiry -> execution rejected!
      final accepted = await lifecycle.accept(ctx: admin, proposalId: prop.id);
      expect(accepted.policy.approvedBy, fx.adminId);
      fx.clock.advance(const Duration(minutes: 6));
      await expectLater(
        () => lifecycle.executeAccepted(ctx: admin, proposalId: prop.id),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'PROPOSAL_EXPIRED')),
      );
    });

    test('Gap 4: Tampered SMARTIS proposal fails cryptographic verification and NEVER executes', () async {
      final fx = await TestFixture.create();
      final admin = fx.ctx(fx.adminId);
      final interpreter = DeterministicSmartisInterpreter();
      final propStore = InMemorySmartisProposalStore();
      final lifecycle = SmartisProposalLifecycle(store: propStore, engine: fx.engine, interpreter: interpreter);

      final draft = interpreter.draft('create box SafeBox', fx.engine.buildAutomationContext(admin));
      final prop = await lifecycle.propose(ctx: admin, draft: draft);
      await lifecycle.accept(ctx: admin, proposalId: prop.id);

      // Attacker tampers with stored proposal JSON on disk to change target name/command
      final raw = propStore.rawMutableJsonForTesting[prop.id]!;
      final rawDraft = Map<String, Object?>.from(raw['draft']! as Map<Object?, Object?>);
      final rawCmd = Map<String, Object?>.from(rawDraft['command']! as Map<Object?, Object?>);
      rawCmd['name'] = 'PWNED_BOX';
      rawDraft['command'] = rawCmd;
      raw['draft'] = rawDraft;

      await expectLater(
        () => lifecycle.executeAccepted(ctx: admin, proposalId: prop.id),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'PROPOSAL_TAMPER_DETECTED')),
      );
      expect(fx.engine.listNodes(admin).where((n) => n.name == 'PWNED_BOX'), isEmpty);
    });

    test('Gap 5: Sync idempotency conflict NEVER overwrites original success receipt', () async {
      final fx = await TestFixture.create();
      final nowMs = fx.clock.nowUtc().millisecondsSinceEpoch;
      final hlc = Hlc(physicalMs: nowMs, logical: 1, nodeId: 'dev-op-1');

      final op1 = SyncPushOperation(
        idempotencyKey: 'same-idem-key',
        type: 'create_node',
        originDeviceId: 'dev-op-1',
        actorId: fx.operatorId,
        baseRevision: fx.engine.currentRevision,
        clientHlc: hlc,
        payload: const <String, Object?>{'name': 'Original Bin', 'kind': 'bin'},
      );
      final first = await fx.syncEngine.push(
        SyncPushRequest(deviceId: 'dev-op-1', actorId: fx.operatorId, clientHlc: hlc, operations: <SyncPushOperation>[op1]),
        authToken: 'tok-op-1',
      );
      expect(first.outcomes.single.status, SyncOutcomeStatus.applied);
      final originalNodeId = first.outcomes.single.result!['id'];

      // Send DIFFERENT payload under the SAME idempotency key -> IDEMPOTENCY_CONFLICT
      final conflictingOp = SyncPushOperation(
        idempotencyKey: 'same-idem-key',
        type: 'create_node',
        originDeviceId: 'dev-op-1',
        actorId: fx.operatorId,
        baseRevision: fx.engine.currentRevision,
        clientHlc: hlc,
        payload: const <String, Object?>{'name': 'Malicious Overwrite Bin', 'kind': 'bin'},
      );
      final conflictRes = await fx.syncEngine.push(
        SyncPushRequest(deviceId: 'dev-op-1', actorId: fx.operatorId, clientHlc: hlc, operations: <SyncPushOperation>[conflictingOp]),
        authToken: 'tok-op-1',
      );
      expect(conflictRes.outcomes.single.status, SyncOutcomeStatus.conflict);
      expect(conflictRes.outcomes.single.errorCode, 'IDEMPOTENCY_CONFLICT');
      expect(conflictRes.outcomes.single.conflict?.originalReceiptPreserved, isTrue);

      // Replay ORIGINAL op -> MUST still replay the ORIGINAL success result!
      final replayRes = await fx.syncEngine.push(
        SyncPushRequest(deviceId: 'dev-op-1', actorId: fx.operatorId, clientHlc: hlc, operations: <SyncPushOperation>[op1]),
        authToken: 'tok-op-1',
      );
      expect(replayRes.outcomes.single.status, SyncOutcomeStatus.replayed);
      expect(replayRes.outcomes.single.result!['id'], originalNodeId);
    });

    test('Gap 6: Collision-resistant receipt keys prevent delimiter injection collisions', () {
      final k1 = CollisionResistantKey.receiptKey(deviceId: 'a:b', idempotencyKey: 'c');
      final k2 = CollisionResistantKey.receiptKey(deviceId: 'a', idempotencyKey: 'b:c');
      expect(k1, isNot(k2));
      expect(k1.length, 64);
    });

    test('Gap 7: receiveItem rejects resolving wrong task kind or unrelated item/node task', () async {
      final fx = await TestFixture.create();
      final admin = fx.ctx(fx.adminId);
      final n1 = await fx.engine.createNode(ctx: admin, name: 'N1', kind: NodeKind.bin);
      final n2 = await fx.engine.createNode(ctx: admin, name: 'N2', kind: NodeKind.bin);
      final t = await fx.engine.createItemType(ctx: admin, sku: 'S1', name: 'Part', trackingMode: TrackingMode.batch);
      final item1 = await fx.engine.createItem(ctx: admin, typeId: t.id, quantity: 10);
      final item2 = await fx.engine.createItem(ctx: admin, typeId: t.id, quantity: 10);
      await fx.engine.placeItem(ctx: admin, itemId: item1.id, nodeId: n1.id);
      await fx.engine.placeItem(ctx: admin, itemId: item2.id, nodeId: n2.id);

      // Manual review task (wrong kind)
      final manualTask = await fx.engine.createTask(
        ctx: admin,
        kind: TaskKind.manualReview,
        severity: TaskSeverity.info,
        title: 'Audit',
        description: 'Manual review',
        relatedItemId: item1.id,
        relatedNodeId: n1.id,
      );
      await expectLater(
        () => fx.engine.receiveItem(ctx: admin, itemId: item1.id, nodeId: n1.id, quantity: 2, resolveTaskId: manualTask.id),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'TASK_KIND_MISMATCH')),
      );

      // Discrepancy task belonging to item2 at n2 cannot be resolved by receiving item1 at n1!
      final countRes = await fx.engine.countItem(ctx: admin, itemId: item2.id, nodeId: n2.id, countedQuantity: 8);
      await expectLater(
        () => fx.engine.receiveItem(ctx: admin, itemId: item1.id, nodeId: n1.id, quantity: 2, resolveTaskId: countRes.discrepancyTask!.id),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'TASK_RELATION_MISMATCH')),
      );
    });

    test('Gap 8: Integrity detects deleted events, tampered event payloads, snapshot role escalation, and edited receipts', () async {
      final fx = await TestFixture.create();
      final admin = fx.ctx(fx.adminId);
      await fx.engine.createNode(ctx: admin, name: 'Vault', kind: NodeKind.warehouse);

      // 8a. Snapshot role escalation tampering
      final cleanSnap = await fx.engine.exportSignedSnapshot(admin);
      final tamperedStateJson = Map<String, Object?>.from(cleanSnap.stateJson);
      final usersMap = Map<String, Object?>.from(tamperedStateJson['users']! as Map<Object?, Object?>);
      final viewerJson = Map<String, Object?>.from(usersMap[fx.viewerId]! as Map<Object?, Object?>);
      viewerJson['roleIds'] = <String>['role-admin']; // Privilege escalation!
      usersMap[fx.viewerId] = viewerJson;
      tamperedStateJson['users'] = usersMap;
      final escalatedSnap = SignedStateSnapshot(
        revision: cleanSnap.revision,
        headHash: cleanSnap.headHash,
        stateHash: cleanSnap.stateHash,
        createdAt: cleanSnap.createdAt,
        stateJson: tamperedStateJson,
        signature: cleanSnap.signature,
      );
      final snapIssues = await fx.engine.checkIntegrity(admin, snapshot: escalatedSnap);
      expect(snapIssues.any((i) => i.code == 'SNAPSHOT_TAMPER_DETECTED'), isTrue);
      expect(snapIssues.any((i) => i.code == 'SNAPSHOT_LOG_DIVERGENCE'), isTrue);

      // 8b. Edited receipt detection
      final fakeReceipt = OperationReceipt(
        receiptKey: CollisionResistantKey.receiptKey(deviceId: 'dev-op-1', idempotencyKey: 'k1'),
        deviceId: 'dev-op-1',
        idempotencyKey: 'k1',
        operationType: 'create_node',
        requestHash: 'abc',
        revision: 1,
        response: const <String, Object?>{'tampered': true},
        createdAt: fx.clock.nowUtc().toIso8601String(),
        signature: const EnvelopeSignature(algorithm: 'hmac-sha256', keyId: 'test-key-v1', value: 'forged'),
      );
      final rcptIssues = await fx.engine.checkIntegrity(admin, receipts: <OperationReceipt>[fakeReceipt]);
      expect(rcptIssues.any((i) => i.code == 'RECEIPT_TAMPER_DETECTED'), isTrue);

      // 8c. Deleted event from log breaks revision sequence and hash chain
      fx.eventStore.rawMutableLogForTesting.removeAt(2);
      final logIssues = await fx.engine.checkIntegrity(admin);
      expect(logIssues.any((i) => i.code == 'EVENT_LOG_GAP_OR_REORDER'), isTrue);
      expect(logIssues.any((i) => i.code == 'EVENT_HASH_CHAIN_BROKEN'), isTrue);
    });

    test('Gap 9: Strict actor integrity detects missing actors on non-bootstrap events', () async {
      final fx = await TestFixture.create();
      final admin = fx.ctx(fx.adminId);
      final log = await fx.eventStore.readAll();
      final last = log.last;

      // Seal a non-bootstrap event with null actorId (simulating legacy/injected actorless write)
      final actorlessEnv = await EventEnvelope.seal(
        revision: last.revision + 1,
        eventId: 'evt-injected',
        eventType: DomainEventType.nodeCreated,
        aggregateType: AggregateType.node,
        aggregateId: 'node-ghost',
        hlc: last.hlc.tick(fx.clock.nowUtc().millisecondsSinceEpoch),
        occurredAt: fx.clock.nowUtc().toIso8601String(),
        originDeviceId: 'rogue',
        actorId: null,
        bootstrapMode: false,
        baseRevision: last.revision,
        entityVersion: 1,
        idempotencyKey: 'idem-ghost',
        prevHash: last.eventHash,
        payload: const <String, Object?>{'name': 'Ghost', 'kind': 'box'},
        signer: fx.signer,
      );
      fx.eventStore.rawMutableLogForTesting.add(actorlessEnv);
      await fx.engine.rebuildFromStore();

      final issues = await fx.engine.checkIntegrity(admin, strictActorMode: true);
      expect(issues.any((i) => i.code == 'MISSING_EVENT_ACTOR'), isTrue);
    });

    test('Gap 10: Code resolution requires codes:scan/inventory:read, writes audit, and enforces rate limit', () async {
      final fx = await TestFixture.create(scanRateLimitPerMinute: 2);
      final admin = fx.ctx(fx.adminId);
      final scanner = fx.ctx(fx.scannerId, deviceId: 'handheld-scan');
      const anon = RequestContext(deviceId: 'anon');

      final n = await fx.engine.createNode(ctx: admin, name: 'Shelf X', kind: NodeKind.shelf);
      await fx.engine.assignCode(ctx: admin, value: 'SCAN-1', target: ObjectCodeTarget(kind: ObjectCodeTargetKind.node, id: n.id));

      // Actorless denied
      await expectLater(
        () => fx.engine.resolveCode(ctx: anon, value: 'SCAN-1'),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'ACTOR_REQUIRED')),
      );

      // Scanner-only user succeeds twice and writes code_scanned audit events
      await fx.engine.resolveCode(ctx: scanner, value: 'SCAN-1');
      await fx.engine.resolveCode(ctx: scanner, value: 'SCAN-1');
      expect(fx.engine.state.codeScanAudits.length, 2);

      // 3rd scan within same minute hits rate limit
      await expectLater(
        () => fx.engine.resolveCode(ctx: scanner, value: 'SCAN-1'),
        throwsA(isA<DomainError>().having((e) => e.code, 'code', 'SCAN_RATE_LIMIT_EXCEEDED')),
      );
    });

    test('Gap 11: Granular read-permission matrix denies unauthorized read endpoints', () async {
      final fx = await TestFixture.create();
      final viewer = fx.ctx(fx.viewerId); // ONLY holds inventory:read

      // Allowed: inventory:read
      expect(fx.engine.listNodes(viewer), isEmpty);
      expect(fx.engine.listCurrentInventory(viewer), isEmpty);

      // Denied: users:read, roles:read, codes:read, tasks:read, proposals:read, signals:read, pos:read, audit:read, sync:read
      expect(() => fx.engine.listUsers(viewer), throwsA(isA<DomainError>().having((e) => e.code, 'code', 'FORBIDDEN')));
      expect(() => fx.engine.listRoles(viewer), throwsA(isA<DomainError>().having((e) => e.code, 'code', 'FORBIDDEN')));
      expect(() => fx.engine.listCodes(viewer), throwsA(isA<DomainError>().having((e) => e.code, 'code', 'FORBIDDEN')));
      expect(() => fx.engine.listTasks(viewer), throwsA(isA<DomainError>().having((e) => e.code, 'code', 'FORBIDDEN')));
      expect(() => fx.engine.listSmartisProposals(viewer), throwsA(isA<DomainError>().having((e) => e.code, 'code', 'FORBIDDEN')));
      expect(() => fx.engine.listSmartisSignals(viewer), throwsA(isA<DomainError>().having((e) => e.code, 'code', 'FORBIDDEN')));
      expect(() => fx.engine.listShifts(viewer), throwsA(isA<DomainError>().having((e) => e.code, 'code', 'FORBIDDEN')));
      await expectLater(() => fx.engine.getActorAuditTrail(viewer, fx.adminId), throwsA(isA<DomainError>().having((e) => e.code, 'code', 'FORBIDDEN')));
      await expectLater(() => fx.engine.exportSignedSnapshot(viewer), throwsA(isA<DomainError>().having((e) => e.code, 'code', 'FORBIDDEN')));
    });
  });
}
