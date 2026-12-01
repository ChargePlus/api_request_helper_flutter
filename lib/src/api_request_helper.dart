import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:api_request_helper_flutter/api_request_helper_flutter.dart';
import 'package:exceptions_flutter/exceptions_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:hashids2/hashids2.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:retry/retry.dart';

/// {@template api_request_helper_flutter}
/// Api Request Helper Flutter is a repository that handles http calls such as
/// GET, POST, PUT, DELETE
/// {@endtemplate}
class ApiRequestHelper {
  /// {@macro api_request_helper_flutter}
  ApiRequestHelper();

  final _controller = StreamController<num>();

  /// X-API key
  final xApiKey = const String.fromEnvironment('XAPI_KEY');

  /// Charge+ host name
  final chargeplusDomain = 'chargeplus.co';

  /// Whether [host] is the Charge+ domain or one of its subdomains, so it
  /// may receive the API key, token and `Authorization` headers in release
  /// builds.
  @visibleForTesting
  bool isChargeplusHost(String host) =>
      host == chargeplusDomain || host.endsWith('.$chargeplusDomain');

  /// Whether a request to [uri] may carry the default headers: always in
  /// debug and profile builds, and only to a Charge+ host in release builds.
  bool _mayReceiveHeaders(Uri uri) =>
      isChargeplusHost(uri.host) || kDebugMode || kProfileMode;

  /// The most redirects [get] and a native [post] follow, as many as
  /// `dart:io` follows by default.
  static const _maxRedirects = 5;

  /// Sends a GET to [uri] and follows redirects one hop at a time, so that
  /// every hop gets [headers] only if [_mayReceiveHeaders] allows its host.
  /// Automatic redirects would carry the default headers to any host the
  /// response points at.
  ///
  /// As `dart:io` does, `Authorization` is dropped for the rest of the chain
  /// once a hop goes to another host, scheme or port.
  ///
  /// Throws an [http.ClientException] after [_maxRedirects] redirects, for a
  /// redirect without a usable `location`, and when a redirect would leave
  /// `https` for another scheme.
  Future<http.Response> _getFollowingRedirects(
    Uri uri,
    Map<String, String> headers, {
    int firstHop = 0,
  }) async {
    var target = uri;
    var hopHeaders = headers;
    for (var hop = firstHop; ; hop++) {
      final request = http.Request('GET', target)..followRedirects = false;
      if (_mayReceiveHeaders(target)) request.headers.addAll(hopHeaders);
      final client = http.Client();
      final http.Response response;
      try {
        response = await http.Response.fromStream(await client.send(request));
      } finally {
        client.close();
      }
      if (!_isRedirect(response.statusCode)) return response;
      final location = _locationOf(response, target);
      if (hop >= _maxRedirects) {
        throw http.ClientException('Redirect limit exceeded', target);
      }
      (target, hopHeaders) = _nextHop(target, location, hopHeaders);
    }
  }

  static String _locationOf(http.BaseResponse response, Uri target) {
    final location = response.headers['location'];
    if (location == null || location.isEmpty) {
      throw http.ClientException('Redirect without a location', target);
    }
    return location;
  }

  /// The hop after [target] for a redirect to [location], and the headers it
  /// gets: [headers] without `Authorization` once the hop leaves the host,
  /// scheme or port of [target].
  static (Uri, Map<String, String>) _nextHop(
    Uri target,
    String location,
    Map<String, String> headers,
  ) {
    final parsed = Uri.tryParse(location);
    final next = parsed == null ? null : target.resolveUri(parsed);
    if (next == null ||
        !{'http', 'https'}.contains(next.scheme) ||
        next.host.isEmpty) {
      throw http.ClientException('Redirect to an invalid location', target);
    }
    if (target.scheme == 'https' && next.scheme != 'https') {
      throw http.ClientException('Redirect from https refused', next);
    }
    if (next.host == target.host &&
        next.scheme == target.scheme &&
        next.port == target.port) {
      return (next, headers);
    }
    return (
      next,
      {
        for (final MapEntry(:key, :value) in headers.entries)
          if (key.toLowerCase() != 'authorization') key: value,
      },
    );
  }

