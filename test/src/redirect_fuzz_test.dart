@TestOn('vm')
library;

import 'dart:convert';
import 'dart:math';

import 'package:api_request_helper_flutter/api_request_helper_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// Seeded redirect chains through every method on a native build. Every call
/// either returns or throws an [Exception], never an [Error], and sends at
/// most six requests. Only a GET's redirects and a POST's 303 are followed.
/// No request sends `Authorization` once the chain has left the first host,
/// scheme or port, and in a release build no request sends a secret header to
/// a host outside Charge+. A failure prints the seed, the case and the chain.
void main() {
  const seeds = [1, 2, 3, 42, 4545];
  const secretHeaders = ['authorization', 'x-api-key', 'x-api-token'];
  const hosts = [
    'https://api.chargeplus.co',
    'https://files.chargeplus.co',
    'https://chargeplus.co.example.com',
    'https://example.com',
    'http://api.chargeplus.co',
    'https://api.chargeplus.co:8443',
  ];
  const oddLocations = [
    '',
    ' ',
    'mailto:a@example.com',
    'http://[::1',
    '//example.com/x',
    '?q=1',
    '#frag',
    '../up',
    'ftp://example.com/a',
    'https://',
    'https://exämple.com/ü',
    '/%zz',
  ];
  const statuses = [200, 204, 301, 302, 303, 307, 308, 400, 500];

  setUp(() {
    PackageInfo.setMockInitialValues(
      appName: 'app',
      packageName: 'co.chargeplus.app',
      version: '1.0.0',
      buildNumber: '1',
      buildSignature: '',
    );
  });

  final calls = <String, Future<dynamic> Function(ApiRequestHelper, Uri)>{
    'get': (h, uri) => h.get(uri: uri, userToken: 'test-token', maxAttempts: 1),
    'post': (h, uri) =>
        h.post(uri: uri, data: const {'a': 'b'}, userToken: 'test-token'),
    'post form data': (h, uri) => h.post(
      uri: uri,
      data: const {'a': 'b'},
      userToken: 'test-token',
      contentType: ContentType.formData,
    ),
    'patch': (h, uri) =>
        h.patch(uri: uri, data: const {'a': 'b'}, userToken: 'test-token'),
    'put': (h, uri) =>
        h.put(uri: uri, data: const {'a': 'b'}, userToken: 'test-token'),
    'delete': (h, uri) => h.delete(uri: uri, userToken: 'test-token'),
  };

  for (final seed in seeds) {
    test('redirect chains keep their invariants (seed $seed)', () async {
      final random = Random(seed);
      for (var i = 0; i < 200; i++) {
        final name = calls.keys.elementAt(random.nextInt(calls.length));
        final start = Uri.parse('${hosts[random.nextInt(hosts.length)]}/s');
        final chain = <String>[];
        final sent = <http.Request>[];

        String location() => random.nextInt(4) == 0
            ? oddLocations[random.nextInt(oddLocations.length)]
            : random.nextBool()
            ? '/p${random.nextInt(9)}'
            : '${hosts[random.nextInt(hosts.length)]}/p${random.nextInt(9)}';

        Object? outcome;
        try {
          outcome = await http.runWithClient(
            () => calls[name]!(ApiRequestHelper(), start),
            () => MockClient((request) async {
              sent.add(request);
              final status = statuses[random.nextInt(statuses.length)];
              final to = location();
              chain.add('${request.method} ${request.url} -> $status $to');
              return http.Response(
                jsonEncode({'status': status, 'result': <String, dynamic>{}}),
                status,
                headers: {'location': to},
              );
            }),
          );
        } on Exception catch (error) {
          outcome = error;
        } on Object catch (error) {
          fail(
            '${error.runtimeType} escaped: $error\n'
            'seed=$seed case=$i $name\n${chain.join('\n')}',
          );
        }

        final reason =
            'seed=$seed case=$i $name outcome=$outcome\n'
            '${chain.join('\n')}';
        expect(sent.length, lessThanOrEqualTo(6), reason: reason);
        if (sent.length > 1) {
          final firstStatus = chain.first.split(' -> ').last.split(' ').first;
          expect(name, anyOf('get', startsWith('post')), reason: reason);
          if (name.startsWith('post')) {
            expect(firstStatus, '303', reason: reason);
          }
        }
        for (final (index, request) in sent.indexed) {
          final keys = request.headers.keys.map((k) => k.toLowerCase());
          final first = sent.first.url;
          final leftOrigin = sent
              .take(index + 1)
              .any(
                (r) =>
                    r.url.host != first.host ||
                    r.url.scheme != first.scheme ||
                    r.url.port != first.port,
              );
          if (leftOrigin) {
            expect(keys, isNot(contains('authorization')), reason: reason);
          }
          final host = request.url.host;
          final chargeplus =
              host == 'chargeplus.co' || host.endsWith('.chargeplus.co');
          if (kReleaseMode && !chargeplus) {
            for (final header in secretHeaders) {
              expect(keys, isNot(contains(header)), reason: reason);
            }
          }
          if (index > 0) expect(request.method, 'GET', reason: reason);
        }
      }
    });
  }
}
