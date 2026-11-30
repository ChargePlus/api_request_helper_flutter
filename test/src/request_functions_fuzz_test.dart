import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:api_request_helper_flutter/api_request_helper_flutter.dart';
import 'package:exceptions_flutter/exceptions_flutter.dart';
import 'package:flutter_test/flutter_test.dart';

/// Seeded random bodies and status codes for [RequestFunctions.getResponse].
///
/// Invariants, per `.claude/extensions/review/gates.md` (Fuzz):
/// - it returns, or throws a [ServiceException] or a [FormatException];
///   never an `Error`, which escapes every `on Exception` arm in the apps;
/// - a thrown [FormatException] carries no part of the body.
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

  for (final seed in seeds) {
    test('getResponse keeps its invariants (seed $seed)', () {
      final random = Random(seed);
      final controller = StreamController<num>.broadcast();
      addTearDown(controller.close);

      for (var i = 0; i < casesPerSeed; i++) {
        final body = _body(random);
        final status = statuses[random.nextInt(statuses.length)];
        String where() => 'seed=$seed case=$i status=$status body=$body';

        try {
          RequestFunctions.getResponse(
            responseBody: body,
            statusCode: status,
            uri: uri,
            statusController: controller,
          );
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
  }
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
