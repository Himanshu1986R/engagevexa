/// HTTP client for the SDK API. Only the configured endpoint is ever contacted.
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../core/analytics_client.dart' show sdkVersion;

/// What to do with a request's data after the call.
enum SendResult {
  /// Accepted.
  ok,

  /// Temporary failure (network, timeout, 429, 5xx): keep and retry.
  retry,

  /// Permanent rejection (other 4xx): drop, retrying cannot help.
  drop,
}

/// Outcome of a call.
final class ApiResponse {
  /// Creates a response.
  const ApiResponse(this.result, {this.json, this.retryAfter, this.statusCode});

  /// What to do next.
  final SendResult result;

  /// Decoded JSON body, when any.
  final Object? json;

  /// Server-requested wait (Retry-After), when given.
  final Duration? retryAfter;

  /// HTTP status, or null when the request never got a response.
  final int? statusCode;
}

/// Posts JSON to `<endpoint>/api/v1/<path>` with the ingestion key.
final class ApiClient {
  /// Creates a client.
  ApiClient(
    this.endpoint,
    this.apiKey, {
    http.Client? client,
    this.timeout = const Duration(seconds: 15),
  }) : _client = client ?? http.Client();

  /// API origin.
  final Uri endpoint;

  /// Ingestion key.
  final String apiKey;

  /// Per-request timeout (15 s).
  final Duration timeout;

  final http.Client _client;

  /// Sends [body]; never throws.
  Future<ApiResponse> post(
    String path,
    Map<String, Object?> body, {
    Map<String, String> headers = const {},
  }) async {
    try {
      final response = await _client
          .post(
            endpoint.replace(path: '${endpoint.path.replaceAll(RegExp(r'/$'), '')}/api/v1/$path'),
            headers: {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
              'X-SE-Key': apiKey,
              'X-SE-SDK': 'flutter/$sdkVersion',
              ...headers,
            },
            body: jsonEncode(body),
          )
          .timeout(timeout);
      final status = response.statusCode;
      if (status >= 200 && status < 300) {
        Object? json;
        try {
          json = response.body.isEmpty ? null : jsonDecode(response.body);
        } catch (_) {}
        return ApiResponse(SendResult.ok, json: json, statusCode: status);
      }
      if (status == 429 || status >= 500) {
        final seconds = int.tryParse(response.headers['retry-after'] ?? '');
        return ApiResponse(
          SendResult.retry,
          retryAfter: seconds == null ? null : Duration(seconds: seconds),
          statusCode: status,
        );
      }
      return ApiResponse(SendResult.drop, statusCode: status);
    } catch (_) {
      return const ApiResponse(SendResult.retry);
    }
  }
}
