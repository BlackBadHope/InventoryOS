import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:meta/meta.dart';

/// Maximum allowed HTTP response body size for external enterprise adapters (512 KiB).
const int kMaxAdapterResponseBytes = 512 * 1024;

/// Default TCP/TLS connect timeout for external enterprise adapters.
const Duration kDefaultAdapterConnectTimeout = Duration(seconds: 10);

/// Default total per-request timeout for external enterprise adapters.
const Duration kDefaultAdapterRequestTimeout = Duration(seconds: 15);

final RegExp _safePathSegmentPattern = RegExp(r'^[A-Za-z0-9_\-]+$');

/// Returns true only when [host] is an explicit loopback address (`127.0.0.1`, `localhost`, `::1`).
bool isLoopbackHost(String host) {
  var normalized = host.trim().toLowerCase();
  if (normalized.startsWith('[') && normalized.endsWith(']')) {
    normalized = normalized.substring(1, normalized.length - 1);
  }
  return normalized == '127.0.0.1' || normalized == 'localhost' || normalized == '::1';
}

/// Validates an external adapter [baseUrl]:
/// - Scheme must be `https`, OR `http` strictly on loopback (`127.0.0.1`, `localhost`, `::1`).
/// - Host must be non-empty.
/// - Embedded userinfo (`user:pass@host`) and fragments are rejected.
Uri validateAdapterBaseUrl(Uri baseUrl, {String parameterName = 'baseUrl'}) {
  final scheme = baseUrl.scheme.toLowerCase();
  if (scheme != 'https' && scheme != 'http') {
    throw ArgumentError.value(
      baseUrl.scheme,
      parameterName,
      'Unsupported URL scheme; only https (or http on loopback) is allowed',
    );
  }
  if (baseUrl.host.trim().isEmpty) {
    throw ArgumentError.value(baseUrl.toString(), parameterName, 'Base URL host must not be empty');
  }
  if (baseUrl.userInfo.isNotEmpty) {
    throw ArgumentError(
      'Base URL ($parameterName) must not embed credentials in userInfo',
    );
  }
  if (baseUrl.hasFragment) {
    throw ArgumentError.value(baseUrl.origin, parameterName, 'Base URL must not contain a fragment');
  }
  if (scheme == 'http' && !isLoopbackHost(baseUrl.host)) {
    throw ArgumentError(
      'Non-HTTPS baseUrl is forbidden for non-loopback host "${baseUrl.host}"; use https://',
    );
  }
  return baseUrl;
}

/// Validates a dynamic URL path segment (such as a Stripe PaymentIntent ID) to prevent
/// path traversal or query/fragment injection.
String validateSafePathSegment(String value, {required String parameterName}) {
  final trimmed = value.trim();
  if (trimmed.isEmpty || !_safePathSegmentPattern.hasMatch(trimmed)) {
    throw ArgumentError.value(
      value,
      parameterName,
      'Must contain only ASCII letters, digits, underscores, or hyphens',
    );
  }
  return trimmed;
}

/// Constant-time byte slice comparison to prevent timing side-channel leaks during HMAC verification.
bool constantTimeEqualsBytes(List<int> a, List<int> b) {
  final maxLen = a.length > b.length ? a.length : b.length;
  var diff = a.length ^ b.length;
  for (var i = 0; i < maxLen; i++) {
    final av = i < a.length ? a[i] : 0;
    final bv = i < b.length ? b[i] : 0;
    diff |= av ^ bv;
  }
  return diff == 0;
}

/// Constant-time UTF-8 string comparison.
bool constantTimeEqualsString(String a, String b) =>
    constantTimeEqualsBytes(utf8.encode(a), utf8.encode(b));

/// Removes any configured secrets, normalizes whitespace, and bounds message length
/// before placing upstream error descriptions into exceptions or metadata.
String sanitizeUpstreamMessage(
  String raw,
  Iterable<String> secrets, {
  int maxLength = 240,
}) {
  var sanitized = raw.replaceAll('\r', ' ').replaceAll('\n', ' ').trim();
  for (final secret in secrets) {
    if (secret.isNotEmpty) {
      sanitized = sanitized.replaceAll(secret, '[REDACTED]');
    }
  }
  if (sanitized.length > maxLength) {
    sanitized = '${sanitized.substring(0, maxLength)}...';
  }
  return sanitized;
}

