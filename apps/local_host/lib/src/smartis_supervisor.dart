import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:inventory_core/inventory_core.dart';
import 'package:meta/meta.dart';

import 'smartis_llm_client.dart';

/// Multi-tier SMARTIS Supervisor execution tiers.
enum SmartisTier {
  tier0Deterministic('tier_0'),
  tier1SmallLocal('tier_1'),
  tier2HeavyLocal('tier_2'),
  tier3CloudOptIn('tier_3');

  final String wireName;
  const SmartisTier(this.wireName);

  static SmartisTier? tryParse(String? raw) {
    if (raw == null) return null;
    final normalized = raw.trim().toLowerCase();
    for (final v in values) {
      if (v.wireName == normalized) return v;
    }
    return null;
  }
}

/// Configuration for the Multi-Tier SMARTIS Supervisor Cascade.
///
/// Security invariants:
/// - [allowCloudEscalation] defaults to `false` (strict local-first privacy lock).
/// - Non-loopback [tier3CloudUrl] MUST use `https://`.
/// - [tier3ApiKey] is NEVER logged or serialized in status/telemetry output.
@immutable
final class SmartisSupervisorConfig {
  final Uri? tier1LlmUrl;
  final String tier1ModelName;
  final Uri? tier2LlmUrl;
  final String tier2ModelName;
  final Uri? tier3CloudUrl;
  final String tier3ModelName;

  /// Optional bearer API key for Tier 3 cloud endpoint.
  /// NEVER logged, printed, or serialized.
  final String? tier3ApiKey;

  /// Opt-in flag allowing escalation to [tier3CloudUrl] when request is not
  /// marked `privateOnly`. Defaults to `false`.
  final bool allowCloudEscalation;

  /// Minimum confidence required from Tier 1 before escalating to Tier 2.
  final double tier1MinConfidence;

  /// Minimum router confidence required to stay on Tier 0 deterministic path.
  final double tier0MinConfidence;

  /// Optional path to `supervisor_router_v1.json`. When absent or unreadable,
  /// falls back cleanly to the built-in embedded router model.
  final String? routerModelPath;

  /// Timeout for each LLM tier HTTP call.
  final Duration llmTimeout;

  /// Strict maximum HTTP response body size in bytes per LLM call.
  final int maxResponseBytes;

  SmartisSupervisorConfig({
    this.tier1LlmUrl,
    this.tier1ModelName = 'smartis-tier1-local',
    this.tier2LlmUrl,
    this.tier2ModelName = 'smartis-qwen3-4b-cp1',
    this.tier3CloudUrl,
    this.tier3ModelName = 'smartis-cloud-optin',
    this.tier3ApiKey,
    this.allowCloudEscalation = false,
    this.tier1MinConfidence = 0.78,
    this.tier0MinConfidence = 0.80,
    this.routerModelPath,
    this.llmTimeout = const Duration(seconds: 30),
    this.maxResponseBytes = 256 * 1024,
  }) {
    if (tier1LlmUrl != null) {
      validateLlmUrl(tier1LlmUrl!, fieldName: 'tier1LlmUrl');
    }
    if (tier2LlmUrl != null) {
      validateLlmUrl(tier2LlmUrl!, fieldName: 'tier2LlmUrl');
    }
    if (tier3CloudUrl != null) {
      validateTier3CloudUrl(tier3CloudUrl!);
    }
    if (!tier1MinConfidence.isFinite ||
        tier1MinConfidence < 0.0 ||
        tier1MinConfidence > 1.0) {
      throw const DomainError(
        'INVALID_SUPERVISOR_CONFIG',
        'tier1MinConfidence must be between 0.0 and 1.0',
      );
    }
    if (!tier0MinConfidence.isFinite ||
        tier0MinConfidence < 0.0 ||
        tier0MinConfidence > 1.0) {
      throw const DomainError(
        'INVALID_SUPERVISOR_CONFIG',
        'tier0MinConfidence must be between 0.0 and 1.0',
      );
    }
  }

  /// Validates that [url] is a well-formed HTTP/HTTPS URL with no embedded
  /// credentials (`userInfo`).
  static void validateLlmUrl(Uri url, {required String fieldName}) {
    if (url.userInfo.isNotEmpty) {
      throw ArgumentError(
        '$fieldName must not contain embedded credentials (userInfo)',
      );
    }
    final scheme = url.scheme.toLowerCase();
    if ((scheme != 'http' && scheme != 'https') || !url.hasAuthority) {
      throw DomainError(
        'INVALID_LLM_URL',
        '$fieldName must be a valid http(s) URL',
      );
    }
  }

  /// Validates that [url] is a well-formed HTTP/HTTPS URL, contains no embedded
  /// credentials (`userInfo`), and enforces HTTPS for all non-loopback Tier 3
  /// cloud endpoints.
  static void validateTier3CloudUrl(Uri url) {
    if (url.userInfo.isNotEmpty) {
      throw ArgumentError(
        'tier3CloudUrl must not contain embedded credentials (userInfo)',
      );
    }
    final scheme = url.scheme.toLowerCase();
    if ((scheme != 'http' && scheme != 'https') || !url.hasAuthority) {
      throw DomainError(
        'INVALID_CLOUD_URL',
        'tier3CloudUrl must be a valid http(s) URL',
      );
    }
    if (!isLoopbackHost(url.host) && scheme != 'https') {
      throw const DomainError(
        'INSECURE_CLOUD_URL',
        'Non-loopback tier3CloudUrl must use HTTPS',
      );
    }
  }

  /// Returns `true` when [host] refers to a local loopback interface.
  static bool isLoopbackHost(String host) {
    final normalized = host.trim().toLowerCase();
    if (normalized == 'localhost' ||
        normalized == '::1' ||
        normalized == '[::1]') {
      return true;
    }
    final parsed = InternetAddress.tryParse(normalized);
    if (parsed != null && parsed.isLoopback) {
      return true;
    }
    return false;
  }

  bool get hasAnyLlmConfigured =>
      tier1LlmUrl != null ||
      tier2LlmUrl != null ||
      (allowCloudEscalation && tier3CloudUrl != null);

