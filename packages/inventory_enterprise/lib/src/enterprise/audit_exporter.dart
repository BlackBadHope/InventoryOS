import 'dart:convert';

import 'package:inventory_core/inventory_core.dart';
import 'package:meta/meta.dart';

import 'erp_csv_connector.dart';

enum AuditExportFormat { jsonl, csv }

@immutable
final class AuditExportManifest {
  static const String currentSchemaVersion = 'inventoryos-audit-export-v1';

  final String schemaVersion;
  final AuditExportFormat format;
  final String exportedAt;
  final String exportedBy;
  final int eventCount;
  final int firstRevision;
  final int lastRevision;
  final String headHash;
  final String contentSha256;
  final List<String> lineHashes;
  final EnvelopeSignature signature;

  AuditExportManifest({
    this.schemaVersion = currentSchemaVersion,
    required this.format,
    required this.exportedAt,
    required this.exportedBy,
    required this.eventCount,
    required this.firstRevision,
    required this.lastRevision,
    required this.headHash,
    required this.contentSha256,
    required List<String> lineHashes,
    required this.signature,
  }) : lineHashes = List<String>.unmodifiable(lineHashes);

  static String signingPayload({
    required String schemaVersion,
    required AuditExportFormat format,
    required String exportedAt,
    required String exportedBy,
    required int eventCount,
    required int firstRevision,
    required int lastRevision,
    required String headHash,
    required String contentSha256,
    required List<String> lineHashes,
  }) =>
      CanonicalJson.encode(<String, Object?>{
        'schemaVersion': schemaVersion,
        'format': format.name,
        'exportedAt': exportedAt,
        'exportedBy': exportedBy,
        'eventCount': eventCount,
        'firstRevision': firstRevision,
        'lastRevision': lastRevision,
        'headHash': headHash,
        'contentSha256': contentSha256,
        'lineHashes': lineHashes,
      });

  String toSigningMessage() => signingPayload(
        schemaVersion: schemaVersion,
        format: format,
        exportedAt: exportedAt,
        exportedBy: exportedBy,
        eventCount: eventCount,
        firstRevision: firstRevision,
        lastRevision: lastRevision,
        headHash: headHash,
        contentSha256: contentSha256,
        lineHashes: lineHashes,
      );

  Map<String, Object?> toJson() => <String, Object?>{
        'schemaVersion': schemaVersion,
        'format': format.name,
        'exportedAt': exportedAt,
        'exportedBy': exportedBy,
        'eventCount': eventCount,
        'firstRevision': firstRevision,
        'lastRevision': lastRevision,
        'headHash': headHash,
        'contentSha256': contentSha256,
        'lineHashes': lineHashes,
        'signature': signature.toJson(),
      };
}

@immutable
final class AuditExportBundle {
  final AuditExportManifest manifest;
  final String content;

  const AuditExportBundle({
    required this.manifest,
    required this.content,
  });

  AuditExportBundle withContent(String modifiedContent) => AuditExportBundle(
        manifest: manifest,
        content: modifiedContent,
      );

  Map<String, Object?> toJson() => <String, Object?>{
        'manifest': manifest.toJson(),
        'content': content,
      };
}

@immutable
final class AuditVerificationResult {
  final bool isValid;
  final int verifiedEventCount;
  final String headHash;
  final List<String> issues;

  AuditVerificationResult({
    required this.isValid,
    required this.verifiedEventCount,
    required this.headHash,
    required List<String> issues,
  }) : issues = List<String>.unmodifiable(issues);
}

/// Exports and cryptographically verifies tamper-evident JSONL/CSV audit bundles
/// bound to the authoritative hash-chain head and signed with HMAC-SHA256 or Ed25519.
abstract final class EnterpriseAuditExporter {
  static const List<String> _csvHeaders = <String>[
    'revision',
    'eventId',
    'eventType',
    'aggregateType',
    'aggregateId',
    'actorId',
    'originDeviceId',
    'occurredAt',
    'prevHash',
    'eventHash',
    'payloadJson',
  ];

