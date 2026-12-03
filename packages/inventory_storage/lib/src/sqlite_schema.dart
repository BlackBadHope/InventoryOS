/// SQLite DDL schema for InventoryOS append-only event log, receipts,
/// signed checkpoints, chain metadata, and materialized read tables.
abstract final class SqliteSchema {
  static const int schemaVersion = 1;

  static const List<String> createStatements = <String>[
    '''
    CREATE TABLE IF NOT EXISTS events (
      revision INTEGER PRIMARY KEY,
      event_id TEXT NOT NULL UNIQUE,
      schema_version TEXT NOT NULL,
      event_type TEXT NOT NULL,
      aggregate_type TEXT NOT NULL,
      aggregate_id TEXT NOT NULL,
      hlc_canonical TEXT NOT NULL,
      hlc_json TEXT NOT NULL,
      occurred_at TEXT NOT NULL,
      origin_device_id TEXT NOT NULL,
      actor_id TEXT,
      bootstrap_mode INTEGER NOT NULL,
      causal_transaction_id TEXT,
      base_revision INTEGER NOT NULL,
      entity_version INTEGER NOT NULL,
      idempotency_key TEXT NOT NULL,
      prev_hash TEXT NOT NULL,
      event_hash TEXT NOT NULL,
      signature_json TEXT NOT NULL,
      payload_json TEXT NOT NULL,
      envelope_json TEXT NOT NULL
    )
    ''',
    'CREATE INDEX IF NOT EXISTS idx_events_hlc ON events(hlc_canonical)',
    'CREATE INDEX IF NOT EXISTS idx_events_aggregate ON events(aggregate_type, aggregate_id)',
    'CREATE INDEX IF NOT EXISTS idx_events_actor ON events(actor_id)',
    '''
    CREATE TABLE IF NOT EXISTS operation_receipts (
      receipt_key TEXT PRIMARY KEY,
      device_id TEXT NOT NULL,
      idempotency_key TEXT NOT NULL,
      operation_type TEXT NOT NULL,
      request_hash TEXT NOT NULL,
      revision INTEGER NOT NULL,
      response_json TEXT NOT NULL,
      created_at TEXT NOT NULL,
      signature_json TEXT NOT NULL
    )
    ''',
    'CREATE INDEX IF NOT EXISTS idx_receipts_device ON operation_receipts(device_id, idempotency_key)',
    '''
    CREATE TABLE IF NOT EXISTS checkpoints (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      revision INTEGER NOT NULL,
      head_hash TEXT NOT NULL,
      state_hash TEXT NOT NULL,
      created_at TEXT NOT NULL,
      state_json TEXT NOT NULL,
      signature_json TEXT NOT NULL
    )
    ''',
    'CREATE INDEX IF NOT EXISTS idx_checkpoints_rev ON checkpoints(revision DESC)',
    '''
    CREATE TABLE IF NOT EXISTS store_meta (
      key TEXT PRIMARY KEY,
      value TEXT NOT NULL
    )
    ''',
    '''
    CREATE TABLE IF NOT EXISTS read_roles (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      permissions_json TEXT NOT NULL,
      version INTEGER NOT NULL,
      raw_json TEXT NOT NULL
    )
    ''',
    '''
    CREATE TABLE IF NOT EXISTS read_users (
      id TEXT PRIMARY KEY,
      display_name TEXT NOT NULL,
      status TEXT NOT NULL,
      role_ids_json TEXT NOT NULL,
      version INTEGER NOT NULL,
      raw_json TEXT NOT NULL
    )
    ''',
    '''
    CREATE TABLE IF NOT EXISTS read_nodes (
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL,
      kind TEXT NOT NULL,
      parent_id TEXT,
      version INTEGER NOT NULL,
      raw_json TEXT NOT NULL
    )
    ''',
    'CREATE INDEX IF NOT EXISTS idx_read_nodes_parent ON read_nodes(parent_id)',
    '''
    CREATE TABLE IF NOT EXISTS read_item_types (
      id TEXT PRIMARY KEY,
      sku TEXT NOT NULL,
      name TEXT NOT NULL,
      tracking_mode TEXT NOT NULL,
      unit TEXT NOT NULL,
      version INTEGER NOT NULL,
      raw_json TEXT NOT NULL
    )
    ''',
    'CREATE INDEX IF NOT EXISTS idx_read_item_types_sku ON read_item_types(sku)',
    'CREATE INDEX IF NOT EXISTS idx_read_item_types_name ON read_item_types(name)',
    '''
    CREATE TABLE IF NOT EXISTS read_items (
      id TEXT PRIMARY KEY,
      type_id TEXT NOT NULL,
      quantity REAL NOT NULL,
      status TEXT NOT NULL,
      label TEXT,
      version INTEGER NOT NULL,
      raw_json TEXT NOT NULL
    )
    ''',
    'CREATE INDEX IF NOT EXISTS idx_read_items_type ON read_items(type_id)',
    'CREATE INDEX IF NOT EXISTS idx_read_items_status_label ON read_items(status, label)',
    '''
    CREATE TABLE IF NOT EXISTS read_placements (
      id TEXT PRIMARY KEY,
      item_id TEXT NOT NULL,
      node_id TEXT NOT NULL,
      quantity REAL NOT NULL,
      is_active INTEGER NOT NULL,
      version INTEGER NOT NULL,
      raw_json TEXT NOT NULL
    )
    ''',
    'CREATE INDEX IF NOT EXISTS idx_read_placements_item ON read_placements(item_id, is_active)',
    'CREATE INDEX IF NOT EXISTS idx_read_placements_node ON read_placements(node_id, is_active)',
    '''
    CREATE TABLE IF NOT EXISTS read_reservations (
      id TEXT PRIMARY KEY,
      item_id TEXT NOT NULL,
      node_id TEXT NOT NULL,
      quantity REAL NOT NULL,
      status TEXT NOT NULL,
      version INTEGER NOT NULL,
      raw_json TEXT NOT NULL
    )
    ''',
    'CREATE INDEX IF NOT EXISTS idx_read_reservations_item_node_status ON read_reservations(item_id, node_id, status)',
    '''
    CREATE TABLE IF NOT EXISTS read_codes (
      id TEXT PRIMARY KEY,
      value TEXT NOT NULL,
      kind TEXT NOT NULL,
      target_kind TEXT NOT NULL,
      target_id TEXT NOT NULL,
      status TEXT NOT NULL,
      version INTEGER NOT NULL,
      raw_json TEXT NOT NULL
    )
    ''',
    'CREATE INDEX IF NOT EXISTS idx_read_codes_value ON read_codes(value)',
    'CREATE INDEX IF NOT EXISTS idx_read_codes_target_status ON read_codes(target_kind, target_id, status)',
    '''
    CREATE TABLE IF NOT EXISTS read_tasks (
      id TEXT PRIMARY KEY,
      kind TEXT NOT NULL,
      severity TEXT NOT NULL,
      status TEXT NOT NULL,
      title TEXT NOT NULL,
      related_item_id TEXT,
      related_node_id TEXT,
      version INTEGER NOT NULL,
      raw_json TEXT NOT NULL
    )
    ''',
    '''
    CREATE TABLE IF NOT EXISTS read_trash (
      id TEXT PRIMARY KEY,
      entity_type TEXT NOT NULL,
      entity_id TEXT NOT NULL,
      restored INTEGER NOT NULL,
      raw_json TEXT NOT NULL
    )
    ''',
    '''
    CREATE TABLE IF NOT EXISTS read_pos_shifts (
      id TEXT PRIMARY KEY,
      opened_by TEXT NOT NULL,
      status TEXT NOT NULL,
      version INTEGER NOT NULL,
      raw_json TEXT NOT NULL
    )
    ''',
    '''
    CREATE TABLE IF NOT EXISTS read_pos_sales (
      id TEXT PRIMARY KEY,
      shift_id TEXT NOT NULL,
      status TEXT NOT NULL,
      total_minor INTEGER NOT NULL,
      version INTEGER NOT NULL,
      raw_json TEXT NOT NULL
    )
    ''',
    'CREATE INDEX IF NOT EXISTS idx_read_pos_sales_shift_status ON read_pos_sales(shift_id, status)',
  ];

  /// Optional FTS5 full-text search index over catalog items, SKUs, names, labels, and barcodes.
  /// Created inside a try/catch so SQLite builds without FTS5 fall back gracefully.
  static const String createCatalogFtsStatement = '''
    CREATE VIRTUAL TABLE IF NOT EXISTS read_catalog_fts USING fts5(
      item_id,
      type_id,
      sku,
      type_name,
      label,
      barcodes,
      tokenize='unicode61'
    )
  ''';

  static const List<String> materializedTables = <String>[
    'read_roles',
    'read_users',
    'read_nodes',
    'read_item_types',
    'read_items',
    'read_placements',
    'read_reservations',
    'read_codes',
    'read_tasks',
    'read_trash',
    'read_pos_shifts',
    'read_pos_sales',
  ];
}