  /// Safe status representation that NEVER exposes [tier3ApiKey] or URL userInfo.
  Map<String, Object?> toSafeStatusJson() => <String, Object?>{
        'tier1Configured': tier1LlmUrl != null,
        'tier1Url': _sanitizeUrlForStatus(tier1LlmUrl),
        'tier1ModelName': tier1ModelName,
        'tier2Configured': tier2LlmUrl != null,
        'tier2Url': _sanitizeUrlForStatus(tier2LlmUrl),
        'tier2ModelName': tier2ModelName,
        'tier3Configured': tier3CloudUrl != null,
        'tier3Url': _sanitizeUrlForStatus(tier3CloudUrl),
        'tier3ModelName': tier3ModelName,
        'tier3ApiKeyConfigured':
            tier3ApiKey != null && tier3ApiKey!.trim().isNotEmpty,
        'allowCloudEscalation': allowCloudEscalation,
        'tier1MinConfidence': tier1MinConfidence,
        'tier0MinConfidence': tier0MinConfidence,
        'routerModelPath': routerModelPath,
      };

  /// Returns a sanitized string (`scheme://host[:port]/path`) with `userInfo`,
  /// query string, and fragment stripped so secrets never leak to logs/status.
  static String sanitizeUrlForLog(Uri uri) {
    return Uri(
      scheme: uri.scheme,
      host: uri.host,
      port: uri.hasPort ? uri.port : null,
      path: uri.path,
    ).toString();
  }

  static String? _sanitizeUrlForStatus(Uri? uri) {
    if (uri == null) return null;
    return sanitizeUrlForLog(uri);
  }
}

/// Extracted features matching the Python `smartis-supervisor-router/v1` pipeline.
@immutable
final class SmartisRouterFeatures {
  final String normalizedText;
  final List<String> words;
  final Map<int, double> sparseTfIdf;
  final List<double> numericValues;
  final Map<String, double> numericByName;

  const SmartisRouterFeatures({
    required this.normalizedText,
    required this.words,
    required this.sparseTfIdf,
    required this.numericValues,
    required this.numericByName,
  });
}

/// Result of scoring a prompt with [SmartisRouterModel].
@immutable
final class SmartisRouterScore {
  final SmartisTier predictedTier;
  final Map<SmartisTier, double> probabilities;
  final double confidence;
  final Map<String, double> numericFeatures;
  final double scoringLatencyMs;
  final String modelSource;
  final String schemaVersion;

  const SmartisRouterScore({
    required this.predictedTier,
    required this.probabilities,
    required this.confidence,
    required this.numericFeatures,
    required this.scoringLatencyMs,
    required this.modelSource,
    required this.schemaVersion,
  });

  Map<String, double> get probabilitiesByWireName => <String, double>{
        for (final entry in probabilities.entries)
          entry.key.wireName: entry.value,
      };
}

/// Pure-Dart zero-dependency TF-IDF + 11 numeric features linear classifier
/// implementing the exact `smartis-supervisor-router/v1` JSON contract.
final class SmartisRouterModel {
  static const String expectedSchemaVersion = 'smartis-supervisor-router/v1';

  static const List<String> canonicalNumericFeatureNames = <String>[
    'char_len_norm',
    'word_count_norm',
    'digit_count_norm',
    'clause_sep_count',
    'has_question_mark',
    'has_currency_or_price',
    'has_risk_keyword',
    'has_multistep_keyword',
    'has_audit_or_compare_keyword',
    'has_non_ascii_ratio',
    'det_parser_matched',
  ];

  static final RegExp _whitespaceRe = RegExp(r'\s+');
  static final RegExp _nonAlnumUnicodeRe =
      RegExp(r'[^\p{L}\p{N}]+', unicode: true);

  static const List<String> _clauseSeparators = <String>[
    ',',
    ';',
    ' and ',
    ' та ',
    ' і ',
    ' и ',
    ' потом ',
    ' потім ',
    ' then ',
    ' та ще ',
  ];

  static final RegExp _currencyOrPriceRe = RegExp(
    r'₴|грн|uah|usd|\$|€|цін|цен|price|кошту|стоит|каса|касс|чек|receipt|поверн|возврат|refund',
    caseSensitive: false,
  );

  static final RegExp _riskKeywordRe = RegExp(
    r'видал|удал|delete|wipe|purge|списа|write.?off|поверн|возврат|refund|роль|role|правах|permission|доступ|access|revok|відклик|сброс|reset|масов|bulk|всіх|всех|all items',
    caseSensitive: false,
  );

  static final RegExp _multistepKeywordRe = RegExp(
    r'потім|потом|then|після|после|after|а також|а также|плюс|plus|та переміст|и перемест|і дода|и добав|одночасно|одновременно',
    caseSensitive: false,
  );

  static final RegExp _auditOrCompareKeywordRe = RegExp(
    r'розбіж|расхожд|discrepanc|аудит|audit|інвентариз|инвентариз|звір|свер|ревіз|ревиз|порівня|сравн|compare|аналіз|анализ|forecast|прогноз|оптиміз|оптимиз|звіт|отчет|report',
    caseSensitive: false,
  );

  final String schemaVersion;
  final List<SmartisTier> classes;
  final int charNgramMin;
  final int charNgramMax;
  final int wordNgramMin;
  final int wordNgramMax;
  final Map<String, int> vocab;
  final List<double> idf;
  final List<String> numericFeatureNames;
  final List<List<double>> weights;
  final List<double> bias;
  final double temperature;
  final List<Map<String, Object?>> parityVectors;
  final String modelSource;

  SmartisRouterModel({
    required this.schemaVersion,
    required this.classes,
    required this.charNgramMin,
    required this.charNgramMax,
    required this.wordNgramMin,
    required this.wordNgramMax,
    required this.vocab,
    required this.idf,
    required this.numericFeatureNames,
    required this.weights,
    required this.bias,
    required this.temperature,
    required this.parityVectors,
    required this.modelSource,
  }) {
    // Pre-compile static regexes once at model load so even the first score()
    // call executes in <1 ms.
    _warmUpRegexes();
  }