  static Future<AuditExportBundle> exportAudit({
    required InventoryEngine engine,
    required RequestContext ctx,
    AuditExportFormat format = AuditExportFormat.jsonl,
    EnvelopeSigner? manifestSigner,
  }) async {
    engine.authorize(ctx, Permissions.auditRead);
    final events = await engine.eventStore.readAll();
    final signer = manifestSigner ?? engine.signer;

    final lines = <String>[];
    if (format == AuditExportFormat.jsonl) {
      for (final env in events) {
        lines.add(CanonicalJson.encode(env.toJson()));
      }
    } else {
      lines.add(Rfc4180Csv.encodeRow(_csvHeaders, sanitizeFormulas: false));
      for (final env in events) {
        lines.add(Rfc4180Csv.encodeRow(
          <String>[
            env.revision.toString(),
            env.eventId,
            env.eventType.wireName,
            env.aggregateType.wireName,
            env.aggregateId,
            env.actorId ?? '',
            env.originDeviceId,
            env.occurredAt,
            env.prevHash,
            env.eventHash,
            CanonicalJson.encode(env.payload),
          ],
          sanitizeFormulas: true,
        ));
      }
    }

    final content = lines.join('\n');
    final lineHashes = lines.map(CanonicalJson.sha256StringHex).toList(growable: false);
    final contentSha256 = CanonicalJson.sha256StringHex(content);
    final firstRev = events.isEmpty ? 0 : events.first.revision;
    final lastRev = events.isEmpty ? 0 : events.last.revision;
    final headHash = events.isEmpty ? HashChainConstants.genesisHash : events.last.eventHash;
    final exportedAt = engine.clock.nowUtc().toIso8601String();
    final exportedBy = ctx.actorId ?? 'bootstrap';

    final msg = AuditExportManifest.signingPayload(
      schemaVersion: AuditExportManifest.currentSchemaVersion,
      format: format,
      exportedAt: exportedAt,
      exportedBy: exportedBy,
      eventCount: events.length,
      firstRevision: firstRev,
      lastRevision: lastRev,
      headHash: headHash,
      contentSha256: contentSha256,
      lineHashes: lineHashes,
    );
    final signature = await signer.sign(msg);

    final manifest = AuditExportManifest(
      format: format,
      exportedAt: exportedAt,
      exportedBy: exportedBy,
      eventCount: events.length,
      firstRevision: firstRev,
      lastRevision: lastRev,
      headHash: headHash,
      contentSha256: contentSha256,
      lineHashes: lineHashes,
      signature: signature,
    );

    return AuditExportBundle(manifest: manifest, content: content);
  }