  /// On native builds, follows a POST's 303 the way [get] follows redirects:
  /// the new location is fetched with a GET, and each hop gets [headers] only
  /// if [_mayReceiveHeaders] allows its host.
  ///
  /// Returns null for any other response, and on the web, where the browser
  /// handles redirects. Counts the 303 as the first of [_maxRedirects].
  Future<http.Response?> _followSeeOther(
    Uri uri,
    http.BaseResponse response,
    Map<String, String> headers,
  ) async {
    if (kIsWeb || response.statusCode != 303) return null;
    if (response is http.StreamedResponse) await response.stream.drain<void>();
    final (next, hopHeaders) = _nextHop(
      uri,
      _locationOf(response, uri),
      headers,
    );
    return await _getFollowingRedirects(next, hopHeaders, firstHop: 1);
  }

  static bool _isRedirect(int statusCode) =>
      const {301, 302, 303, 307, 308}.contains(statusCode);

  Future<http.Response> _getOnWeb(Uri uri, Map<String, String> headers) {
    if (!_mayReceiveHeaders(uri)) return http.get(uri);

    return _send(http.Request('GET', uri)..headers.addAll(headers));
  }

  Future<http.Response> _send(http.BaseRequest request) async {
    _applyRedirectPolicy(request);
    final client = http.Client();
    try {
      return await http.Response.fromStream(await client.send(request));
    } finally {
      client.close();
    }
  }

  /// On the web, a request that carries the default headers must not follow
  /// redirects. On native builds, a POST's 303 is left to [_followSeeOther];
  /// `dart:io` follows no other redirect of a request with a body.
  void _applyRedirectPolicy(http.BaseRequest request) {
    if (kIsWeb ? _mayReceiveHeaders(request.url) : request.method == 'POST') {
      request.followRedirects = false;
    }
  }

  Future<http.Response> _sendWithBody(
    String method,
    Uri uri,
    Map<String, String>? headers,
    String body, {
    Future<void>? abortTrigger,
  }) {
    // Headers first: the body setter adds a charset to the content type.
    final request = abortTrigger == null
        ? http.Request(method, uri)
        : http.AbortableRequest(method, uri, abortTrigger: abortTrigger);
    if (headers != null) request.headers.addAll(headers);
    request.body = body;
    return _send(request);
  }

  /// Convenient getter for status code
  Stream<num> get statusCode async* {
    yield* _controller.stream;
  }

  /// Convenient getter for encrypted date time
  String get xApiToken {
    const encryptionKey = String.fromEnvironment('XAPITOKEN_ENCRYPTION_KEY');

    final hashIds = HashIds(
      // Pass the environment-provided salt explicitly. It can equal the
      // default empty string at compile time when the value is unset, which
      // triggers avoid_redundant_argument_values, but it stays configurable.
      // ignore: avoid_redundant_argument_values
      salt: encryptionKey,
      minHashLength: 16,
    );
    final timestamp = DateTime.now().millisecondsSinceEpoch.toString();

    return hashIds.encode(timestamp);
  }

  /// Helper method to create headers
  Map<String, String> _createHeaders({
    required PackageInfo packageInfo,
    String? userToken,
    ContentType contentType = ContentType.json,
    Map<String, String>? extraHeaders,
  }) {
    final headers = {
      ...?extraHeaders,
      'Content-Type': contentType.value,
      'x-api-token': xApiToken,
      'x-api-key': xApiKey,
      'build-number': packageInfo.buildNumber,
      'platform': kIsWeb ? 'web' : Platform.operatingSystem,
    };

    if (userToken != null) {
      headers['Authorization'] = userToken;
    }

    return headers;
  }

  /// Calls GET api which will emit [Future] [Map<String, dynamic>]
  ///
  /// Throws a [ServiceException] if response status code is not 200
  ///
  /// On native builds, follows up to five redirects and sends the default
  /// headers only to the hops allowed to receive them.
  ///
  /// {@template web_redirects}
  /// On the web, a request that carries the default headers throws an
  /// [http.ClientException] on any redirect the browser would follow, which
  /// is a 3xx with a `Location`. Every debug and profile build sends the
  /// default headers, and a release build sends them only to a Charge+ host.
  /// The exception's message is the browser's generic fetch failure, the same
  /// as for a network error, and the call does not retry it. A release-build
  /// request to another host goes without the default headers and follows
  /// redirects as the browser does.
  /// {@endtemplate}
  Future<dynamic> get({
    required Uri uri,
    String? userToken,
    bool isResult = true,
    ContentType contentType = ContentType.json,
    Duration timeout = const Duration(minutes: 1),
    int maxAttempts = 3,
  }) async {
    final packageInfo = await PackageInfo.fromPlatform();
    final headers = _createHeaders(
      packageInfo: packageInfo,
      userToken: userToken,
      contentType: contentType,
    );

    final retryOptions = RetryOptions(maxAttempts: maxAttempts);
    final send = kIsWeb ? _getOnWeb : _getFollowingRedirects;

    final response = await retryOptions.retry(
      () => send(uri, headers).timeout(timeout),
      retryIf: (exception) =>
          exception is SocketException || exception is TimeoutException,
    );

    return RequestFunctions.getResponse(
      responseBody: response.body,
      statusCode: response.statusCode,
      isResult: isResult,
      uri: uri,
      statusController: _controller,
    );
  }

