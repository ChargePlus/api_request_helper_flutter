@TestOn('browser')
library;

import 'dart:async';

import 'package:api_request_helper_flutter/api_request_helper_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';

void main() {
  const port = int.fromEnvironment(
    'WEB_REDIRECT_TEST_PORT',
    defaultValue: 8765,
  );
  final source = Uri.parse('http://127.0.0.1:$port');
  final counter = source.resolve('/target-requests');
  late ApiRequestHelper helper;

  // The fixture host is not a Charge+ host: in debug and profile builds every
  // request carries the default headers, in release builds none does.
  final requests = <String, Future<dynamic> Function(Uri)>{
    'GET': (uri) => helper.get(uri: uri, isResult: false),
    'POST': (uri) => helper.post(uri: uri, data: {}, isResult: false),
    'abortable POST': (uri) => helper.post(
      uri: uri,
      data: {},
      isResult: false,
      abortTrigger: Completer<void>().future,
    ),
    'multipart POST': (uri) => helper.post(
      uri: uri,
      data: {'field': 'value'},
      isResult: false,
      contentType: ContentType.formData,
    ),
    'PATCH': (uri) => helper.patch(uri: uri, data: {}, isResult: false),
    'multipart PATCH': (uri) => helper.patch(
      uri: uri,
      data: {'field': 'value'},
      isResult: false,
      contentType: ContentType.formData,
    ),
    'PUT': (uri) => helper.put(uri: uri, data: {}, isResult: false),
    'multipart PUT': (uri) => helper.put(
      uri: uri,
      data: {'field': 'value'},
      isResult: false,
      contentType: ContentType.formData,
    ),
    'DELETE': (uri) => helper.delete(uri: uri, data: {}, isResult: false),
    'DELETE without data': (uri) => helper.delete(uri: uri, isResult: false),
  };

  setUpAll(() async {
    if (!kIsWeb) return;
    try {
      await http.get(source);
    } on http.ClientException {
      fail('Start dart run test/fixtures/web_redirect_server.dart first');
    }
  });

  setUp(() {
    PackageInfo.setMockInitialValues(
      appName: 'app',
      packageName: 'test.app',
      version: '1.0.0',
      buildNumber: '1',
      buildSignature: '',
    );
    helper = ApiRequestHelper();
  });

  tearDown(() {
    helper.dispose();
  });

  group(
    'web redirects',
    skip: !kIsWeb
        ? 'browser only'
        : kReleaseMode
        ? 'debug and profile only'
        : false,
    () {
      test(
        'GET with default headers refuses a cross-origin redirect',
        () async {
          final before = (await http.get(counter)).body;

          http.ClientException? failure;
          try {
            await helper.get(uri: source.resolve('/redirect'), isResult: false);
          } on http.ClientException catch (exception) {
            failure = exception;
          }

          expect(
            (await http.get(counter)).body,
            before,
            reason: 'Redirect target was contacted',
          );
          expect(failure, isA<http.ClientException>());
        },
      );

      test('GET with default headers returns a direct 200 response', () async {
        expect(await helper.get(uri: source, isResult: false), {
          'platform': 'web',
        });
      });

      for (final MapEntry(key: method, value: send) in requests.entries) {
        for (final status in [301, 302, 303, 307, 308]) {
          test(
            '$method with default headers refuses a $status redirect',
            () async {
              final before = (await http.get(counter)).body;

              http.ClientException? failure;
              try {
                await send(source.resolve('/redirect-$status'));
              } on http.ClientException catch (exception) {
                failure = exception;
              }

              expect(
                (await http.get(counter)).body,
                before,
                reason: 'Redirect target was contacted',
              );
              expect(failure, isA<http.ClientException>());
            },
          );
        }

        test(
          '$method with default headers returns a direct 200 response',
          () async {
            expect(await send(source), {'platform': 'web'});
          },
        );
      }
    },
  );

  group(
    'web redirects in release builds',
    skip: kIsWeb && kReleaseMode ? false : 'browser release builds only',
    () {
      for (final MapEntry(key: method, value: send) in requests.entries) {
        test('$method to another host follows a redirect without the default '
            'headers', () async {
          final before = int.parse((await http.get(counter)).body);

          final result = await send(source.resolve('/redirect-307'));

          expect(int.parse((await http.get(counter)).body), before + 1);
          expect(result, {'platform': null});
        });
      }
    },
  );
}
