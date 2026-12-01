import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:api_request_helper_flutter/api_request_helper_flutter.dart';
import 'package:exceptions_flutter/exceptions_flutter.dart';
import 'package:flutter_test/flutter_test.dart';

/// Seeded random bodies and status codes for [RequestFunctions.getResponse],
/// plus bodies nested past the redaction depth cap, and seeded nested maps for
/// [RequestFunctions.redactSensitive].
///
/// Invariants, per `.claude/extensions/review/gates.md` (Fuzz):
/// - `getResponse` returns, or throws a [ServiceException] or a
///   [FormatException]; never an `Error`, which escapes every `on Exception`
///   arm in the apps;
/// - a thrown [FormatException] carries no part of the body;
/// - `redactSensitive` leaves no sensitive value at any depth, keeps
///   `phoneNumber`, and never changes its input.
///
/// Every body hides a few `marker-<n>` strings, so a leak of any part of it
/// shows up in the exception's text. A failure prints the seed, the case
/// number, the status and the body.
void main() {
  const seeds = [1, 2, 3, 42, 4545];
  const casesPerSeed = 2000;
  const statuses = [
    200, 203, 204, 214, 201, 301, 400, 401, 403, //
    404, 418, 422, 429, 500, 502, 503,
  ];
  final uri = Uri.parse('https://example.com/api');
  final marker = RegExp('marker-[0-9]+');

  // The web JSON decoder overflows on a deep list before getResponse runs.
  const webDecoderOverflows = 'vm';

  for (final maps in [true, false]) {
    final shape = maps ? 'map' : 'list';
    test(
      'getResponse handles a 200,000-deep $shape body',
      testOn: maps ? null : webDecoderOverflows,
      () {
        final controller = StreamController<num>.broadcast();
        addTearDown(controller.close);
        expect(
          () => RequestFunctions.getResponse(
            responseBody: _deepBody(200000, maps: maps),
            statusCode: 200,
            uri: uri,
            statusController: controller,
          ),
          returnsNormally,
        );
      },
    );
  }

  test(
    'getResponse handles a 200,000-deep status in a 203 response',
    testOn: webDecoderOverflows,
    () {
      final controller = StreamController<num>.broadcast();
      addTearDown(controller.close);

      final result = RequestFunctions.getResponse(
        responseBody: _deepBody(200000, maps: false, field: 'status'),
        statusCode: 203,
        uri: uri,
        statusController: controller,
      );

      expect(result, isNull);
    },
  );

  test(
    'getResponse rejects a 200,000-deep status in a 200 response',
    testOn: webDecoderOverflows,
    () {
      final controller = StreamController<num>.broadcast();
      addTearDown(controller.close);

      expect(
        () => RequestFunctions.getResponse(
          responseBody: _deepBody(200000, maps: false, field: 'status'),
          statusCode: 200,
          uri: uri,
          statusController: controller,
        ),
        throwsFormatException,
      );
    },
  );

  for (final seed in seeds) {
    test('getResponse keeps its invariants (seed $seed)', () {
      final random = Random(seed);
      final controller = StreamController<num>.broadcast();
      addTearDown(controller.close);

      const deepCases = [63, 64, 65, 256, 2048];
      for (var i = 0; i < casesPerSeed + deepCases.length; i++) {
        final body = i < casesPerSeed
            ? _body(random)
            : _deepBody(deepCases[i - casesPerSeed], maps: random.nextBool());
        final status = statuses[random.nextInt(statuses.length)];
        String where() => 'seed=$seed case=$i status=$status body=$body';

        try {
          RequestFunctions.getResponse(
            responseBody: body,
            statusCode: status,
            uri: uri,
            statusController: controller,
          );
          if (body.trim().isEmpty) {
            expect(status, 204, reason: where());
          }
        } on ServiceException {
          // Expected for error statuses.
        } on FormatException catch (error) {
          expect(error.source, isNull, reason: where());
          final shown = error.toString();
          for (final leak in marker.allMatches(body)) {
            expect(shown, isNot(contains(leak[0])), reason: where());
          }
        } on Object catch (error) {
          fail('${error.runtimeType} escaped: $error\n${where()}');
        }
      }
    });

    test('redactSensitive keeps its invariants (seed $seed)', () {
      final random = Random(seed);
      const keyParts = [
        ['password'],
        ['token'],
        ['api', 'key'],
        ['x', 'api', 'key'],
        ['authorization'],
        ['client', 'secret'],
        ['card', 'number'],
      ];
      const separators = ['', '-', '_', ' ', '.'];

      for (var i = 0; i < 100; i++) {
        final secrets = <String>[];
        final phones = <String>[];
        var input = <String, dynamic>{};
        final levels = 1 + random.nextInt(33);
        for (var level = 0; level < levels; level++) {
          final parts = keyParts[random.nextInt(keyParts.length)];
          final separator = separators[random.nextInt(separators.length)];
          final key = parts
              .join(separator)
              .split('')
              .map((char) => random.nextBool() ? char.toUpperCase() : char)
              .join();
          final secret = '<secret-$seed-$i-$level>';
          final phone = '<phone-$seed-$i-$level>';
          secrets.add(secret);
          phones.add(phone);
          input = {
            key: secret,
            'phoneNumber': phone,
            'child': random.nextBool() ? input : [input],
          };
        }

        final snapshot = json.decode(json.encode(input));
        final output = RequestFunctions.redactSensitive(input).toString();
        final reason = 'seed=$seed case=$i input=$snapshot';
        for (final secret in secrets) {
          expect(output, isNot(contains(secret)), reason: reason);
        }
        for (final phone in phones) {
          expect(output, contains(phone), reason: reason);
        }
        expect(input, equals(snapshot), reason: reason);
      }
    });
  }
}