  static bool _regexesWarmed = false;
  static void _warmUpRegexes() {
    if (_regexesWarmed) return;
    _regexesWarmed = true;
    const probe = 'проба probe 123';
    probe.replaceAll(_whitespaceRe, ' ').split(_nonAlnumUnicodeRe);
    _currencyOrPriceRe.hasMatch(probe);
    _riskKeywordRe.hasMatch(probe);
    _multistepKeywordRe.hasMatch(probe);
    _auditOrCompareKeywordRe.hasMatch(probe);
  }

  /// Loads and validates a `smartis-supervisor-router/v1` model from decoded JSON.
  factory SmartisRouterModel.fromJson(
    Map<String, Object?> json, {
    String modelSource = 'file',
  }) {
    final schema = json['schema_version'];
    if (schema != expectedSchemaVersion) {
      throw FormatException(
        'Unsupported router schema_version (expected $expectedSchemaVersion)',
      );
    }

    final rawClasses = json['classes'];
    if (rawClasses is! List || rawClasses.length != 4) {
      throw const FormatException(
        'Router model must define exactly 4 classes',
      );
    }
    final classes = <SmartisTier>[];
    final seenClasses = <SmartisTier>{};
    for (final c in rawClasses) {
      final parsed = SmartisTier.tryParse(c is String ? c : null);
      if (parsed == null) {
        throw const FormatException('Unknown router class');
      }
      if (!seenClasses.add(parsed)) {
        throw const FormatException('Duplicate router class in model');
      }
      classes.add(parsed);
    }
    if (seenClasses.length != SmartisTier.values.length) {
      throw const FormatException(
        'Router model classes must cover all 4 canonical tiers',
      );
    }

    final charRange = _parseIntPair(json['char_ngram_range'], const <int>[3, 5]);
    final wordRange = _parseIntPair(json['word_ngram_range'], const <int>[1, 2]);

    final idf = _parseDoubleList(json['idf'], 'idf');

    final rawVocab = json['vocab'];
    if (rawVocab is! Map) {
      throw const FormatException('Router model vocab must be a map');
    }
    if (idf.length != rawVocab.length) {
      throw FormatException(
        'Router idf length (${idf.length}) != vocab length (${rawVocab.length})',
      );
    }
    final vocab = <String, int>{};
    final seenVocabIndices = <int>{};
    for (final entry in rawVocab.entries) {
      final key = entry.key;
      final idx = entry.value;
      if (key is! String || idx is! int) {
        throw const FormatException(
          'Router vocab entries must map String keys to int indices',
        );
      }
      if (idx < 0 || idx >= idf.length) {
        throw FormatException(
          'Router vocab index out of bounds: $idx (idf length ${idf.length})',
        );
      }
      if (!seenVocabIndices.add(idx)) {
        throw FormatException('Duplicate router vocab index: $idx');
      }
      vocab[key] = idx;
    }

    final rawNumNames = json['numeric_features'];
    final numNames = rawNumNames is List
        ? rawNumNames.map((e) => e.toString()).toList(growable: false)
        : canonicalNumericFeatureNames;
    if (numNames.length != canonicalNumericFeatureNames.length) {
      throw FormatException(
        'Router numeric_features must have length ${canonicalNumericFeatureNames.length}',
      );
    }

    final expectedCols = vocab.length + numNames.length;
    final rawWeights = json['weights'];
    if (rawWeights is! List || rawWeights.length != classes.length) {
      throw const FormatException('Router weights must have 4 rows');
    }
    final weights = <List<double>>[];
    for (var i = 0; i < rawWeights.length; i++) {
      final row = _parseDoubleList(rawWeights[i], 'weights[$i]');
      if (row.length != expectedCols) {
        throw FormatException(
          'Router weights[$i] length (${row.length}) != V+11 ($expectedCols)',
        );
      }
      weights.add(row);
    }

    final bias = _parseDoubleList(json['bias'], 'bias');
    if (bias.length != classes.length) {
      throw const FormatException('Router bias must have length 4');
    }

    final rawTemp = json['temperature'];
    final double temperature;
    if (rawTemp == null) {
      temperature = 1.0;
    } else if (rawTemp is num) {
      temperature = rawTemp.toDouble();
    } else {
      throw const FormatException(
        'Router temperature must be a positive finite number',
      );
    }
    if (!temperature.isFinite || temperature <= 0.0) {
      throw const FormatException(
        'Router temperature must be positive and finite',
      );
    }

    final rawParity = json['parity_vectors'];
    final parityVectors = <Map<String, Object?>>[];
    if (rawParity is List) {
      for (final item in rawParity) {
        if (item is Map) {
          parityVectors.add(
            item.map((k, v) => MapEntry(k.toString(), v)),
          );
        }
      }
    }

    return SmartisRouterModel(
      schemaVersion: expectedSchemaVersion,
      classes: List<SmartisTier>.unmodifiable(classes),
      charNgramMin: charRange[0],
      charNgramMax: charRange[1],
      wordNgramMin: wordRange[0],
      wordNgramMax: wordRange[1],
      vocab: Map<String, int>.unmodifiable(vocab),
      idf: List<double>.unmodifiable(idf),
      numericFeatureNames: List<String>.unmodifiable(numNames),
      weights: List<List<double>>.unmodifiable(weights),
      bias: List<double>.unmodifiable(bias),
      temperature: temperature,
      parityVectors: List<Map<String, Object?>>.unmodifiable(parityVectors),
      modelSource: modelSource,
    );
  }

