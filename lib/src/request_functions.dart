import 'dart:async';
import 'dart:convert';
import 'dart:developer';

import 'package:api_request_helper_flutter/src/api_service_exception.dart';
import 'package:exceptions_flutter/exceptions_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// Class to handle HTTP response and exceptions
class RequestFunctions {
  /// Request and response keys whose values must never be written to logs.
  ///
  /// Each entry is matched case-insensitively as a substring of the normalized
  /// key (letters and digits only, separators stripped), so a single entry
  /// covers variants such as `cardCvv`, `accessToken`/`refreshToken`,
  /// `client_secret`, `api_key` and `expiration`/`expiry`. Card numbers are
  /// matched separately — see [_isSensitiveKey] — so that unrelated fields
  /// such as `phoneNumber` are not redacted.
  static const Set<String> _sensitiveKeys = {
    'password',
    'cvv',
    'cvc',
    'secret',
    'token',
    'apikey',
    'authorization',
    'expir',
  };

  /// Placeholder substituted for any sensitive value before logging.
  static const String _redacted = '***';
  static const int _maxRedactionDepth = 64;

  /// Whether [key] names a value that must be redacted before logging.
  static bool _isSensitiveKey(String key) {
    final normalized = key.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), '');
    // Match a standalone `number` or any `*cardNumber*` field, but leave
    // unrelated fields such as `phoneNumber` or `accountNumber` intact.
    if (normalized == 'number' || normalized.contains('cardnumber')) {
      return true;
    }
    return _sensitiveKeys.any(normalized.contains);
  }

  /// Returns a deep copy of [data] with the values of any sensitive keys
  /// masked, so credentials, card data and auth tokens are never rendered in
  /// log output.
  ///
  /// The root map is at depth zero. Maps and lists through depth 64 are
  /// copied, and deeper collections are replaced with `'<nested too deep>'`.
  /// Sensitive keys in every visited map are masked. This applies to request
  /// bodies and decoded response payloads in debug logs. The original [data]
  /// and its nested collections are left untouched.
  @visibleForTesting
  static Map<String, dynamic> redactSensitive(Map<String, dynamic> data) {
    return _redactMap(data, 0);
  }

  static Map<String, dynamic> _redactMap(Map<String, dynamic> data, int depth) {
    return data.map(
      (key, value) => MapEntry(
        key,
        _isSensitiveKey(key) ? _redacted : _redactValue(value, depth + 1),
      ),
    );
  }

  static dynamic _redactValue(dynamic value, int depth) {
    if (depth > _maxRedactionDepth && (value is Map || value is List)) {
      return '<nested too deep>';
    }
    if (value is Map<String, dynamic>) {
      return _redactMap(value, depth);
    }
    if (value is Map) {
      return _redactMap(
        value.map<String, dynamic>(
          (dynamic key, dynamic v) => MapEntry(key.toString(), v),
        ),
        depth,
      );
    }
    if (value is List) {
      return value
          .map<dynamic>((item) => _redactValue(item, depth + 1))
          .toList();
    }
    return value;
  }

  /// Uploads a multipart form to the specified URI.
  ///
  /// Parameters:
  /// - [uri] The URI to upload the form to.
  /// - [data] The form data to be uploaded.
  /// - [method] The HTTP method to use for the upload.
  /// - [headers] The HTTP headers to include in the upload.
  /// - [fileData] The file data to be uploaded. If not provided, a
  /// ServiceException will be thrown.
  /// - [abortTrigger] When given, completing it aborts the upload.
  ///
  /// Returns:
  /// - A Future that completes when the upload is finished.
  ///
  /// Throws:
  /// - A ServiceException if the file data is empty.
  static Future<http.MultipartRequest> getMultipartRequest({
    required Uri uri,
    required Map<String, dynamic> data,
    required String method,
    required Map<String, String> headers,
    Map<String, String>? fileData,
    Future<void>? abortTrigger,
  }) async {
    final files = fileData?.entries ?? [];
    final body = data.map((key, value) => MapEntry(key, value.toString()));

    final request = abortTrigger == null
        ? http.MultipartRequest(method, uri)
        : http.AbortableMultipartRequest(
            method,
            uri,
            abortTrigger: abortTrigger,
          );
    request.headers.addAll(headers);
    request.fields.addAll(body);

    for (final file in files) {
      final field = file.key;
      final fieldPath = file.value;

      request.files.add(await http.MultipartFile.fromPath(field, fieldPath));
    }

    return request;
  }

  /// Logs the response details
  static void _logResponseDetails({
    required num statusCode,
    required Uri uri,
    required Map<String, dynamic> mappedResponse,
    required Map<String, dynamic> data,
  }) {
    // `dart:developer` `log()` still writes to the native system log
    // (`logcat` / OSLog) in profile and release builds. Request bodies and
    // responses carry credentials, card data and auth tokens, so skip logging
    // entirely outside debug to avoid leaking them on production devices.
    if (!kDebugMode) return;

    final emoji = switch (statusCode) {
      >= 200 && < 300 => '✅',
      >= 300 && < 400 => '🟠',
      _ => '❌',
    };

    log('$emoji $statusCode $emoji -- $uri, data: ${redactSensitive(data)}');
    final redactedResponse = redactSensitive(mappedResponse);
    log(
      '$emoji body $emoji -- json: $redactedResponse, '
      'statusCode: ${redactedResponse['status']}',
    );
  }

  /// Handles the HTTP response and emits the status code to the status
  /// controller
  ///
  /// Throws a [ServiceException] if the status code is not 200
  ///
  /// Parameters:
  /// - [responseBody] The body of the HTTP response
  /// - [statusCode] The status code of the HTTP response
  /// - [uri] The requested URI
  /// - [statusController] The status controller to emit the status code
  /// - [isResult] Whether to return the 'result' field from the response body
  static dynamic getResponse({
    required String responseBody,
    required num statusCode,
    required Uri uri,
    required StreamController<num> statusController,
    Map<String, dynamic> data = const {},
    bool isResult = true,
  }) {
    /// Decode the response body to a map
    ///
    /// A body that is valid JSON but not an object (a bare array, a string, a
    /// number) is not the API's envelope. It is reported as a
    /// [FormatException], the type `json.decode` already raises for a body that
    /// is not JSON at all, instead of letting the cast throw a [TypeError]: an
    /// `Error`, which no `on Exception` arm above can catch.
    ///
    /// None of these exceptions carries the body: `json.decode`'s own
    /// [FormatException] keeps it as its `source` and prints it, and a body
    /// (a proxy error page, a truncated response) can hold things that must
    /// not reach a log or a crash report.
    final Object? decoded;
    try {
      decoded = json.decode(responseBody);
    } on FormatException {
      throw const FormatException('The response body is not JSON');
    }
    if (decoded is! Map<String, dynamic>) {
      // No `source`: a FormatException prints the start of it, and an error
      // body can carry things that should not reach a crash report.
      throw const FormatException('The response body is not a JSON object');
    }
    final mappedResponse = decoded;

    /// If the status code is 200 but the 'status' field in the response body
    /// is not 200, use the body's status as the effective status code
    var effectiveStatusCode = statusCode;
    if (statusCode == 200 &&
        mappedResponse.containsKey('status') &&
        mappedResponse['status'] != 200) {
      final status = mappedResponse['status'];
      final bodyStatus = switch (status) {
        num() => status,
        String() => num.tryParse(status),
        _ => null,
      };
      if (bodyStatus == null) {
        // No value: a status that is not a number is not trusted to be safe
        // to print.
        throw const FormatException('The response body status is not a number');
      }
      effectiveStatusCode = bodyStatus;
    }

    /// Emit the status code to the status controller
    statusController.add(effectiveStatusCode);

    /// Log the response details
    _logResponseDetails(
      statusCode: effectiveStatusCode,
      uri: uri,
      mappedResponse: mappedResponse,
      data: data,
    );

    /// Switch on the status code and return the appropriate response
    switch (effectiveStatusCode) {
      case 200:
      case 203:
      case 204:
      case 214:
        if (isResult) {
          return mappedResponse['result'];
        } else {
          return mappedResponse;
        }
      default:

        /// Throw a ServiceException based on the status code
        /// and the 'message' field in the response body
        /// and the 'displayMessageKey' field in the response body (if any)
        ///
        /// An error body does not always follow the envelope: a proxy, a WAF or
        /// a rejected request can answer without a `result` map, or with a
        /// `message` that is not a string. Reading those with a cast threw a
        /// [TypeError] while building the exception, so no [ServiceException]
        /// was ever raised and the caller was left waiting.
        final result = mappedResponse['result'];
        final key = result is Map<String, dynamic>
            ? result['display_message_key']
            : null;
        final displayMessageKey = key is String ? key : null;

        final message = mappedResponse['message'] ?? mappedResponse['msg'];
        final errorMessage = message is String ? message : null;

        final exception = getException(
          statusCode: effectiveStatusCode,
          errorMessage: errorMessage,
          displayMessageKey: displayMessageKey,
          stackTrace: StackTrace.current,
        );
        throw exception;
    }
  }

  /// [text] when it holds something besides whitespace, otherwise null.
  static String? _usable(String? text) =>
      text == null || text.trim().isEmpty ? null : text;

  /// Returns a [ServiceException] based on the status code and error message
  ///
  /// Parameters:
  /// - [statusCode] The status code
  /// - [errorMessage] The error message. For 400 and 422 it is exposed as
  /// [ApiServiceException.serverMessage] and never replaces the fixed
  /// `message`; a blank value is treated as absent.
  static ServiceException getException({
    required num statusCode,
    String? errorMessage,
    String? displayMessageKey,
    StackTrace? stackTrace,
  }) {
    /// Switch on the status code and return a corresponding [ServiceException]
    switch (statusCode) {
      case 301:
        return ServiceException(
          code: 'invalid-credentials',
          message: 'Credentials are invalid',
          displayMessageKey: displayMessageKey,
          stackTrace: stackTrace,
        );
      case 400:
        return ApiServiceException(
          serverMessage: _usable(errorMessage),
          code: 'bad-request',
          message: 'The server could not process the request',
          displayMessageKey: displayMessageKey,
          stackTrace: stackTrace,
        );
      case 401:
        return ServiceException(
          code: 'unauthorized',
          message: 'Could not authorize user',
          displayMessageKey: displayMessageKey,
          stackTrace: stackTrace,
        );
      case 403:
        return ServiceException(
          code: 'insufficient-permission',
          message: 'User do not have permission',
          displayMessageKey: displayMessageKey,
          stackTrace: stackTrace,
        );
      case 404:
        return ServiceException(
          code: 'not-found',
          message: 'Could not retrieve resource',
          displayMessageKey: displayMessageKey,
          stackTrace: stackTrace,
        );
      case 405:
        return ServiceException(
          code: 'method-not-allowed',
          message: 'Could not perform action',
          displayMessageKey: displayMessageKey,
          stackTrace: stackTrace,
        );
      case 406:
        return ServiceException(
          code: 'not-acceptable',
          message: 'Could not perform action',
          displayMessageKey: displayMessageKey,
          stackTrace: stackTrace,
        );
      case 408:
        return ServiceException(
          code: 'request-timeout',
          message: 'Request has timed out',
          displayMessageKey: displayMessageKey,
          stackTrace: stackTrace,
        );
      case 422:
        return ApiServiceException(
          serverMessage: _usable(errorMessage),
          code: 'unprocessable-entity',
          message: 'Could not process due to possible semantic errors',
          displayMessageKey: displayMessageKey,
          stackTrace: stackTrace,
        );
      case 428:
        return ServiceException(
          code: 'security-rejections',
          message: 'Security Rejections',
          displayMessageKey: displayMessageKey,
          stackTrace: stackTrace,
        );
      case 429:
        return ServiceException(
          code: 'too-many-requests',
          message: 'Too many requests',
          displayMessageKey: displayMessageKey,
          stackTrace: stackTrace,
        );
      case 500:
        return ServiceException(
          code: 'internal-server-error',
          message: 'Server has encountered issue',
          displayMessageKey: displayMessageKey,
          stackTrace: stackTrace,
        );
      case 502:
        return ServiceException(
          code: 'bad-gateway',
          message: 'Server received invalid response',
          displayMessageKey: displayMessageKey,
          stackTrace: stackTrace,
        );
      case 503:
        return ServiceException(
          code: 'server-unavailable',
          message: 'Server is not available',
          displayMessageKey: displayMessageKey,
          stackTrace: stackTrace,
        );
      case 504:
        return ServiceException(
          code: 'gateway-timeout',
          message: 'Server has timed out',
          displayMessageKey: displayMessageKey,
          stackTrace: stackTrace,
        );
      default:
        return ServiceException(
          code: statusCode.toString(),
          message: errorMessage,
          displayMessageKey: displayMessageKey,
          stackTrace: stackTrace,
        );
    }
  }
}