  /// Verifies manifest signature, full content SHA-256, per-line hashes (detecting ANY edited,
  /// inserted, or deleted line), contiguous revision order, and event hash-chain continuity.
  static Future<AuditVerificationResult> verifyAuditExport({
    required AuditExportBundle bundle,
    required EnvelopeSigner manifestVerifier,
    EnvelopeSigner? eventEnvelopeVerifier,
  }) async {
    final issues = <String>[];
    final m = bundle.manifest;

    // 1. Verify cryptographic manifest signature
    final sigOk = await manifestVerifier.verify(m.toSigningMessage(), m.signature);
    if (!sigOk) {
      issues.add('MANIFEST_SIGNATURE_INVALID: Audit manifest signature failed verification');
    }

    // 2. Verify full content SHA-256
    final actualContentHash = CanonicalJson.sha256StringHex(bundle.content);
    if (actualContentHash != m.contentSha256) {
      issues.add('CONTENT_DIGEST_MISMATCH: Exported content SHA-256 does not match signed manifest');
    }

    // 3. Split lines and check per-line hashes (catches edits, insertions, deletions precisely)
    final actualLines = bundle.content.isEmpty ? const <String>[] : bundle.content.split('\n');
    if (actualLines.length != m.lineHashes.length) {
      issues.add(
        'LINE_COUNT_MISMATCH: Expected ${m.lineHashes.length} lines but found ${actualLines.length} '
        '(line insertion or deletion detected)',
      );
    }
    final minLen = actualLines.length < m.lineHashes.length ? actualLines.length : m.lineHashes.length;
    for (var i = 0; i < minLen; i++) {
      final h = CanonicalJson.sha256StringHex(actualLines[i]);
      if (h != m.lineHashes[i]) {
        issues.add('LINE_TAMPERED: Line ${i + 1} digest does not match signed manifest');
      }
    }

    // 4. Parse content and validate revision continuity + hash-chain linkage
    var verifiedCount = 0;
    var expectedPrevHash = HashChainConstants.genesisHash;
    var expectedRevision = 1;
    var observedHeadHash = HashChainConstants.genesisHash;

    if (m.format == AuditExportFormat.jsonl) {
      for (var i = 0; i < actualLines.length; i++) {
        try {
          final decoded = jsonDecode(actualLines[i]);
          if (decoded is! Map<String, Object?>) {
            issues.add('MALFORMED_JSONL_LINE: Line ${i + 1} is not a JSON object');
            continue;
          }
          final env = EventEnvelope.fromJson(decoded);
          if (env.revision != expectedRevision) {
            issues.add(
              'REVISION_CONTINUITY_BROKEN: Line ${i + 1} expected revision $expectedRevision, got ${env.revision}',
            );
          }
          if (env.prevHash != expectedPrevHash) {
            issues.add(
              'HASH_CHAIN_BROKEN: Line ${i + 1} (${env.eventId}) prevHash does not match prior eventHash',
            );
          }
          if (eventEnvelopeVerifier != null) {
            final envValid = await env.verifyIntegrity(eventEnvelopeVerifier);
            if (!envValid) {
              issues.add('ENVELOPE_INTEGRITY_FAILED: Line ${i + 1} (${env.eventId}) failed hash/signature check');
            }
          }
          expectedPrevHash = env.eventHash;
          observedHeadHash = env.eventHash;
          expectedRevision = env.revision + 1;
          verifiedCount++;
        } catch (e) {
          issues.add('JSONL_PARSE_ERROR: Line ${i + 1} failed to parse ($e)');
        }
      }
    } else {
      // CSV verification: row 0 must be header, rows 1..N are events
      if (actualLines.isEmpty) {
        issues.add('CSV_EMPTY: Missing audit CSV header row');
      } else {
        final rows = Rfc4180Csv.parse(bundle.content);
        if (rows.isEmpty || rows.first.length != _csvHeaders.length) {
          issues.add('CSV_HEADER_INVALID: Unexpected CSV header structure');
        } else {
          for (var r = 1; r < rows.length; r++) {
            final row = rows[r];
            if (row.length != _csvHeaders.length) {
              issues.add('CSV_ROW_MALFORMED: Row ${r + 1} has ${row.length} columns (expected ${_csvHeaders.length})');
              continue;
            }
            final rev = int.tryParse(row[0]);
            final prevHash = row[8];
            final eventHash = row[9];
            if (rev == null || rev != expectedRevision) {
              issues.add('CSV_REVISION_BROKEN: Row ${r + 1} expected revision $expectedRevision, got "${row[0]}"');
            }
            if (prevHash != expectedPrevHash) {
              issues.add('CSV_HASH_CHAIN_BROKEN: Row ${r + 1} prevHash mismatch');
            }
            expectedPrevHash = eventHash;
            observedHeadHash = eventHash;
            expectedRevision = (rev ?? expectedRevision) + 1;
            verifiedCount++;
          }
        }
      }
    }

    if (verifiedCount != m.eventCount) {
      issues.add('EVENT_COUNT_MISMATCH: Manifest declares ${m.eventCount} events but verified $verifiedCount');
    }
    if (observedHeadHash != m.headHash) {
      issues.add('HEAD_HASH_MISMATCH: Final chain hash does not match manifest headHash');
    }

    return AuditVerificationResult(
      isValid: issues.isEmpty,
      verifiedEventCount: verifiedCount,
      headHash: observedHeadHash,
      issues: issues,
    );
  }
}