  /// Synchronously loads a router model from [path], or returns
  /// [SmartisRouterModel.embeddedFallback] if [path] is null, missing,
  /// unreadable, or malformed.
  static SmartisRouterModel loadOrFallback(
    String? path, {
    void Function(String warning)? onWarning,
  }) {
    if (path == null || path.trim().isEmpty) {
      return SmartisRouterModel.embeddedFallback();
    }
    void emitWarning(String reason) {
      final msg =
          '[smartis-supervisor] Router model load failed ($reason); using embedded fallback.';
      if (onWarning != null) {
        onWarning(msg);
      } else {
        stderr.writeln(msg);
      }
    }

    try {
      final file = File(path.trim());
      if (!file.existsSync()) {
        return SmartisRouterModel.embeddedFallback();
      }
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) {
        throw const FormatException('Router model JSON root must be an object');
      }
      final map = decoded.map((k, v) => MapEntry(k.toString(), v));
      return SmartisRouterModel.fromJson(map, modelSource: 'file');
    } on FormatException {
      emitWarning('invalid_format');
      return SmartisRouterModel.embeddedFallback();
    } on FileSystemException {
      emitWarning('io_error');
      return SmartisRouterModel.embeddedFallback();
    } on ArgumentError {
      emitWarning('invalid_argument');
      return SmartisRouterModel.embeddedFallback();
    } on TypeError {
      emitWarning('type_error');
      return SmartisRouterModel.embeddedFallback();
    } on DomainError {
      emitWarning('invalid_model');
      return SmartisRouterModel.embeddedFallback();
    }
  }

  /// Built-in zero-dependency fallback router model operating on the exact
  /// 11 numeric features (empty TF-IDF vocab `V=0`), ensuring unit tests and
  /// offline deployments work seamlessly even without `supervisor_router_v1.json`.
  factory SmartisRouterModel.embeddedFallback() {
    // Columns (11 numeric features):
    // 0: char_len_norm
    // 1: word_count_norm
    // 2: digit_count_norm
    // 3: clause_sep_count
    // 4: has_question_mark
    // 5: has_currency_or_price
    // 6: has_risk_keyword
    // 7: has_multistep_keyword
    // 8: has_audit_or_compare_keyword
    // 9: has_non_ascii_ratio
    // 10: det_parser_matched
    return SmartisRouterModel(
      schemaVersion: expectedSchemaVersion,
      classes: const <SmartisTier>[
        SmartisTier.tier0Deterministic,
        SmartisTier.tier1SmallLocal,
        SmartisTier.tier2HeavyLocal,
        SmartisTier.tier3CloudOptIn,
      ],
      charNgramMin: 3,
      charNgramMax: 5,
      wordNgramMin: 1,
      wordNgramMax: 2,
      vocab: const <String, int>{},
      idf: const <double>[],
      numericFeatureNames: canonicalNumericFeatureNames,
      weights: const <List<double>>[
        // tier_0: strongly favors det_parser_matched on simple low-risk prompts
        <double>[-1.2, -1.0, 0.2, -3.5, -1.5, -2.5, -6.0, -6.0, -5.0, 0.0, 6.0],
        // tier_1: colloquial single-step prompts not matched by det parser
        <double>[-0.8, -0.5, 0.0, -2.5, 0.5, -1.0, -5.0, -5.0, -3.5, 0.0, -2.5],
        // tier_2: high-risk, multi-step, currency/price, or moderate complexity
        <double>[0.8, 0.8, 0.2, 2.5, 0.4, 2.8, 6.0, 5.5, 1.5, 0.0, -1.5],
        // tier_3: deep audit / comparison / forecast / multi-clause analytical
        <double>[2.0, 1.8, 0.0, 2.0, 1.0, 0.8, -1.0, 0.5, 6.0, 0.0, -3.0],
      ],
      bias: const <double>[-2.0, 1.5, -0.5, -2.8],
      temperature: 1.0,
      parityVectors: const <Map<String, Object?>>[],
      modelSource: 'embedded_fallback',
    );
  }

  /// Extracts TF-IDF (L2-normalized) and the exact 11 numeric features from
  /// [text] matching the Python `smartis-supervisor-router/v1` specification.
  SmartisRouterFeatures extractFeatures(
    String text, {
    required bool detMatched,
  }) {
    final s = text.trim().toLowerCase().replaceAll(_whitespaceRe, ' ');
    final words = s
        .split(_nonAlnumUnicodeRe)
        .where((w) => w.isNotEmpty)
        .toList(growable: false);

    final counts = <int, int>{};
    if (vocab.isNotEmpty) {
      // Word n-grams
      for (var n = wordNgramMin; n <= wordNgramMax; n++) {
        if (n <= 0 || words.length < n) continue;
        for (var i = 0; i <= words.length - n; i++) {
          final key = n == 1
              ? 'w:${words[i]}'
              : 'w:${words.sublist(i, i + n).join('_')}';
          final idx = vocab[key];
          if (idx != null) {
            counts[idx] = (counts[idx] ?? 0) + 1;
          }
        }
      }

      // Char n-grams per word token padded as `^$t$`
      for (final token in words) {
        final padded = '^$token\$';
        final pLen = padded.length;
        for (var n = charNgramMin; n <= charNgramMax; n++) {
          if (n <= 0 || pLen < n) continue;
          for (var i = 0; i <= pLen - n; i++) {
            final key = 'c:${padded.substring(i, i + n)}';
            final idx = vocab[key];
            if (idx != null) {
              counts[idx] = (counts[idx] ?? 0) + 1;
            }
          }
        }
      }
    }

    // TF-IDF weighting + L2 normalization
    final sparseTfIdf = <int, double>{};
    if (counts.isNotEmpty) {
      var sqSum = 0.0;
      for (final entry in counts.entries) {
        final val = entry.value * idf[entry.key];
        sparseTfIdf[entry.key] = val;
        sqSum += val * val;
      }
      final norm = math.sqrt(sqSum);
      if (norm > 0.0) {
        for (final key in sparseTfIdf.keys.toList(growable: false)) {
          sparseTfIdf[key] = sparseTfIdf[key]! / norm;
        }
      }
    }

    // 11 numeric features in exact order
    var digitCount = 0;
    var nonAsciiCount = 0;
    final codeUnits = s.codeUnits;
    for (var i = 0; i < codeUnits.length; i++) {
      final cu = codeUnits[i];
      if (cu >= 48 && cu <= 57) {
        digitCount++;
      }
      if (cu > 127) {
        nonAsciiCount++;
      }
    }

    var clauseCount = 0;
    for (final sep in _clauseSeparators) {
      clauseCount += _countNonOverlapping(s, sep);
    }

    final charLenNorm = math.min(s.length / 200.0, 1.0);
    final wordCountNorm = math.min(words.length / 30.0, 1.0);
    final digitCountNorm = math.min(digitCount / 12.0, 1.0);
    final clauseSepCount = math.min(clauseCount / 4.0, 1.0);
    final hasQuestionMark = s.contains('?') ? 1.0 : 0.0;
    final hasCurrencyOrPrice = _currencyOrPriceRe.hasMatch(s) ? 1.0 : 0.0;
    final hasRiskKeyword = _riskKeywordRe.hasMatch(s) ? 1.0 : 0.0;
    final hasMultistepKeyword = _multistepKeywordRe.hasMatch(s) ? 1.0 : 0.0;
    final hasAuditOrCompareKeyword =
        _auditOrCompareKeywordRe.hasMatch(s) ? 1.0 : 0.0;
    final hasNonAsciiRatio = nonAsciiCount / math.max(1, s.length);
    final detParserMatched = detMatched ? 1.0 : 0.0;

    final numericValues = <double>[
      charLenNorm,
      wordCountNorm,
      digitCountNorm,
      clauseSepCount,
      hasQuestionMark,
      hasCurrencyOrPrice,
      hasRiskKeyword,
      hasMultistepKeyword,
      hasAuditOrCompareKeyword,
      hasNonAsciiRatio,
      detParserMatched,
    ];

    final numericByName = <String, double>{
      for (var i = 0; i < canonicalNumericFeatureNames.length; i++)
        canonicalNumericFeatureNames[i]: numericValues[i],
    };

    return SmartisRouterFeatures(
      normalizedText: s,
      words: words,
      sparseTfIdf: sparseTfIdf,
      numericValues: numericValues,
      numericByName: numericByName,
    );
  }

  /// Scores [text] and returns calibrated tier probabilities in `<5 ms`.
  SmartisRouterScore score(
    String text, {
    required bool detMatched,
  }) {
    final sw = Stopwatch()..start();
    final features = extractFeatures(text, detMatched: detMatched);
    final vLen = vocab.length;

    final logits = List<double>.filled(classes.length, 0.0);
    var maxLogit = double.negativeInfinity;

    for (var c = 0; c < classes.length; c++) {
      final wRow = weights[c];
      var dot = 0.0;
      for (final entry in features.sparseTfIdf.entries) {
        dot += wRow[entry.key] * entry.value;
      }
      for (var j = 0; j < features.numericValues.length; j++) {
        dot += wRow[vLen + j] * features.numericValues[j];
      }
      final logit = (dot + bias[c]) / temperature;
      logits[c] = logit;
      if (logit > maxLogit) {
        maxLogit = logit;
      }
    }

    // Numerically stable softmax
    final exps = List<double>.filled(classes.length, 0.0);
    var sumExp = 0.0;
    for (var c = 0; c < classes.length; c++) {
      final e = math.exp(logits[c] - maxLogit);
      exps[c] = e;
      sumExp += e;
    }

    final probs = <SmartisTier, double>{};
    var bestIdx = 0;
    var bestProb = -1.0;
    for (var c = 0; c < classes.length; c++) {
      final p = exps[c] / sumExp;
      probs[classes[c]] = p;
      if (p > bestProb) {
        bestProb = p;
        bestIdx = c;
      }
    }

    sw.stop();
    return SmartisRouterScore(
      predictedTier: classes[bestIdx],
      probabilities: Map<SmartisTier, double>.unmodifiable(probs),
      confidence: bestProb,
      numericFeatures: Map<String, double>.unmodifiable(features.numericByName),
      scoringLatencyMs: sw.elapsedMicroseconds / 1000.0,
      modelSource: modelSource,
      schemaVersion: schemaVersion,
    );
  }

  static int _countNonOverlapping(String haystack, String needle) {
    if (needle.isEmpty) return 0;
    var count = 0;
    var start = 0;
    while (true) {
      final idx = haystack.indexOf(needle, start);
      if (idx == -1) break;
      count++;
      start = idx + needle.length;
    }
    return count;
  }

  static List<int> _parseIntPair(Object? raw, List<int> fallback) {
    if (raw is List && raw.length == 2 && raw[0] is num && raw[1] is num) {
      return <int>[(raw[0] as num).toInt(), (raw[1] as num).toInt()];
    }
    return fallback;
  }

  static List<double> _parseDoubleList(Object? raw, String field) {
    if (raw is! List) {
      throw FormatException('Router field "$field" must be a list of numbers');
    }
    final out = <double>[];
    for (final v in raw) {
      if (v is! num || !v.isFinite) {
        throw FormatException(
          'Router field "$field" contains non-finite number',
        );
      }
      out.add(v.toDouble());
    }
    return out;
  }
}

