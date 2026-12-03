/// Pure Dart 3.11+ core domain, authoritative event sourcing, HLC causal sync,
/// cryptographic hash chain & signing, Day-1 Mobile POS, and SMARTIS CP1 engine.
library;

// Contracts
export 'src/contracts/crypto.dart';
export 'src/contracts/event_envelope.dart';
export 'src/contracts/hlc.dart';
export 'src/contracts/pos_adapters.dart';
export 'src/contracts/sync_protocol.dart';

// Domain
export 'src/domain/entities/aux_entities.dart';
export 'src/domain/entities/item.dart';
export 'src/domain/entities/item_type.dart';
export 'src/domain/entities/movement_event.dart';
export 'src/domain/entities/object_code.dart';
export 'src/domain/entities/placement.dart';
export 'src/domain/entities/pos_entities.dart';
export 'src/domain/entities/relation.dart';
export 'src/domain/entities/reservation.dart';
export 'src/domain/entities/role.dart';
export 'src/domain/entities/rule.dart';
export 'src/domain/entities/storage_node.dart';
export 'src/domain/entities/task.dart';
export 'src/domain/entities/user.dart';
export 'src/domain/errors.dart';
export 'src/domain/ids.dart';
export 'src/domain/permissions.dart';
export 'src/domain/primitives.dart';

// Application
export 'src/application/audit.dart';
export 'src/application/integrity.dart';
export 'src/application/inventory_engine.dart';
export 'src/application/ports.dart';
export 'src/application/projection.dart';
export 'src/application/sync_engine.dart';

// Intelligence (SMARTIS CP1 + Advisory + Signals)
export 'src/intelligence/advisory.dart';
export 'src/intelligence/proposal_lifecycle.dart';
export 'src/intelligence/smartis_interpreter.dart';