  /// Calls POST api which will emit [Future] dynamic
  ///
  /// Throws a [ServiceException] if response status code is not 200
  ///
  /// [extraHeaders] are sent alongside the default headers. They cannot
  /// override a default header: on a clash the default value wins.
  ///
  /// Completing [abortTrigger] aborts the request at whatever stage it has
  /// reached: the connection closes and the call throws
  /// [http.RequestAbortedException].
  ///
  /// On native builds, a 303 is followed with a GET, up to five redirects in
  /// all, and the default headers go only to the hops allowed to receive
  /// them, as [get] does. [abortTrigger] covers the POST only.
  ///
  /// {@macro web_redirects}
  Future<dynamic> post({
    required Uri uri,
    required Map<String, dynamic> data,
    Map<String, String>? fileData,
    String? userToken,
    bool isResult = true,
    ContentType contentType = ContentType.json,
    Duration timeout = const Duration(minutes: 1),
    Map<String, String>? extraHeaders,
    Future<void>? abortTrigger,
  }) async {
    final mayReceiveHeaders = _mayReceiveHeaders(uri);
    final packageInfo = await PackageInfo.fromPlatform();
    final headers = _createHeaders(
      packageInfo: packageInfo,
      userToken: userToken,
      contentType: contentType,
      extraHeaders: extraHeaders,
    );

    if (contentType == ContentType.formData) {
      // Remove Content-Type if it was set earlier
      headers.remove('Content-Type');

      final request = await RequestFunctions.getMultipartRequest(
        uri: uri,
        data: data,
        method: 'POST',
        headers: mayReceiveHeaders ? headers : {},
        fileData: fileData,
        abortTrigger: abortTrigger,
      );

      _applyRedirectPolicy(request);
      final response = await request.send().timeout(timeout);
      final followed = await _followSeeOther(
        uri,
        response,
        headers,
      ).timeout(timeout);
      return RequestFunctions.getResponse(
        responseBody: followed == null
            ? await response.stream.bytesToString()
            : utf8.decode(followed.bodyBytes),
        statusCode: (followed ?? response).statusCode,
        isResult: isResult,
        uri: uri,
        data: data,
        statusController: _controller,
      );
    } else {
      final sent = await _sendWithBody(
        'POST',
        uri,
        mayReceiveHeaders ? headers : null,
        jsonEncode(data),
        abortTrigger: abortTrigger,
      ).timeout(timeout);
      final response =
          await _followSeeOther(uri, sent, headers).timeout(timeout) ?? sent;

      return RequestFunctions.getResponse(
        responseBody: response.body,
        statusCode: response.statusCode,
        isResult: isResult,
        uri: uri,
        data: data,
        statusController: _controller,
      );
    }
  }

  /// Calls PATCH api which will emit [Future] dynamic
  ///
  /// Throws a [ServiceException] if response status code is not 200
  ///
  /// {@macro web_redirects}
  Future<dynamic> patch({
    required Uri uri,
    required Map<String, dynamic> data,
    Map<String, String>? fileData,
    String? userToken,
    bool isResult = true,
    ContentType contentType = ContentType.json,
    Duration timeout = const Duration(minutes: 1),
  }) async {
    final mayReceiveHeaders = _mayReceiveHeaders(uri);
    final packageInfo = await PackageInfo.fromPlatform();
    final headers = _createHeaders(
      packageInfo: packageInfo,
      userToken: userToken,
      contentType: contentType,
    );

    if (contentType == ContentType.formData) {
      final request = await RequestFunctions.getMultipartRequest(
        uri: uri,
        data: data,
        method: 'PATCH',
        headers: mayReceiveHeaders ? headers : {},
        fileData: fileData,
      );

      _applyRedirectPolicy(request);
      final response = await request.send().timeout(timeout);

      return RequestFunctions.getResponse(
        responseBody: await response.stream.bytesToString(),
        statusCode: response.statusCode,
        isResult: isResult,
        uri: uri,
        data: data,
        statusController: _controller,
      );
    } else {
      final response = await _sendWithBody(
        'PATCH',
        uri,
        mayReceiveHeaders ? headers : null,
        jsonEncode(data),
      ).timeout(timeout);

      return RequestFunctions.getResponse(
        responseBody: response.body,
        statusCode: response.statusCode,
        isResult: isResult,
        uri: uri,
        data: data,
        statusController: _controller,
      );
    }
  }