/// Decision produced by [SmartisSupervisorRouter.route] after applying hard
/// safety/risk overrides and the Tier 3 privacy lock.
@immutable
final class SmartisRoutingDecision {
  final SmartisRouterScore score;
  final SmartisTier routedTier;
  final SmartisTier targetTier;
  final bool privacyBlockedCloud;
  final String? policyOverrideReason;

  const SmartisRoutingDecision({
    required this.score,
    required this.routedTier,
    required this.targetTier,
    required this.privacyBlockedCloud,
    this.policyOverrideReason,
  });
}

/// Applies the learned [SmartisRouterModel] plus non-bypassable hard safety,
/// multi-step, confidence, and Tier 3 privacy lock policies.
final class SmartisSupervisorRouter {
  /// Separate hard safety-policy guardrail regex (decoupled from the ML
  /// feature extractor in [SmartisRouterModel] so Python/Dart feature parity
  /// remains 100% exact).
  static final RegExp _policyHighRiskRe = RegExp(
    r'видал|удал|delete|wipe|purge|списа|витрат|расход|consume|write.?off|поверн|возврат|refund|роль|ролей|ролі|role|права|правах|permission|доступ|access|revok|відклик|сброс|reset|масов|bulk|всіх|всех|all items',
    caseSensitive: false,
  );

  final SmartisRouterModel model;

  SmartisSupervisorRouter({SmartisRouterModel? model})
      : model = model ?? SmartisRouterModel.embeddedFallback();

  factory SmartisSupervisorRouter.fromConfig(SmartisSupervisorConfig config) {
    return SmartisSupervisorRouter(
      model: SmartisRouterModel.loadOrFallback(config.routerModelPath),
    );
  }

