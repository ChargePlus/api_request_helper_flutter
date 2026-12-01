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

  static const _successStatusCodes = <num>{200, 203, 204, 214};

  /// The largest integer JavaScript represents exactly (2^53 - 1).
  static const _maxSafeInteger = 9007199254740991;

  /// Handles the HTTP response and emits the effective status code.
  ///
  /// For an empty or whitespace-only body, emits the HTTP status code.
  /// Status 204 returns null when [isResult] is true (the default), or an
  /// empty map otherwise. Statuses 200, 203 and 214 promise a body, so an
  /// empty one throws a [FormatException]. Other statuses throw a
  /// [ServiceException] based on the HTTP status alone.
  ///
  /// A non-empty body must be a JSON object. For HTTP 200, a present body
  /// status that differs from numeric 200 must be an integer or a string
  /// that parses as a base-10 integer after trimming, no larger in
  /// magnitude than 2^53 - 1. Invalid bodies or
  /// statuses throw a [FormatException]. Numeric 200, including 200.0,
  /// keeps the HTTP status. In a JavaScript web build (dart2js or DDC, not
  /// wasm) a JSON number with no fractional part (such as 422.0) is an
  /// integer, so it is accepted there. An
  /// effective status of 200, 203, 204 or 214 returns `result` when
  /// [isResult] is true, or the full map otherwise. Other effective statuses
  /// throw a [ServiceException].
  ///
  /// For an error response, the first non-blank string in `message` and then
  /// `msg` supplies the error text. If neither field qualifies, the error text
  /// is null. It supplies [ApiServiceException.serverMessage] for statuses 400
  /// and 422 and [ServiceException.message] for unmapped statuses.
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
    if (responseBody.trim().isEmpty) {
      statusController.add(statusCode);
      if (statusCode == 204) {
        return isResult ? null : <String, dynamic>{};
      }
      if (_successStatusCodes.contains(statusCode)) {
        throw const FormatException('The response body is empty');
      }
      throw getException(
        statusCode: statusCode,
        stackTrace: StackTrace.current,
      );
    }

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
    final bodyStatus = mappedResponse['status'];
    if (statusCode == 200 &&
        mappedResponse.containsKey('status') &&
        bodyStatus != 200) {
      final parsedStatus = bodyStatus is String
          ? int.tryParse(bodyStatus.trim(), radix: 10)
          : bodyStatus;
      // In a JavaScript web build a whole double, Infinity included, is an
      // `int`; the bound keeps the check the same on every platform.
      if (parsedStatus is! int || parsedStatus.abs() > _maxSafeInteger) {
        throw const FormatException(
          'The response body status is not an integer',
        );
      }
      effectiveStatusCode = parsedStatus;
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

    if (_successStatusCodes.contains(effectiveStatusCode)) {
      return isResult ? mappedResponse['result'] : mappedResponse;
    }

    final result = mappedResponse['result'];
    final key = result is Map<String, dynamic>
        ? result['display_message_key']
        : null;
    final displayMessageKey = key is String ? key : null;

    final errorMessage =
        _nonBlankString(mappedResponse['message']) ??
        _nonBlankString(mappedResponse['msg']);

    final exception = getException(
      statusCode: effectiveStatusCode,
      errorMessage: errorMessage,
      displayMessageKey: displayMessageKey,
      stackTrace: StackTrace.current,
    );
    throw exception;
  }

  static String? _nonBlankString(Object? value) =>
      value is String && value.trim().isNotEmpty ? value : null;

  /// Returns a [ServiceException] based on the status code and error message
  ///
  /// Parameters:
  /// - [statusCode] The status code
  /// - [errorMessage] The error message. For 400 and 422 it is exposed as
  /// [ApiServiceException.serverMessage] and never replaces the fixed
  /// `message`; a blank value is treated as absent. Unmapped statuses use it
  /// directly as [ServiceException.message], including null.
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
          serverMessage: _nonBlankString(errorMessage),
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
          serverMessage: _nonBlankString(errorMessage),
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