/// Structured, secret-free HTTP exception raised by production external adapters.
class AdapterHttpException implements Exception {
  final String code;
  final String endpoint;
  final int? statusCode;
  final String message;

  const AdapterHttpException({
    required this.code,
    required this.endpoint,
    required this.message,
    this.statusCode,
  });

  @override
  String toString() =>
      'AdapterHttpException(code: $code, status: ${statusCode ?? 'none'}, endpoint: $endpoint): $message';
}

/// Raised when an upstream HTTP response exceeds the configured byte cap (`<= 512 KiB`).
final class HttpResponseTooLargeException extends AdapterHttpException {
  final int maxBytes;
  final int observedBytes;

  const HttpResponseTooLargeException({
    required super.endpoint,
    required this.maxBytes,
    required this.observedBytes,
  }) : super(
          code: 'RESPONSE_TOO_LARGE',
          message: 'Upstream response exceeded maximum allowed size ($observedBytes > $maxBytes bytes)',
        );
}

@immutable
final class BoundedHttpResponse {
  final int statusCode;
  final Map<String, String> headers;
  final Uint8List bodyBytes;

  BoundedHttpResponse({
    required this.statusCode,
    required Map<String, String> headers,
    required this.bodyBytes,
  }) : headers = Map<String, String>.unmodifiable(headers);

  bool get isSuccess => statusCode >= 200 && statusCode < 300;
  bool get isServerError => statusCode >= 500 && statusCode <= 599;

  String get bodyText => utf8.decode(bodyBytes, allowMalformed: true);

  Map<String, Object?> decodeJsonObject({required String endpoint}) {
    if (bodyBytes.isEmpty) {
      return const <String, Object?>{};
    }
    try {
      final decoded = jsonDecode(utf8.decode(bodyBytes));
      if (decoded is Map<String, Object?>) {
        return decoded;
      }
      if (decoded is Map) {
        return decoded.map<String, Object?>(
          (key, value) => MapEntry<String, Object?>(key.toString(), value),
        );
      }
      throw AdapterHttpException(
        code: 'INVALID_JSON',
        endpoint: endpoint,
        statusCode: statusCode,
        message: 'Expected JSON object response from upstream service',
      );
    } on AdapterHttpException {
      rethrow;
    } catch (_) {
      throw AdapterHttpException(
        code: 'INVALID_JSON',
        endpoint: endpoint,
        statusCode: statusCode,
        message: 'Failed to decode JSON response from upstream service',
      );
    }
  }
}

/// Hardened `dart:io` HTTP transport enforcing:
/// - HTTPS on non-loopback hosts,
/// - bounded `connectTimeout` and total `requestTimeout`,
/// - strict response body size cap (`<= 512 KiB`) with streaming cutoff,
/// - disabled auto-redirects so authorization headers cannot leak across redirects.
final class SecureHttpTransport {
  final Uri baseUrl;
  final Duration connectTimeout;
  final Duration requestTimeout;
  final int maxResponseBytes;
  final HttpClient _client;
  final bool _ownsClient;

  SecureHttpTransport({
    required Uri baseUrl,
    this.connectTimeout = kDefaultAdapterConnectTimeout,
    this.requestTimeout = kDefaultAdapterRequestTimeout,
    this.maxResponseBytes = kMaxAdapterResponseBytes,
    HttpClient? httpClient,
  })  : baseUrl = validateAdapterBaseUrl(baseUrl),
        _ownsClient = httpClient == null,
        _client = httpClient ?? HttpClient() {
    if (connectTimeout <= Duration.zero) {
      throw ArgumentError.value(connectTimeout, 'connectTimeout', 'Must be positive');
    }
    if (requestTimeout <= Duration.zero) {
      throw ArgumentError.value(requestTimeout, 'requestTimeout', 'Must be positive');
    }
    if (maxResponseBytes <= 0 || maxResponseBytes > kMaxAdapterResponseBytes) {
      throw ArgumentError.value(
        maxResponseBytes,
        'maxResponseBytes',
        'Must be between 1 and $kMaxAdapterResponseBytes bytes (512 KiB)',
      );
    }
    if (_ownsClient) {
      _client.connectionTimeout = connectTimeout;
      _client.autoUncompress = true;
    }
  }