  /// Calls PUT api which will emit [Future] dynamic
  ///
  /// Throws a [ServiceException] if response status code is not 200
  ///
  /// {@macro web_redirects}
  Future<dynamic> put({
    required Uri uri,
    required Map<String, dynamic> data,
    Map<String, String>? fileData,
    String? userToken,
    bool isResult = true,
    ContentType contentType = ContentType.json,
    Duration timeout = const Duration(minutes: 1),
  }) async {
    final mayReceiveHeaders = _mayReceiveHeaders(uri);
    final packageInfo = await PackageInfo.fromPlatform();
    final headers = _createHeaders(
      packageInfo: packageInfo,
      userToken: userToken,
      contentType: contentType,
    );

    if (contentType == ContentType.formData) {
      final request = await RequestFunctions.getMultipartRequest(
        uri: uri,
        data: data,
        method: 'PUT',
        headers: mayReceiveHeaders ? headers : {},
        fileData: fileData,
      );

      _applyRedirectPolicy(request);
      final response = await request.send().timeout(timeout);

      return RequestFunctions.getResponse(
        responseBody: await response.stream.bytesToString(),
        statusCode: response.statusCode,
        isResult: isResult,
        uri: uri,
        data: data,
        statusController: _controller,
      );
    } else {
      final response = await _sendWithBody(
        'PUT',
        uri,
        mayReceiveHeaders ? headers : null,
        jsonEncode(data),
      ).timeout(timeout);

      return RequestFunctions.getResponse(
        responseBody: response.body,
        statusCode: response.statusCode,
        isResult: isResult,
        uri: uri,
        data: data,
        statusController: _controller,
      );
    }
  }

  /// Calls DELETE api which will emit [Future] dynamic
  ///
  /// Throws a [ServiceException] if response status code is not 200
  ///
  /// {@macro web_redirects}
  Future<dynamic> delete({
    required Uri uri,
    Map<String, dynamic>? data,
    String? userToken,
    bool isResult = true,
    ContentType contentType = ContentType.json,
    Duration timeout = const Duration(minutes: 1),
  }) async {
    final mayReceiveHeaders = _mayReceiveHeaders(uri);
    final packageInfo = await PackageInfo.fromPlatform();
    final headers = _createHeaders(
      packageInfo: packageInfo,
      userToken: userToken,
      contentType: contentType,
    );

    final response = await _sendWithBody(
      'DELETE',
      uri,
      mayReceiveHeaders ? headers : null,
      jsonEncode(data),
    ).timeout(timeout);

    return RequestFunctions.getResponse(
      responseBody: response.body,
      statusCode: response.statusCode,
      isResult: isResult,
      uri: uri,
      data: data ?? {},
      statusController: _controller,
    );
  }

  /// Calls GET api which will emit [Future] of Uint8List
  ///
  /// Throws a ClientException if an error occurs
  Future<Uint8List> readBytes({required Uri uri, String? userToken}) async {
    final byteFile = await http.readBytes(
      uri,
      headers: userToken != null && _mayReceiveHeaders(uri)
          ? {'Authorization': userToken}
          : null,
    );
    return byteFile;
  }

  /// Calls GET api like [readBytes], and keeps the response's headers, such
  /// as `content-type` and `content-disposition`, which [readBytes] drops.
  ///
  /// Sends the same request and fails the same way: a status of 400 or above
  /// throws the same ClientException `http.readBytes` does, word for word, so
  /// callers that read the status from its message keep working.
  Future<BytesWithHeaders> readBytesWithHeaders({
    required Uri uri,
    String? userToken,
  }) async {
    final response = await http.get(
      uri,
      headers: userToken != null && _mayReceiveHeaders(uri)
          ? {'Authorization': userToken}
          : null,
    );
    if (response.statusCode >= 400) {
      // As `BaseClient._checkResponseSuccess` builds it in package:http.
      var message = 'Request to $uri failed with status ${response.statusCode}';
      if (response.reasonPhrase != null) {
        message = '$message: ${response.reasonPhrase}';
      }
      throw http.ClientException('$message.', uri);
    }
    return BytesWithHeaders(
      bytes: response.bodyBytes,
      headers: response.headers,
    );
  }

  /// Disposes status code stream controller
  void dispose() => _controller.close();
}