  /// Routes [input] through the learned model and enforces hard safety/privacy
  /// guardrails that cannot be bypassed by model weights.
  SmartisRoutingDecision route({
    required String input,
    required bool detMatched,
    required SmartisSupervisorConfig config,
    bool privateOnly = false,
    bool detHighRisk = false,
  }) {
    final score = model.score(input, detMatched: detMatched);
    final routedTier = score.predictedTier;
    var targetTier = routedTier;
    String? policyOverrideReason;
    var privacyBlockedCloud = false;

    final hasRiskKeyword =
        (score.numericFeatures['has_risk_keyword'] ?? 0.0) > 0.0 ||
            _policyHighRiskRe.hasMatch(input);
    final hasRisk = detHighRisk || hasRiskKeyword;
    final hasMultistep =
        (score.numericFeatures['has_multistep_keyword'] ?? 0.0) > 0.0;

    // Hard Safety & Risk Policy Override (cannot be bypassed by model weights):
    // High-risk keywords, high-risk deterministic intents, or multi-step
    // connectors CANNOT stop at Tier 0 or Tier 1.
    if (hasRisk || hasMultistep) {
      if (targetTier == SmartisTier.tier0Deterministic ||
          targetTier == SmartisTier.tier1SmallLocal) {
        targetTier = SmartisTier.tier2HeavyLocal;
        policyOverrideReason = hasRisk && hasMultistep
            ? 'high_risk_and_multistep'
            : detHighRisk && !hasRiskKeyword
                ? 'high_risk_det_intent'
                : hasRisk
                    ? 'high_risk_keyword'
                    : 'multistep_connector';
      }
    }

    // Tier 0 guard: cannot stop at Tier 0 unless deterministic parser actually
    // matched AND router confidence meets tier0MinConfidence.
    if (targetTier == SmartisTier.tier0Deterministic &&
        (!detMatched || score.confidence < config.tier0MinConfidence)) {
      targetTier = config.tier1LlmUrl != null
          ? SmartisTier.tier1SmallLocal
          : SmartisTier.tier2HeavyLocal;
      policyOverrideReason ??=
          !detMatched ? 'det_parser_unmatched' : 'tier0_low_confidence';
    }

    // Tier 3 Privacy Lock:
    // Cloud endpoint is ONLY ever allowed when allowCloudEscalation == true
    // AND tier3CloudUrl != null AND privateOnly != true.
    if (targetTier == SmartisTier.tier3CloudOptIn) {
      final cloudAllowed = config.allowCloudEscalation &&
          config.tier3CloudUrl != null &&
          !privateOnly;
      if (!cloudAllowed) {
        privacyBlockedCloud = true;
        targetTier = SmartisTier.tier2HeavyLocal;
        policyOverrideReason ??= privateOnly
            ? 'privacy_lock_private_only'
            : !config.allowCloudEscalation
                ? 'privacy_lock_cloud_disabled'
                : 'privacy_lock_cloud_unconfigured';
      }
    }

    return SmartisRoutingDecision(
      score: score,
      routedTier: routedTier,
      targetTier: targetTier,
      privacyBlockedCloud: privacyBlockedCloud,
      policyOverrideReason: policyOverrideReason,
    );
  }
}

/// Telemetry attached to every `/v1/smartis/interpret` response when routed
/// through [SmartisSupervisor].
@immutable
final class SmartisSupervisorTelemetry {
  final SmartisTier routedTier;
  final SmartisTier targetTier;
  final SmartisTier executedTier;
  final String? escalatedFrom;
  final String? escalationReason;
  final bool privacyBlockedCloud;
  final String? policyOverrideReason;
  final List<String> fallbackChain;
  final double routerLatencyMs;
  final double totalLatencyMs;
  final double routerConfidence;
  final Map<String, double> routerProbabilities;
  final String modelSource;
  final String schemaVersion;

  SmartisSupervisorTelemetry({
    required this.routedTier,
    required this.targetTier,
    required this.executedTier,
    required this.privacyBlockedCloud,
    required List<String> fallbackChain,
    required this.routerLatencyMs,
    required this.totalLatencyMs,
    required this.routerConfidence,
    required Map<String, double> routerProbabilities,
    required this.modelSource,
    required this.schemaVersion,
    this.escalatedFrom,
    this.escalationReason,
    this.policyOverrideReason,
  })  : fallbackChain = List<String>.unmodifiable(fallbackChain),
        routerProbabilities =
            Map<String, double>.unmodifiable(routerProbabilities);

  Map<String, Object?> toJson() => <String, Object?>{
        'routedTier': routedTier.wireName,
        'targetTier': targetTier.wireName,
        'executedTier': executedTier.wireName,
        if (escalatedFrom != null) 'escalatedFrom': escalatedFrom,
        if (escalationReason != null) 'escalationReason': escalationReason,
        'privacyBlockedCloud': privacyBlockedCloud,
        if (policyOverrideReason != null)
          'policyOverrideReason': policyOverrideReason,
        'fallbackChain': fallbackChain,
        'routerLatencyMs': double.parse(routerLatencyMs.toStringAsFixed(3)),
        'totalLatencyMs': double.parse(totalLatencyMs.toStringAsFixed(3)),
        'routerConfidence': double.parse(routerConfidence.toStringAsFixed(6)),
        'routerProbabilities': routerProbabilities.map(
          (k, v) => MapEntry(k, double.parse(v.toStringAsFixed(6))),
        ),
        'modelSource': modelSource,
        'schemaVersion': schemaVersion,
      };
}

/// Combined result of [SmartisSupervisor.interpret].
@immutable
final class SmartisSupervisorResult {
  final SmartisInterpretationResult interpretation;
  final SmartisSupervisorTelemetry telemetry;

  const SmartisSupervisorResult({
    required this.interpretation,
    required this.telemetry,
  });
}

/// In-memory counters exposed via `/v1/host/status`.
final class SmartisSupervisorStats {
  int totalRequests = 0;
  int tier0Count = 0;
  int tier1Count = 0;
  int tier2Count = 0;
  int tier3Count = 0;
  int escalationsCount = 0;
  int privacyBlockedCloudCount = 0;
  int fallbackCount = 0;