  /// Joins [endpointPath] onto [baseUrl] preserving any base path prefix.
  Uri resolveEndpoint(String endpointPath, {Map<String, String>? queryParameters}) {
    final basePath = baseUrl.path.endsWith('/') && baseUrl.path.length > 1
        ? baseUrl.path.substring(0, baseUrl.path.length - 1)
        : (baseUrl.path == '/' ? '' : baseUrl.path);
    final suffix = endpointPath.startsWith('/') ? endpointPath : '/$endpointPath';
    return baseUrl.replace(
      path: '$basePath$suffix',
      queryParameters: (queryParameters != null && queryParameters.isNotEmpty)
          ? queryParameters
          : null,
    );
  }

  Future<BoundedHttpResponse> send({
    required String method,
    required String endpointPath,
    Map<String, String>? queryParameters,
    Map<String, String>? headers,
    String? body,
    String? contentType,
  }) async {
    final uri = resolveEndpoint(endpointPath, queryParameters: queryParameters);
    HttpClientRequest? activeRequest;

    Future<BoundedHttpResponse> execute() async {
      final request = await _client.openUrl(method, uri);
      activeRequest = request;
      request.followRedirects = false;
      request.maxRedirects = 0;

      if (headers != null) {
        for (final entry in headers.entries) {
          request.headers.set(entry.key, entry.value);
        }
      }
      if (contentType != null) {
        request.headers.set(HttpHeaders.contentTypeHeader, contentType);
      }

      if (body != null) {
        final payloadBytes = utf8.encode(body);
        request.contentLength = payloadBytes.length;
        request.add(payloadBytes);
      }

      final response = await request.close();
      final declaredLength = response.contentLength;
      if (declaredLength > maxResponseBytes) {
        await _drainAndCancel(response);
        throw HttpResponseTooLargeException(
          endpoint: endpointPath,
          maxBytes: maxResponseBytes,
          observedBytes: declaredLength,
        );
      }

      final responseHeaders = <String, String>{};
      response.headers.forEach((name, values) {
        if (values.isNotEmpty) {
          responseHeaders[name.toLowerCase()] = values.join(', ');
        }
      });

      final bodyBytes = await _readBoundedBody(
        response: response,
        endpointPath: endpointPath,
      );

      return BoundedHttpResponse(
        statusCode: response.statusCode,
        headers: responseHeaders,
        bodyBytes: bodyBytes,
      );
    }

    try {
      return await execute().timeout(requestTimeout);
    } on TimeoutException {
      activeRequest?.abort();
      rethrow;
    }
  }

  Future<Uint8List> _readBoundedBody({
    required HttpClientResponse response,
    required String endpointPath,
  }) {
    final completer = Completer<Uint8List>();
    final builder = BytesBuilder(copy: false);
    var totalBytes = 0;
    late final StreamSubscription<List<int>> sub;

    sub = response.listen(
      (chunk) {
        totalBytes += chunk.length;
        if (totalBytes > maxResponseBytes) {
          unawaited(sub.cancel());
          if (!completer.isCompleted) {
            completer.completeError(
              HttpResponseTooLargeException(
                endpoint: endpointPath,
                maxBytes: maxResponseBytes,
                observedBytes: totalBytes,
              ),
            );
          }
          return;
        }
        builder.add(chunk);
      },
      onDone: () {
        if (!completer.isCompleted) {
          completer.complete(builder.takeBytes());
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!completer.isCompleted) {
          completer.completeError(error, stackTrace);
        }
      },
      cancelOnError: true,
    );

    return completer.future;
  }

  Future<void> _drainAndCancel(HttpClientResponse response) async {
    try {
      final sub = response.listen((_) {});
      await sub.cancel();
    } catch (_) {
      // Best-effort abort of oversized upstream body.
    }
  }

  void close({bool force = false}) {
    if (_ownsClient) {
      _client.close(force: force);
    }
  }

  @override
  String toString() =>
      'SecureHttpTransport(baseUrl: ${baseUrl.origin}, connectTimeout: $connectTimeout, requestTimeout: $requestTimeout, maxResponseBytes: $maxResponseBytes)';
}
