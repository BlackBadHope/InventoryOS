/// Authoritative append-only SQLite EventStore, immutable OperationReceipts,
/// signed projection checkpoints, materialized read tables, and verified JSON backup/restore.
library;

export 'src/sqlite_inventory_storage.dart';
export 'src/sqlite_schema.dart';
export 'src/synthetic_load_generator.dart';