  void record(SmartisSupervisorTelemetry t) {
    totalRequests++;
    switch (t.executedTier) {
      case SmartisTier.tier0Deterministic:
        tier0Count++;
      case SmartisTier.tier1SmallLocal:
        tier1Count++;
      case SmartisTier.tier2HeavyLocal:
        tier2Count++;
      case SmartisTier.tier3CloudOptIn:
        tier3Count++;
    }
    if (t.escalatedFrom != null) {
      escalationsCount++;
    }
    if (t.privacyBlockedCloud) {
      privacyBlockedCloudCount++;
    }
    if (t.fallbackChain.isNotEmpty) {
      fallbackCount++;
    }
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'totalRequests': totalRequests,
        'executedByTier': <String, int>{
          SmartisTier.tier0Deterministic.wireName: tier0Count,
          SmartisTier.tier1SmallLocal.wireName: tier1Count,
          SmartisTier.tier2HeavyLocal.wireName: tier2Count,
          SmartisTier.tier3CloudOptIn.wireName: tier3Count,
        },
        'escalationsCount': escalationsCount,
        'privacyBlockedCloudCount': privacyBlockedCloudCount,
        'fallbackCount': fallbackCount,
      };
}

/// Production Multi-Tier SMARTIS Supervisor Cascade
/// (`Tier 0 -> Tier 1 -> Tier 2 -> Tier 3 opt-in`).
///
/// Guarantees:
/// - Zero DB mutation (only produces drafts / proposals via [SmartisHostService]).
/// - Automatic Tier 1 -> Tier 2 escalation on low confidence, invalid schema,
///   unknown action, error/timeout, or high-risk action.
/// - Strict Tier 3 privacy lock (opt-in only, HTTPS enforced for non-loopback,
///   blocked when `privateOnly == true`).
/// - Fail-open offline degradation when any or all LLM servers are unreachable.
final class SmartisSupervisor {
  static const Set<SmartisIntent> _highRiskIntents = <SmartisIntent>{
    SmartisIntent.softDeleteEntity,
    SmartisIntent.revokeCode,
    SmartisIntent.consumeItem,
    SmartisIntent.fulfillReservation,
  };

  static final RegExp _highRiskRawActionRe = RegExp(
    r'^(delete_|soft_delete|refund|revoke_|bulk_|write_?off|consume_|role_)',
    caseSensitive: false,
  );

  final SmartisSupervisorConfig config;
  final SmartisSupervisorRouter router;
  final DeterministicSmartisInterpreter deterministicInterpreter;
  final SmartisLlmClient? tier1Client;
  final SmartisLlmClient? tier2Client;
  final SmartisLlmClient? tier3Client;
  final SmartisSupervisorStats stats = SmartisSupervisorStats();

  SmartisSupervisor({
    required this.config,
    SmartisSupervisorRouter? router,
    DeterministicSmartisInterpreter? deterministicInterpreter,
    SmartisLlmClient? tier1Client,
    SmartisLlmClient? tier2Client,
    SmartisLlmClient? tier3Client,
  })  : router = router ?? SmartisSupervisorRouter.fromConfig(config),
        deterministicInterpreter =
            deterministicInterpreter ?? DeterministicSmartisInterpreter(),
        tier1Client = tier1Client ??
            (config.tier1LlmUrl == null
                ? null
                : SmartisLlmClient(
                    config: SmartisLlmConfig(
                      baseUrl: config.tier1LlmUrl,
                      modelName: config.tier1ModelName,
                      timeout: config.llmTimeout,
                      maxResponseBytes: config.maxResponseBytes,
                    ),
                    deterministicInterpreter: deterministicInterpreter,
                  )),
        tier2Client = tier2Client ??
            (config.tier2LlmUrl == null
                ? null
                : SmartisLlmClient(
                    config: SmartisLlmConfig(
                      baseUrl: config.tier2LlmUrl,
                      modelName: config.tier2ModelName,
                      timeout: config.llmTimeout,
                      maxResponseBytes: config.maxResponseBytes,
                    ),
                    deterministicInterpreter: deterministicInterpreter,
                  )),
        tier3Client = tier3Client ??
            (config.tier3CloudUrl == null
                ? null
                : SmartisLlmClient(
                    config: SmartisLlmConfig(
                      baseUrl: config.tier3CloudUrl,
                      modelName: config.tier3ModelName,
                      timeout: config.llmTimeout,
                      maxResponseBytes: config.maxResponseBytes,
                      apiKey: config.tier3ApiKey,
                    ),
                    deterministicInterpreter: deterministicInterpreter,
                  ));

  /// Safe status payload for `/v1/host/status` (NEVER contains secrets).
  Map<String, Object?> toSafeStatusJson() => <String, Object?>{
        'enabled': true,
        'schemaVersion': router.model.schemaVersion,
        'modelSource': router.model.modelSource,
        'config': config.toSafeStatusJson(),
        'stats': stats.toJson(),
      };