String _deepBody(int depth, {required bool maps, String field = 'result'}) {
  final body = StringBuffer('{"$field":');
  final open = maps ? '{"child":' : '[';
  final close = maps ? '}' : ']';
  for (var i = 0; i < depth; i++) {
    body.write(open);
  }
  body.write('{"password":"marker-20000"}');
  for (var i = 0; i < depth; i++) {
    body.write(close);
  }
  return (body..write('}')).toString();
}

String _marker(Random random) => 'marker-${random.nextInt(1 << 30)}';

Object? _value(Random random, int depth) {
  switch (random.nextInt(depth > 2 ? 6 : 8)) {
    case 0:
      return null;
    case 1:
      return random.nextBool();
    case 2:
      return random.nextInt(1000) - 100;
    case 3:
      return random.nextDouble() * 1000;
    case 4:
      return const ['', '   ', 'ok', '422', 'abc', '\n\t'][random.nextInt(6)];
    case 5:
      return _marker(random);
    case 6:
      return List.generate(random.nextInt(4), (_) => _value(random, depth + 1));
    default:
      const keys = ['message', 'msg', 'status', 'result', 'password', 'a'];
      return {
        for (var i = 0; i < random.nextInt(4); i++)
          keys[random.nextInt(keys.length)]: _value(random, depth + 1),
      };
  }
}

String _body(Random random) {
  switch (random.nextInt(10)) {
    case 0:
      // Not JSON at all: a proxy page, a truncated or empty response.
      final text = _marker(random);
      final bodies = [
        '',
        '   ',
        '\n',
        '<html>$text</html>',
        '{"token":"$text"',
        text,
        '{',
      ];
      return bodies[random.nextInt(bodies.length)];
    case 1:
      // JSON, but not the envelope.
      return json.encode(_value(random, 3));
    default:
      final statuses = [
        200, 400, 422, 500, 204, '422', 'ok', 422.0, null, true, //
        {'a': 1}, <Object?>[], _marker(random),
        'NaN', 'Infinity', '1e3', '200.0', '0x1F', //
        ' 422 ', '+422', '200', '+200', ' 200 ', '-1', 200.0,
      ];
      final status = statuses[random.nextInt(statuses.length)];
      return json.encode({
        if (random.nextBool()) 'status': status,
        if (random.nextInt(3) > 0) 'message': _value(random, 1),
        if (random.nextBool()) 'msg': _value(random, 1),
        if (random.nextBool()) 'result': _value(random, 1),
      });
  }
}
