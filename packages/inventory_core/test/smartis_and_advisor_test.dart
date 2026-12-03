import 'package:inventory_core/inventory_core.dart';
import 'package:test/test.dart';

import 'test_fixture.dart';

void main() {
  group('SMARTIS CP1 Multilingual (UK/EN/RU) & Advisory Engine', () {
    test('drafts and executes EN, RU, and UK commands through signed proposal lifecycle', () async {
      final fx = await TestFixture.create();
      final admin = fx.ctx(fx.adminId);
      final interpreter = DeterministicSmartisInterpreter();
      final store = InMemorySmartisProposalStore();
      final lifecycle = SmartisProposalLifecycle(store: store, engine: fx.engine, interpreter: interpreter);

      final w = await fx.engine.createNode(ctx: admin, name: 'Garage', kind: NodeKind.room);
      final s1 = await fx.engine.createNode(ctx: admin, name: 'Shelf1', kind: NodeKind.shelf, parentId: w.id);
      final s2 = await fx.engine.createNode(ctx: admin, name: 'Shelf2', kind: NodeKind.shelf, parentId: w.id);
      await fx.engine.createItemType(ctx: admin, sku: 'DRILL', name: 'Drill', trackingMode: TrackingMode.instance);

      // UK: create item
      final ukCreate = interpreter.draft('створи предмет BoschDrill типу Drill', fx.engine.buildAutomationContext(admin));
      expect(ukCreate.status, SmartisDraftStatus.ready);
      expect(ukCreate.language, SmartisLanguage.uk);
      final p1 = await lifecycle.propose(ctx: admin, draft: ukCreate);
      await lifecycle.accept(ctx: admin, proposalId: p1.id);
      final e1 = await lifecycle.executeAccepted(ctx: admin, proposalId: p1.id);
      expect(e1.status, SmartisProposalStatus.executed);

      // RU: place item
      final ruPlace = interpreter.draft('положи BoschDrill на Shelf1', fx.engine.buildAutomationContext(admin));
      expect(ruPlace.status, SmartisDraftStatus.ready);
      expect(ruPlace.language, SmartisLanguage.ru);
      final rPlace = await interpreter.execute(draft: ruPlace, engine: fx.engine, ctx: admin);
      expect(rPlace.executed, isTrue);

      // EN: move item
      final enMove = interpreter.draft('move BoschDrill to Shelf2', fx.engine.buildAutomationContext(admin));
      expect(enMove.status, SmartisDraftStatus.ready);
      expect(enMove.language, SmartisLanguage.en);
      final rMove = await interpreter.execute(draft: enMove, engine: fx.engine, ctx: admin);
      expect(rMove.executed, isTrue);
      expect(fx.engine.listCurrentInventory(admin).single.node.id, s2.id);

      // Unsupported phrasing does not mutate state
      final revBefore = fx.engine.currentRevision;
      final unsup = interpreter.draft('order pizza right now', fx.engine.buildAutomationContext(admin));
      expect(unsup.status, SmartisDraftStatus.unsupported);
      expect(fx.engine.currentRevision, revBefore);
      expect(s1.id, isNotEmpty);
    });

    test('DeterministicInventoryAdvisor evaluates capacity & compatibility rules and SmartisSignalService deduplicates', () async {
      final fx = await TestFixture.create();
      final admin = fx.ctx(fx.adminId);
      final shelf = await fx.engine.createNode(ctx: admin, name: 'DryShelf', kind: NodeKind.shelf);
      final t = await fx.engine.createItemType(ctx: admin, sku: 'CHEM-1', name: 'Acid', trackingMode: TrackingMode.instance, labels: const <String>['flammable']);
      final i1 = await fx.engine.createItem(ctx: admin, typeId: t.id, quantity: 1, label: 'Bottle1');
      final i2 = await fx.engine.createItem(ctx: admin, typeId: t.id, quantity: 1, label: 'Bottle2');
      await fx.engine.placeItem(ctx: admin, itemId: i1.id, nodeId: shelf.id);
      await fx.engine.placeItem(ctx: admin, itemId: i2.id, nodeId: shelf.id);

      await fx.engine.createRule(
        ctx: admin,
        name: 'Max 1 item',
        kind: RuleKind.capacity,
        scopeNodeId: shelf.id,
        expression: 'activeItems <= 1',
        metadata: const <String, Object?>{'maxActiveItems': 1},
      );
      await fx.engine.createRule(
        ctx: admin,
        name: 'No flammable',
        kind: RuleKind.compatibility,
        scopeNodeId: shelf.id,
        expression: 'forbidden flammable',
        metadata: const <String, Object?>{'forbiddenItemLabel': 'flammable'},
      );

      const advisor = DeterministicInventoryAdvisor();
      final proposals = advisor.propose(fx.engine.buildAutomationContext(admin));
      expect(proposals.any((p) => p.kind == AutomationProposalKind.reviewCapacity), isTrue);
      expect(proposals.any((p) => p.kind == AutomationProposalKind.moveItem), isTrue);

      final signalService = SmartisSignalService(fx.engine);
      final firstBatch = await signalService.ingestProposals(ctx: admin, proposals: proposals);
      expect(firstBatch.length, proposals.length);
      // Second ingestion deduplicates active signals
      final secondBatch = await signalService.ingestProposals(ctx: admin, proposals: proposals);
      expect(secondBatch, isEmpty);

      // Dismiss one signal
      final dismissed = await signalService.dismissSignal(ctx: admin, signalId: firstBatch.first.id, reason: 'Acknowledged');
      expect(dismissed['status'], 'dismissed');
    });
  });
}