  /// Executes the multi-tier cascade for [input] without mutating any state.
  Future<SmartisSupervisorResult> interpret({
    required String input,
    required InventoryAutomationContext context,
    String? languageHint,
    bool privateOnly = false,
  }) async {
    final totalSw = Stopwatch()..start();
    final trimmedInput = input.trim();

    // Pre-check deterministic parser once for `det_parser_matched` feature
    // and zero-overhead Tier 0 fast-path.
    final detDraft = deterministicInterpreter.draft(trimmedInput, context);
    final detMatched = detDraft.status == SmartisDraftStatus.ready;
    final detHighRisk = detDraft.intent != SmartisIntent.unsupported &&
        (_highRiskIntents.contains(detDraft.intent) ||
            _highRiskRawActionRe.hasMatch(detDraft.intent.wireName));

    final decision = router.route(
      input: trimmedInput,
      detMatched: detMatched,
      config: config,
      privateOnly: privateOnly,
      detHighRisk: detHighRisk,
    );

    final fallbackChain = <String>[];
    String? escalatedFrom;
    String? escalationReason;
    late SmartisInterpretationResult finalResult;
    late SmartisTier executedTier;

    SmartisInterpretationResult buildDeterministicResult({
      String? fallbackReason,
    }) {
      final action = detDraft.status == SmartisDraftStatus.ready
          ? SmartisLlmAction.propose
          : SmartisLlmAction.none;
      return SmartisInterpretationResult(
        source: SmartisInterpretationSource.deterministicOffline,
        action: action,
        draft: detDraft,
        requiresConfirmation: detDraft.status == SmartisDraftStatus.ready,
        modelName: 'smartis-tier0-deterministic',
        fallbackReason: fallbackReason,
      );
    }

    Future<void> runTier2OrFailOpen() async {
      final t2 = tier2Client;
      if (t2 == null || !t2.config.isConfigured) {
        fallbackChain.add('tier_2:unconfigured');
        finalResult = buildDeterministicResult(
          fallbackReason: 'tier2_unconfigured',
        );
        executedTier = SmartisTier.tier0Deterministic;
        return;
      }

      final r2 = await t2.interpret(
        input: trimmedInput,
        context: context,
        languageHint: languageHint,
      );
      if (r2.source == SmartisInterpretationSource.llmGguf) {
        finalResult = r2;
        executedTier = SmartisTier.tier2HeavyLocal;
        return;
      }

      // Tier 2 failed / offline / timeout -> fail-open to Tier 0 deterministic
      fallbackChain.add('tier_2:${r2.fallbackReason ?? "error"}');
      finalResult = r2;
      executedTier = SmartisTier.tier0Deterministic;
    }

    switch (decision.targetTier) {
      case SmartisTier.tier0Deterministic:
        finalResult = buildDeterministicResult();
        executedTier = SmartisTier.tier0Deterministic;

      case SmartisTier.tier1SmallLocal:
        final t1 = tier1Client;
        if (t1 == null || !t1.config.isConfigured) {
          fallbackChain.add('tier_1:unconfigured');
          await runTier2OrFailOpen();
        } else {
          final r1 = await t1.interpret(
            input: trimmedInput,
            context: context,
            languageHint: languageHint,
          );
          final tier1EscReason = _checkTier1Escalation(r1);
          if (tier1EscReason == null) {
            finalResult = r1;
            executedTier = SmartisTier.tier1SmallLocal;
          } else {
            escalatedFrom = SmartisTier.tier1SmallLocal.wireName;
            escalationReason = tier1EscReason;
            fallbackChain.add('tier_1:$tier1EscReason');
            await runTier2OrFailOpen();
          }
        }

      case SmartisTier.tier2HeavyLocal:
        await runTier2OrFailOpen();

      case SmartisTier.tier3CloudOptIn:
        // Double-check privacy lock invariant at execution boundary.
        final cloudAllowed = config.allowCloudEscalation &&
            tier3Client != null &&
            tier3Client!.config.isConfigured &&
            !privateOnly;
        if (!cloudAllowed) {
          fallbackChain.add('tier_3:privacy_blocked');
          await runTier2OrFailOpen();
        } else {
          final r3 = await tier3Client!.interpret(
            input: trimmedInput,
            context: context,
            languageHint: languageHint,
          );
          if (r3.source == SmartisInterpretationSource.llmGguf) {
            finalResult = r3;
            executedTier = SmartisTier.tier3CloudOptIn;
          } else {
            fallbackChain.add('tier_3:${r3.fallbackReason ?? "error"}');
            await runTier2OrFailOpen();
          }
        }
    }

    totalSw.stop();
    final telemetry = SmartisSupervisorTelemetry(
      routedTier: decision.routedTier,
      targetTier: decision.targetTier,
      executedTier: executedTier,
      escalatedFrom: escalatedFrom,
      escalationReason: escalationReason,
      privacyBlockedCloud: decision.privacyBlockedCloud,
      policyOverrideReason: decision.policyOverrideReason,
      fallbackChain: fallbackChain,
      routerLatencyMs: decision.score.scoringLatencyMs,
      totalLatencyMs: totalSw.elapsedMicroseconds / 1000.0,
      routerConfidence: decision.score.confidence,
      routerProbabilities: decision.score.probabilitiesByWireName,
      modelSource: decision.score.modelSource,
      schemaVersion: decision.score.schemaVersion,
    );
    stats.record(telemetry);

    return SmartisSupervisorResult(
      interpretation: finalResult,
      telemetry: telemetry,
    );
  }

  /// Evaluates whether a Tier 1 result MUST be escalated to Tier 2.
  /// Returns a non-null escalation reason string if escalation is required,
  /// or `null` if the Tier 1 result is safe and confident to accept.
  String? _checkTier1Escalation(SmartisInterpretationResult r1) {
    // 1. Network error, timeout, HTTP error, invalid JSON/schema, oversized body
    if (r1.source != SmartisInterpretationSource.llmGguf) {
      return 'tier1_${r1.fallbackReason ?? "error"}';
    }

    // 2. High-risk action emitted (either valid CP1 high-risk intent or raw
    //    rejected high-risk action name like delete_*, refund, revoke_*, bulk_*, write_off)
    if (_isHighRiskAction(r1)) {
      return 'tier1_high_risk_action';
    }

    // 3. Unknown / disallowed action or intent
    if (r1.rejectedIntent != null) {
      return 'tier1_unknown_action';
    }

    // 4. Invalid, missing, or low confidence
    if (r1.invalidConfidence) {
      return 'tier1_invalid_confidence';
    }
    if (r1.confidence == null) {
      return 'tier1_missing_confidence';
    }
    if (r1.confidence! < config.tier1MinConfidence) {
      return 'tier1_low_confidence';
    }

    // 5. Invalid schema / unsupported / none action
    if (r1.action == SmartisLlmAction.none) {
      return 'tier1_none_action';
    }
    if ((r1.action == SmartisLlmAction.propose ||
            r1.action == SmartisLlmAction.confirm) &&
        r1.draft.status != SmartisDraftStatus.ready) {
      return 'tier1_draft_${r1.draft.status.name}';
    }

    return null;
  }

  static bool _isHighRiskAction(SmartisInterpretationResult result) {
    if (_highRiskIntents.contains(result.draft.intent)) {
      return true;
    }
    final rejected = result.rejectedIntent;
    if (rejected != null && _highRiskRawActionRe.hasMatch(rejected.trim())) {
      return true;
    }
    return false;
  }
}
