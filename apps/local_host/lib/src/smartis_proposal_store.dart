import 'dart:convert';
import 'dart:io';

import 'package:inventory_core/inventory_core.dart';

/// Persistent file-backed [SmartisProposalStore] using atomic temp-file + rename.
/// Every loaded proposal is still cryptographically verified by
/// [SmartisProposalLifecycle] against [EnvelopeSigner], so on-disk tampering
/// is deterministically detected and rejected.
final class FileSmartisProposalStore implements SmartisProposalStore {
  final File file;
  final Map<String, Map<String, Object?>> _cache = <String, Map<String, Object?>>{};
  bool _loaded = false;

  FileSmartisProposalStore(this.file);

  Future<void> _ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    if (!await file.exists()) return;
    final raw = await file.readAsString();
    if (raw.trim().isEmpty) return;
    final decoded = jsonDecode(raw);
    if (decoded is! Map<Object?, Object?>) {
      throw const DomainError(
        'PROPOSAL_STORE_CORRUPT',
        'Proposal store JSON root must be an object',
      );
    }
    for (final entry in decoded.entries) {
      if (entry.value is Map<Object?, Object?>) {
        _cache[entry.key.toString()] = (entry.value as Map<Object?, Object?>)
            .map((k, v) => MapEntry(k.toString(), v));
      }
    }
  }

  /// Forces a fresh read from disk (useful after external modification / tamper checks).
  Future<void> reload() async {
    _cache.clear();
    _loaded = false;
    await _ensureLoaded();
  }

  Future<void> _flush() async {
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.tmp.${DateTime.now().microsecondsSinceEpoch}');
    await tmp.writeAsString(CanonicalJson.encode(_cache), flush: true);
    if (await file.exists()) {
      await file.delete();
    }
    await tmp.rename(file.path);
  }

  @override
  Future<void> save(SignedSmartisProposal proposal) async {
    await _ensureLoaded();
    _cache[proposal.id] = proposal.toJson();
    await _flush();
  }

  @override
  Future<SignedSmartisProposal?> getById(String id) async {
    await _ensureLoaded();
    final raw = _cache[id];
    if (raw == null) return null;
    return SignedSmartisProposal.fromJson(raw);
  }

  @override
  Future<List<SignedSmartisProposal>> listAll() async {
    await _ensureLoaded();
    return _cache.values
        .map(SignedSmartisProposal.fromJson)
        .toList(growable: false);
  }
}
