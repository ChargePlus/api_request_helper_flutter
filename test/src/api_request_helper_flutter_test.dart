@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:api_request_helper_flutter/api_request_helper_flutter.dart';
import 'package:exceptions_flutter/exceptions_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';

void main() {
  group('ApiRequestHelperFlutter', () {
    test('can be instantiated', () {
      expect(ApiRequestHelper(), isNotNull);
    });

    group('isChargeplusHost', () {
      final helper = ApiRequestHelper();

      test('accepts the domain and its subdomains', () {
        for (final host in [
          'chargeplus.co',
          'api.chargeplus.co',
          'cp-api-dev.chargeplus.co',
          'files.chargeplus.co',
        ]) {
          expect(helper.isChargeplusHost(host), isTrue, reason: host);
        }
      });

      test('rejects hosts that only contain the domain', () {
        for (final host in [
          'chargeplus.co.example.com',
          'evilchargeplus.co',
          'chargeplus.com',
          'www.chargeplus.com',
          'notchargeplus.co',
          'example.com',
          '',
        ]) {
          expect(helper.isChargeplusHost(host), isFalse, reason: host);
        }
      });
    });

    group('post', () {
      final uri = Uri.parse('https://api.chargeplus.co/auth/getSMSOTPv2');
      late Map<String, String> sentHeaders;

      setUp(() {
        PackageInfo.setMockInitialValues(
          appName: 'app',
          packageName: 'co.chargeplus.app',
          version: '1.0.0',
          buildNumber: '1',
          buildSignature: '',
        );
      });

      Future<void> post({
        String? userToken,
        Map<String, String>? extraHeaders,
      }) {
        return http.runWithClient(
          () => ApiRequestHelper().post(
            uri: uri,
            data: const {},
            userToken: userToken,
            extraHeaders: extraHeaders,
          ),
          () => MockClient((request) async {
            sentHeaders = request.headers;
            return http.Response(
              jsonEncode({'status': 200, 'result': <String, dynamic>{}}),
              200,
            );
          }),
        );
      }

      test('sends extraHeaders alongside the default headers', () async {
        await post(extraHeaders: {'X-Firebase-AppCheck': 'token'});

        expect(sentHeaders['X-Firebase-AppCheck'], 'token');
        expect(sentHeaders['build-number'], '1');
      });

      test('never lets extraHeaders override the default headers', () async {
        await post(
          userToken: 'real-token',
          extraHeaders: {
            'Authorization': 'forged',
            'Content-Type': 'text/plain',
            'x-api-key': 'forged',
            'x-api-token': 'forged',
            'build-number': 'forged',
            'platform': 'forged',
          },
        );

        expect(sentHeaders['Authorization'], 'real-token');
        expect(sentHeaders['Content-Type'], startsWith('application/json'));
        expect(sentHeaders['x-api-key'], isNot('forged'));
        expect(sentHeaders['x-api-token'], isNot('forged'));
        expect(sentHeaders['build-number'], '1');
        expect(sentHeaders['platform'], isNot('forged'));
      });

      test('sends only the default headers without extraHeaders', () async {
        await post();

        expect(sentHeaders.containsKey('X-Firebase-AppCheck'), isFalse);
        expect(sentHeaders['build-number'], '1');
      });

      group('with an abort trigger', () {
        late Completer<void> abort;

        setUp(() => abort = Completer<void>());

        test(
          'closes the connection and fails with the abort error when it fires',
          () async {
            final silentServer = await ServerSocket.bind(
              InternetAddress.loopbackIPv4,
              0,
            );
            addTearDown(silentServer.close);
            final connected = Completer<void>();
            final closed = Completer<void>();
            silentServer.listen((socket) {
              socket.listen(
                (_) {
                  if (!connected.isCompleted) connected.complete();
                },
                onDone: closed.complete,
                onError: (Object _) => closed.complete(),
              );
            });

            final result = ApiRequestHelper().post(
              uri: Uri.parse('http://127.0.0.1:${silentServer.port}/list'),
              data: const {'page': 1},
              abortTrigger: abort.future,
            );
            await connected.future;

            abort.complete();

            await expectLater(
              result.timeout(const Duration(seconds: 5)),
              throwsA(isA<http.RequestAbortedException>()),
            );
            await closed.future.timeout(const Duration(seconds: 5));
          },
        );

        test(
          'sends the same request with the trigger, and closes its client',
          () async {
            final client = _RecordingClient();

            final result = await http.runWithClient(
              () => ApiRequestHelper().post(
                uri: uri,
                data: const {'page': 1},
                userToken: 'real-token',
                abortTrigger: abort.future,
              ),
              () => client,
            );

            expect(result, {'ok': true});
            final request = client.request;
            expect(
              request,
              isA<http.Abortable>().having(
                (request) => request.abortTrigger,
                'abortTrigger',
                same(abort.future),
              ),
            );
            expect(
              request,
              isA<http.Request>()
                  .having((request) => request.method, 'method', 'POST')
                  .having((request) => request.url, 'url', uri)
                  .having((request) => jsonDecode(request.body), 'body', {
                    'page': 1,
                  })
                  .having(
                    (request) => request.headers['Authorization'],
                    'Authorization',
                    'real-token',
                  )
                  .having(
                    (request) => request.headers['Content-Type'],
                    'Content-Type',
                    startsWith('application/json'),
                  ),
            );
            expect(client.closed, isTrue);
          },
        );

        test('sends a form upload with the trigger too', () async {
          final client = _RecordingClient();

          await http.runWithClient(
            () => ApiRequestHelper().post(
              uri: uri,
              data: const {'page': 1},
              contentType: ContentType.formData,
              abortTrigger: abort.future,
            ),
            () => client,
          );

          expect(
            client.request,
            isA<http.MultipartRequest>().having(
              (request) => (request as http.Abortable).abortTrigger,
              'abortTrigger',
              same(abort.future),
            ),
          );
        });
      });
    });

    group('readBytesWithHeaders', () {
      final uri = Uri.parse('https://files.chargeplus.co/invoice/123');
      final body = Uint8List.fromList(const [0x25, 0x50, 0x44, 0x46]);
      late Map<String, String> sentHeaders;

      MockClient respond(
        int status, {
        Map<String, String> headers = const {},
      }) => MockClient((request) async {
        sentHeaders = request.headers;
        return http.Response.bytes(body, status, headers: headers);
      });

      test('returns the bytes with the response headers', () async {
        final result = await http.runWithClient(
          () => ApiRequestHelper().readBytesWithHeaders(uri: uri),
          () => respond(
            200,
            headers: {
              'content-type': 'application/pdf',
              'content-disposition': 'attachment; filename="invoice.pdf"',
            },
          ),
        );

        expect(result.bytes, body);
        expect(result.headers['content-type'], 'application/pdf');
        expect(
          result.headers['content-disposition'],
          'attachment; filename="invoice.pdf"',
        );
      });

      test('sends the user token as readBytes does, and only then', () async {
        await http.runWithClient(
          () => ApiRequestHelper().readBytesWithHeaders(
            uri: uri,
            userToken: 'token',
          ),
          () => respond(200),
        );
        expect(sentHeaders['Authorization'], 'token');

        await http.runWithClient(
          () => ApiRequestHelper().readBytesWithHeaders(uri: uri),
          () => respond(200),
        );
        expect(sentHeaders.containsKey('Authorization'), isFalse);
      });

      // Callers read the status from the message (`failed with status 404`),
      // so a failure must read exactly as readBytes' does.
      for (final status in [404, 500]) {
        test(
          'fails on $status with the same ClientException as readBytes',
          () async {
            Future<Object?> errorOf(Future<Object?> Function() call) async {
              try {
                await http.runWithClient(call, () => respond(status));
              } on http.ClientException catch (error) {
                return error;
              }
              return null;
            }

            final expected =
                await errorOf(() => ApiRequestHelper().readBytes(uri: uri))
                    as http.ClientException?;
            final actual =
                await errorOf(
                      () => ApiRequestHelper().readBytesWithHeaders(uri: uri),
                    )
                    as http.ClientException?;

            expect(expected, isNotNull);
            expect(actual?.message, expected?.message);
            expect(actual?.uri, expected?.uri);
            expect(actual?.message, contains('failed with status $status'));
          },
        );
      }

      test('leaves readBytes returning the bytes alone', () async {
        final bytes = await http.runWithClient(
          () => ApiRequestHelper().readBytes(uri: uri),
          () => respond(200, headers: {'content-type': 'application/pdf'}),
        );

        expect(bytes, body);
      });
    });
  });

  group('requests with a body', () {
    final uri = Uri.parse('https://api.chargeplus.co/items/1');

    setUp(() {
      PackageInfo.setMockInitialValues(
        appName: 'app',
        packageName: 'co.chargeplus.app',
        version: '1.0.0',
        buildNumber: '1',
        buildSignature: '',
      );
    });

    final calls =
        <
          String,
          (Future<dynamic> Function(ApiRequestHelper), String, String, String)
        >{
          'post': (
            (h) => h.post(uri: uri, data: const {'a': 1}, userToken: 't'),
            'POST',
            '{"a":1}',
            'application/json',
          ),
          'patch': (
            (h) => h.patch(uri: uri, data: const {'a': 1}, userToken: 't'),
            'PATCH',
            '{"a":1}',
            'application/json',
          ),
          'put': (
            (h) => h.put(uri: uri, data: const {'a': 1}, userToken: 't'),
            'PUT',
            '{"a":1}',
            'application/json',
          ),
          'put as text/csv': (
            (h) => h.put(
              uri: uri,
              data: const {'a': 1},
              userToken: 't',
              contentType: ContentType.csv,
            ),
            'PUT',
            '{"a":1}',
            'text/csv; charset=utf-8',
          ),
          'delete': (
            (h) => h.delete(uri: uri, data: const {'a': 1}, userToken: 't'),
            'DELETE',
            '{"a":1}',
            'application/json',
          ),
          'delete without data': (
            (h) => h.delete(uri: uri, userToken: 't'),
            'DELETE',
            'null',
            'application/json',
          ),
        };

    for (final MapEntry(key: name, value: (call, method, body, contentType))
        in calls.entries) {
      test(
        '$name sends the method, body and headers, and closes its client',
        () async {
          final client = _RecordingClient();

          final result = await http.runWithClient(
            () => call(ApiRequestHelper()),
            () => client,
          );

          expect(result, {'ok': true});
          expect(
            client.request,
            isA<http.Request>()
                .having((r) => r.method, 'method', method)
                .having((r) => r.url, 'url', uri)
                .having((r) => r.body, 'body', body)
                .having((r) => r.followRedirects, 'followRedirects', isFalse)
                .having(
                  (r) => r.headers['Content-Type'],
                  'Content-Type',
                  contentType,
                )
                .having((r) => r.headers['Authorization'], 'Authorization', 't')
                .having((r) => r.headers['build-number'], 'build-number', '1'),
          );
          expect(client.closed, isTrue);
        },
      );
    }
  });

  group('get redirects', () {
    setUp(() {
      PackageInfo.setMockInitialValues(
        appName: 'app',
        packageName: 'co.chargeplus.app',
        version: '1.0.0',
        buildNumber: '1',
        buildSignature: '',
      );
    });

    Future<dynamic> getWith(
      List<String> visited,
      http.Response Function(Uri url) respond,
    ) {
      return http.runWithClient(
        () => ApiRequestHelper().get(
          uri: Uri.parse('https://api.chargeplus.co/start'),
        ),
        () => MockClient((request) async {
          visited.add(request.url.toString());
          return respond(request.url);
        }),
      );
    }

    http.Response ok() => http.Response(
      jsonEncode({
        'status': 200,
        'result': {'done': true},
      }),
      200,
    );

    test('follows absolute and relative redirects to the result', () async {
      final visited = <String>[];
      final result = await getWith(visited, (url) {
        switch (url.path) {
          case '/start':
            return http.Response(
              '',
              301,
              headers: {'location': 'https://files.chargeplus.co/next'},
            );
          case '/next':
            return http.Response('', 307, headers: {'location': '/final'});
          default:
            return ok();
        }
      });

      expect(result, {'done': true});
      expect(visited, [
        'https://api.chargeplus.co/start',
        'https://files.chargeplus.co/next',
        'https://files.chargeplus.co/final',
      ]);
    });

    test('stops after five redirects', () async {
      final visited = <String>[];
      await expectLater(
        getWith(
          visited,
          (url) => http.Response('', 302, headers: {'location': '/loop'}),
        ),
        throwsA(
          isA<http.ClientException>().having(
            (e) => e.message,
            'message',
            'Redirect limit exceeded',
          ),
        ),
      );
      expect(visited, hasLength(6));
    });

    test('refuses a redirect from https to http', () async {
      final visited = <String>[];
      await expectLater(
        getWith(
          visited,
          (url) => http.Response(
            '',
            302,
            headers: {'location': 'http://api.chargeplus.co/plain'},
          ),
        ),
        throwsA(
          isA<http.ClientException>().having(
            (e) => e.uri.toString(),
            'uri',
            'http://api.chargeplus.co/plain',
          ),
        ),
      );
      expect(visited, ['https://api.chargeplus.co/start']);
    });

    for (final location in [null, '', 'mailto:a@example.com', 'http://[::1']) {
      test('fails on a redirect to ${location ?? 'no location'}', () async {
        final visited = <String>[];
        await expectLater(
          getWith(
            visited,
            (url) => http.Response('', 302, headers: {'location': ?location}),
          ),
          throwsA(isA<http.ClientException>()),
        );
        expect(visited, hasLength(1));
      });
    }

    test('drops Authorization once a redirect changes host', () async {
      final sent = <String, String?>{};
      await http.runWithClient(
        () => ApiRequestHelper().get(
          uri: Uri.parse('https://api.chargeplus.co/start'),
          userToken: 'test-token',
        ),
        () => MockClient((request) async {
          sent[request.url.toString()] = request.headers['Authorization'];
          return switch (request.url.path) {
            '/start' => http.Response(
              '',
              302,
              headers: {'location': '/same-host'},
            ),
            '/same-host' => http.Response(
              '',
              302,
              headers: {'location': 'https://files.chargeplus.co/other'},
            ),
            '/other' => http.Response(
              '',
              302,
              headers: {'location': 'https://api.chargeplus.co/back'},
            ),
            _ => ok(),
          };
        }),
      );

      expect(sent, {
        'https://api.chargeplus.co/start': 'test-token',
        'https://api.chargeplus.co/same-host': 'test-token',
        'https://files.chargeplus.co/other': null,
        'https://api.chargeplus.co/back': null,
      });
    });
  });

  group('post redirects', () {
    final start = Uri.parse('https://api.chargeplus.co/start');

    setUp(() {
      PackageInfo.setMockInitialValues(
        appName: 'app',
        packageName: 'co.chargeplus.app',
        version: '1.0.0',
        buildNumber: '1',
        buildSignature: '',
      );
    });

    Future<dynamic> postWith(
      List<http.Request> sent,
      http.Response Function(http.Request request) respond, {
      ContentType contentType = ContentType.json,
    }) {
      return http.runWithClient(
        () => ApiRequestHelper().post(
          uri: start,
          data: const {'a': 'b'},
          userToken: 'test-token',
          contentType: contentType,
        ),
        () => MockClient((request) async {
          sent.add(request);
          return respond(request);
        }),
      );
    }

    http.Response seeOther(String location) =>
        http.Response('', 303, headers: {'location': location});

    http.Response ok() => http.Response.bytes(
      utf8.encode(
        jsonEncode({
          'status': 200,
          'result': {'done': 'é'},
        }),
      ),
      200,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );

    for (final contentType in [ContentType.json, ContentType.formData]) {
      test('follows a 303 from a ${contentType.name} POST with a GET '
          'to the result', () async {
        final sent = <http.Request>[];
        final result = await postWith(
          sent,
          (request) => request.method == 'POST' ? seeOther('/done') : ok(),
          contentType: contentType,
        );

        expect(result, {'done': 'é'});
        expect(sent.map((r) => '${r.method} ${r.url}'), [
          'POST https://api.chargeplus.co/start',
          'GET https://api.chargeplus.co/done',
        ]);
        expect(sent.last.bodyBytes, isEmpty);
        expect(sent.last.headers['Authorization'], 'test-token');
        expect(sent.last.headers['x-api-key'], isNotNull);
      });
    }

    test('sends the redirect hop with the abort trigger', () async {
      final abort = Completer<void>();
      final sent = <http.BaseRequest>[];
      await http.runWithClient(
        () => ApiRequestHelper().post(
          uri: start,
          data: const {'a': 'b'},
          abortTrigger: abort.future,
        ),
        () => _ScriptedClient(sent, (request) {
          return request.method == 'POST' ? seeOther('/done') : ok();
        }),
      );

      expect(sent.map((r) => r.method), ['POST', 'GET']);
      for (final request in sent) {
        expect(
          request,
          isA<http.Abortable>().having(
            (r) => r.abortTrigger,
            'abortTrigger',
            same(abort.future),
          ),
        );
      }
    });

    test('drops Authorization once the 303 changes host', () async {
      final sent = <http.Request>[];
      await postWith(
        sent,
        (request) => request.method == 'POST'
            ? seeOther('https://files.chargeplus.co/done')
            : ok(),
      );

      expect(sent.map((r) => r.url.host), [
        'api.chargeplus.co',
        'files.chargeplus.co',
      ]);
      expect(sent.first.headers['Authorization'], 'test-token');
      expect(sent.last.headers.containsKey('Authorization'), isFalse);
    });

    test('counts the 303 as the first of five redirects', () async {
      final sent = <http.Request>[];
      await expectLater(
        postWith(
          sent,
          (request) => request.method == 'POST'
              ? seeOther('/loop')
              : http.Response('', 302, headers: {'location': '/loop'}),
        ),
        throwsA(
          isA<http.ClientException>().having(
            (e) => e.message,
            'message',
            'Redirect limit exceeded',
          ),
        ),
      );
      expect(sent, hasLength(6));
    });

    test('refuses a 303 from https to http', () async {
      final sent = <http.Request>[];
      await expectLater(
        postWith(sent, (_) => seeOther('http://api.chargeplus.co/plain')),
        throwsA(
          isA<http.ClientException>().having(
            (e) => e.message,
            'message',
            'Redirect from https refused',
          ),
        ),
      );
      expect(sent, hasLength(1));
    });

    final otherMethods = <String, Future<dynamic> Function(ApiRequestHelper)>{
      'put': (h) => h.put(uri: start, data: const {'a': 'b'}),
      'put form data': (h) => h.put(
        uri: start,
        data: const {'a': 'b'},
        contentType: ContentType.formData,
      ),
      'patch': (h) => h.patch(uri: start, data: const {'a': 'b'}),
      'patch form data': (h) => h.patch(
        uri: start,
        data: const {'a': 'b'},
        contentType: ContentType.formData,
      ),
      'delete': (h) => h.delete(uri: start),
    };
    for (final MapEntry(key: name, value: call) in otherMethods.entries) {
      test('$name does not follow a 303', () async {
        final sent = <http.Request>[];
        await expectLater(
          http.runWithClient(
            () => call(ApiRequestHelper()),
            () => MockClient((request) async {
              sent.add(request);
              return seeOther('/done');
            }),
          ),
          throwsA(isA<ServiceException>()),
        );
        expect(sent, hasLength(1));
      });
    }

    test('fails on a 303 without a location', () async {
      final sent = <http.Request>[];
      await expectLater(
        postWith(sent, (_) => http.Response('', 303)),
        throwsA(isA<http.ClientException>()),
      );
      expect(sent, hasLength(1));
    });

    for (final status in [301, 302, 307, 308]) {
      test('does not follow a $status from a POST', () async {
        final sent = <http.Request>[];
        await expectLater(
          postWith(
            sent,
            (_) =>
                http.Response('', status, headers: {'location': '/elsewhere'}),
          ),
          throwsA(anything),
        );
        expect(sent, hasLength(1));
      });
    }
  });

  // Run with `flutter test --dart-define=dart.vm.product=true` to check the
  // release-build host gate: debug and profile builds send every header to
  // every host, so the group is skipped there.
  group('release builds', skip: !kReleaseMode, () {
    final other = Uri.parse('https://chargeplus.co.example.com/upload');
    const secretHeaders = ['authorization', 'x-api-key', 'x-api-token'];
    late Map<String, String> sentHeaders;

    setUp(() {
      PackageInfo.setMockInitialValues(
        appName: 'app',
        packageName: 'co.chargeplus.app',
        version: '1.0.0',
        buildNumber: '1',
        buildSignature: '',
      );
    });

    Future<void> send(Future<dynamic> Function(ApiRequestHelper) call) {
      return http.runWithClient(
        () => call(ApiRequestHelper()),
        () => MockClient((request) async {
          sentHeaders = request.headers.map(
            (key, value) => MapEntry(key.toLowerCase(), value),
          );
          return http.Response(
            jsonEncode({'status': 200, 'result': <String, dynamic>{}}),
            200,
          );
        }),
      );
    }

    final calls = <String, Future<dynamic> Function(ApiRequestHelper)>{
      'get': (h) => h.get(uri: other, userToken: 'test-token'),
      'post': (h) =>
          h.post(uri: other, data: const {}, userToken: 'test-token'),
      'post form data': (h) => h.post(
        uri: other,
        data: const {'a': 'b'},
        userToken: 'test-token',
        contentType: ContentType.formData,
      ),
      'patch': (h) =>
          h.patch(uri: other, data: const {}, userToken: 'test-token'),
      'patch form data': (h) => h.patch(
        uri: other,
        data: const {'a': 'b'},
        userToken: 'test-token',
        contentType: ContentType.formData,
      ),
      'put': (h) => h.put(uri: other, data: const {}, userToken: 'test-token'),
      'put form data': (h) => h.put(
        uri: other,
        data: const {'a': 'b'},
        userToken: 'test-token',
        contentType: ContentType.formData,
      ),
      'delete': (h) => h.delete(uri: other, userToken: 'test-token'),
    };

    for (final MapEntry(key: name, value: call) in calls.entries) {
      test(
        '$name sends no key, token or Authorization to another host',
        () async {
          await send(call);

          for (final header in secretHeaders) {
            expect(sentHeaders.containsKey(header), isFalse, reason: header);
          }
        },
      );
    }

    test('get sends no key, token or Authorization to a redirect target '
        'on another host', () async {
      final requests = <http.BaseRequest>[];
      await http.runWithClient(
        () => ApiRequestHelper().get(
          uri: Uri.parse('https://api.chargeplus.co/a'),
          userToken: 'test-token',
        ),
        () => MockClient((request) async {
          requests.add(request);
          if (request.url.host == 'api.chargeplus.co') {
            return http.Response(
              '',
              302,
              headers: {'location': 'https://example.com/b'},
            );
          }
          return http.Response(
            jsonEncode({'status': 200, 'result': <String, dynamic>{}}),
            200,
          );
        }),
      );

      expect(requests.map((r) => r.url.host), [
        'api.chargeplus.co',
        'example.com',
      ]);
      final first = requests.first.headers.keys.map((k) => k.toLowerCase());
      final second = requests.last.headers.keys.map((k) => k.toLowerCase());
      for (final header in secretHeaders) {
        expect(first, contains(header), reason: header);
        expect(second, isNot(contains(header)), reason: header);
      }
    });

    for (final contentType in [ContentType.json, ContentType.formData]) {
      test('a ${contentType.name} post sends no key, token or Authorization '
          'to a 303 target on another host', () async {
        final requests = <http.BaseRequest>[];
        await http.runWithClient(
          () => ApiRequestHelper().post(
            uri: Uri.parse('https://api.chargeplus.co/a'),
            data: const {'a': 'b'},
            userToken: 'test-token',
            contentType: contentType,
          ),
          () => MockClient((request) async {
            requests.add(request);
            if (request.url.host == 'api.chargeplus.co') {
              return http.Response(
                '',
                303,
                headers: {'location': 'https://example.com/b'},
              );
            }
            return http.Response(
              jsonEncode({'status': 200, 'result': <String, dynamic>{}}),
              200,
            );
          }),
        );

        expect(requests.map((r) => '${r.method} ${r.url.host}'), [
          'POST api.chargeplus.co',
          'GET example.com',
        ]);
        final first = requests.first.headers.keys.map((k) => k.toLowerCase());
        final second = requests.last.headers.keys.map((k) => k.toLowerCase());
        for (final header in secretHeaders) {
          expect(first, contains(header), reason: header);
          expect(second, isNot(contains(header)), reason: header);
        }
      });
    }

    test('post sends the default headers to a 303 target on a Charge+ host '
        'only', () async {
      final requests = <http.BaseRequest>[];
      await http.runWithClient(
        () => ApiRequestHelper().post(
          uri: other,
          data: const {'a': 'b'},
          userToken: 'test-token',
        ),
        () => MockClient((request) async {
          requests.add(request);
          if (request.method == 'POST') {
            return http.Response(
              '',
              303,
              headers: {'location': 'https://api.chargeplus.co/b'},
            );
          }
          return http.Response(
            jsonEncode({'status': 200, 'result': <String, dynamic>{}}),
            200,
          );
        }),
      );

      final first = requests.first.headers.keys.map((k) => k.toLowerCase());
      final second = requests.last.headers.keys.map((k) => k.toLowerCase());
      for (final header in secretHeaders) {
        expect(first, isNot(contains(header)), reason: header);
      }
      expect(second, containsAll(['x-api-key', 'x-api-token']));
      expect(second, isNot(contains('authorization')));
    });

    for (final name in ['readBytes', 'readBytesWithHeaders']) {
      Future<dynamic> read(Uri uri) => name == 'readBytes'
          ? ApiRequestHelper().readBytes(uri: uri, userToken: 'test-token')
          : ApiRequestHelper().readBytesWithHeaders(
              uri: uri,
              userToken: 'test-token',
            );

      test('$name sends Authorization only to a Charge+ host', () async {
        final sent = <String, String?>{};
        Future<void> fetch(String url) => http.runWithClient(
          () => read(Uri.parse(url)),
          () => MockClient((request) async {
            sent[request.url.host] = request.headers.entries
                .where((e) => e.key.toLowerCase() == 'authorization')
                .map((e) => e.value)
                .firstOrNull;
            return http.Response.bytes(const [1], 200);
          }),
        );

        await fetch('https://files.chargeplus.co/a');
        await fetch('https://chargeplus.co.example.com/a');

        expect(sent, {
          'files.chargeplus.co': 'test-token',
          'chargeplus.co.example.com': null,
        });
      });
    }
  });
}

class _RecordingClient extends http.BaseClient {
  http.BaseRequest? request;
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    this.request = request;
    final body = jsonEncode({
      'status': 200,
      'result': {'ok': true},
    });
    return http.StreamedResponse(Stream.value(utf8.encode(body)), 200);
  }

  @override
  void close() => closed = true;
}

class _ScriptedClient extends http.BaseClient {
  _ScriptedClient(this.sent, this.respond);

  final List<http.BaseRequest> sent;
  final http.Response Function(http.BaseRequest request) respond;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    sent.add(request);
    final response = respond(request);
    return http.StreamedResponse(
      Stream.value(response.bodyBytes),
      response.statusCode,
      headers: response.headers,
    );
  }
}
