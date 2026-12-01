import 'dart:async';
import 'dart:convert';

import 'package:api_request_helper_flutter/src/request_functions.dart';
import 'package:exceptions_flutter/exceptions_flutter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('RequestFunctions', () {
    group('getMultipartRequest', () {
      // Tests go here
    });

    group('redactSensitive', () {
      test('masks password, cvv and number values', () {
        final redacted = RequestFunctions.redactSensitive({
          'username': 'jane',
          'password': 'hunter2',
          'cvv': '123',
          'number': '4111111111111111',
        });

        expect(redacted['username'], 'jane');
        expect(redacted['password'], '***');
        expect(redacted['cvv'], '***');
        expect(redacted['number'], '***');
      });

      test('matches sensitive keys case-insensitively and as substrings', () {
        final redacted = RequestFunctions.redactSensitive({
          'cardNumber': '4111111111111111',
          'cardCvv': '123',
          'Password': 'secret',
        });

        expect(redacted['cardNumber'], '***');
        expect(redacted['cardCvv'], '***');
        expect(redacted['Password'], '***');
      });

      test('masks card expiry variants', () {
        final redacted = RequestFunctions.redactSensitive({
          'expiration': '12/29',
          'cardExpiry': '12/29',
        });

        expect(redacted['expiration'], '***');
        expect(redacted['cardExpiry'], '***');
      });

      test('masks auth tokens, secrets and api keys', () {
        final redacted = RequestFunctions.redactSensitive({
          'accessToken': 'eyJabc',
          'refreshToken': 'eyJxyz',
          'clientSecret': 'shh',
          'api_key': 'k-123',
          'Authorization': 'Bearer eyJ',
        });

        expect(redacted['accessToken'], '***');
        expect(redacted['refreshToken'], '***');
        expect(redacted['clientSecret'], '***');
        expect(redacted['api_key'], '***');
        expect(redacted['Authorization'], '***');
      });

      test('does not over-redact unrelated *number fields', () {
        final redacted = RequestFunctions.redactSensitive({
          'phoneNumber': '5551234',
          'accountNumber': '00012345',
        });

        expect(redacted['phoneNumber'], '5551234');
        expect(redacted['accountNumber'], '00012345');
      });

      test('redacts sensitive keys inside nested maps', () {
        final redacted = RequestFunctions.redactSensitive({
          'card': {
            'number': '4111111111111111',
            'cvv': '123',
            'holder': 'Jane',
          },
        });

        expect(redacted['card'], {
          'number': '***',
          'cvv': '***',
          'holder': 'Jane',
        });
      });

      test('redacts sensitive keys inside lists of maps', () {
        final redacted = RequestFunctions.redactSensitive({
          'cards': [
            {'number': '4111111111111111', 'label': 'primary'},
            {'number': '5500000000000004', 'label': 'backup'},
          ],
        });

        expect(redacted['cards'], [
          {'number': '***', 'label': 'primary'},
          {'number': '***', 'label': 'backup'},
        ]);
      });

      test('leaves non-sensitive values untouched', () {
        final original = {'email': 'a@b.com', 'amount': 500};
        final redacted = RequestFunctions.redactSensitive(original);

        expect(redacted, equals(original));
      });

      test('does not mutate the original map', () {
        final original = {'password': 'hunter2'};
        RequestFunctions.redactSensitive(original);

        expect(original['password'], 'hunter2');
      });

      test('does not mutate nested collections in the original map', () {
        final original = {
          'card': {'number': '4111111111111111'},
        };
        RequestFunctions.redactSensitive(original);

        expect(original['card'], {'number': '4111111111111111'});
      });

      test('redacts the last visited map and replaces deeper collections', () {
        final original = <String, dynamic>{
          'password': 'test-at-cap-marker',
          'phoneNumber': 'test-phone-marker',
          'child': [
            {'password': 'test-below-cap-marker'},
          ],
        };
        var root = original;
        for (var depth = 0; depth < 64; depth++) {
          root = <String, dynamic>{'child': root};
        }

        final output = RequestFunctions.redactSensitive(root);
        var lastMap = output;
        for (var depth = 0; depth < 64; depth++) {
          lastMap = lastMap['child'] as Map<String, dynamic>;
        }

        expect(lastMap['child'], '<nested too deep>');
        expect(lastMap['password'], '***');
        expect(lastMap['phoneNumber'], 'test-phone-marker');
        expect(output.toString(), isNot(contains('test-below-cap-marker')));
      });
    });

    group('getResponse', () {
      final mockUri = Uri.parse('https://example.com/api');

      group('status code 200 with status 200 in response', () {
        const responseBody = '{"status":200,"result":{"data":"success"}}';
        const statusCode = 200;
        final responseJson = json.decode(responseBody) as Map<String, dynamic>;

        test('status controller emits 200', () async {
          final statusController = StreamController<num>();
          final emittedStatusCodes = <num>[];
          statusController.stream.listen(emittedStatusCodes.add);

          RequestFunctions.getResponse(
            responseBody: responseBody,
            statusCode: statusCode,
            uri: mockUri,
            statusController: statusController,
          );
          await statusController.close();

          expect(emittedStatusCodes, equals([200]));
        });

        test('returns result', () {
          final result = RequestFunctions.getResponse(
            responseBody: responseBody,
            statusCode: statusCode,
            uri: mockUri,
            statusController: StreamController<num>(),
          );

          expect(result, equals(responseJson['result']));
        });

        test('returns response body', () {
          final result = RequestFunctions.getResponse(
            responseBody: responseBody,
            statusCode: statusCode,
            uri: mockUri,
            statusController: StreamController<num>(),
            isResult: false,
          );

          expect(result, equals(responseJson));
        });
      });

      group('status code 200 with status of non 200 in response', () {
        test('status controller emits 300', () async {
          final statusController = StreamController<num>();
          final emittedStatusCodes = <num>[];
          statusController.stream.listen(emittedStatusCodes.add);

          try {
            RequestFunctions.getResponse(
              responseBody: '{"status":300,"result":{"data":"success"}}',
              statusCode: 200,
              uri: mockUri,
              statusController: statusController,
            );
            fail('Should have thrown an exception');
          } on Exception catch (e) {
            expect(e, isA<ServiceException>());
            expect((e as ServiceException).code, '300');
          }

          await statusController.close();
          expect(emittedStatusCodes, equals([300]));
        });

        test('status controller emits 400', () async {
          final statusController = StreamController<num>();
          final emittedStatusCodes = <num>[];
          statusController.stream.listen(emittedStatusCodes.add);

          try {
            RequestFunctions.getResponse(
              responseBody:
                  '''{"status":400,"result":{"display_message_key":"auth-sendOTPError"}}''',
              statusCode: 200,
              uri: mockUri,
              statusController: statusController,
            );
            fail('Should have thrown an exception');
          } on Exception catch (e) {
            expect(e, isA<ServiceException>());
            final error = e as ServiceException;
            expect(error.code, 'bad-request');
            expect(error.message, 'The server could not process the request');
            expect(error.displayMessageKey, 'auth-sendOTPError');
          }

          await statusController.close();
          expect(emittedStatusCodes, equals([400]));
        });
      });
    });

    group('getResponse with an HTTP 200 body status', () {
      final uri = Uri.parse('https://example.com/api');
      late StreamController<num> controller;
      late Future<List<num>> emittedStatuses;

      setUp(() {
        controller = StreamController<num>();
        emittedStatuses = controller.stream.toList();
      });

      tearDown(() => controller.close());

      dynamic call(String status) => RequestFunctions.getResponse(
        responseBody: '{"status":$status,"result":"success"}',
        statusCode: 200,
        uri: uri,
        statusController: controller,
      );

      for (final status in [
        '"NaN"',
        '"Infinity"',
        '"1e3"',
        '"200.0"',
        '"0x1F"',
        '422.0',
        'true',
        '{"a":1}',
        '[]',
        'null',
        '1e400',
        '"9007199254740992"',
        '"99999999999999999999999999"',
      ]) {
        test('rejects $status without exposing or emitting it', () async {
          expect(
            () => call(status),
            throwsA(
              isA<FormatException>()
                  .having((e) => e.source, 'source', isNull)
                  .having(
                    (e) => e.toString(),
                    'exception text',
                    'FormatException: '
                        'The response body status is not an integer',
                  ),
            ),
          );
          await controller.close();
          expect(await emittedStatuses, isEmpty);
          // In a JavaScript web build json.decode reads 422.0 as an int.
        }, testOn: status == '422.0' ? 'vm' : null);
      }

      for (final status in ['"422"', '" 422 "', '"+422"', '422']) {
        test('maps $status to unprocessable-entity and emits 422', () async {
          expect(
            () => call(status),
            throwsA(
              isA<ServiceException>().having(
                (e) => e.code,
                'code',
                'unprocessable-entity',
              ),
            ),
          );
          await controller.close();
          expect(await emittedStatuses, [422]);
        });
      }

      for (final status in ['"200"', '"+200"', '" 200 "', '200.0']) {
        test('returns the result for $status and emits HTTP 200', () async {
          expect(call(status), 'success');
          await controller.close();
          expect(await emittedStatuses, [200]);
        });
      }

      test('accepts a negative decimal body status', () async {
        expect(
          () => call('"-1"'),
          throwsA(isA<ServiceException>().having((e) => e.code, 'code', '-1')),
        );
        await controller.close();
        expect(await emittedStatuses, [-1]);
      });
    });

    group('getResponse with an empty body', () {
      final uri = Uri.parse('https://example.com/api');
      late StreamController<num> statusController;

      setUp(() => statusController = StreamController<num>());
      tearDown(() => statusController.close());

      for (final (status, body, description) in [
        (204, '', 'empty'),
        (204, ' \n\t', 'whitespace-only'),
      ]) {
        for (final isResult in [true, false]) {
          test('$status $description body with isResult $isResult', () async {
            final emittedStatus = statusController.stream.first;

            expect(
              RequestFunctions.getResponse(
                responseBody: body,
                statusCode: status,
                uri: uri,
                statusController: statusController,
                isResult: isResult,
              ),
              isResult ? isNull : equals(<String, dynamic>{}),
            );
            expect(await emittedStatus, status);
          });
        }
      }

      for (final status in [200, 203, 214]) {
        for (final body in ['', ' \n\t']) {
          test('$status with body ${json.encode(body)} throws a '
              'FormatException and emits the status', () async {
            final emittedStatus = statusController.stream.first;

            expect(
              () => RequestFunctions.getResponse(
                responseBody: body,
                statusCode: status,
                uri: uri,
                statusController: statusController,
              ),
              throwsA(
                isA<FormatException>().having(
                  (e) => e.message,
                  'message',
                  'The response body is empty',
                ),
              ),
            );
            expect(await emittedStatus, status);
          });
        }
      }

      test('500 throws a ServiceException and emits the status', () async {
        final emittedStatus = statusController.stream.first;

        expect(
          () => RequestFunctions.getResponse(
            responseBody: '',
            statusCode: 500,
            uri: uri,
            statusController: statusController,
          ),
          throwsA(
            isA<ServiceException>()
                .having((e) => e.code, 'code', 'internal-server-error')
                .having(
                  (e) => e.message,
                  'message',
                  'Server has encountered issue',
                )
                .having(
                  (e) => e.displayMessageKey,
                  'displayMessageKey',
                  isNull,
                ),
          ),
        );
        expect(await emittedStatus, 500);
      });
    });

    group('getResponse with a body that is not the envelope', () {
      final mockUri = Uri.parse('https://example.com/api');
      late StreamController<num> statusController;

      setUp(() => statusController = StreamController<num>.broadcast());
      tearDown(() => statusController.close());

      dynamic call(String body, {num statusCode = 200}) =>
          RequestFunctions.getResponse(
            responseBody: body,
            statusCode: statusCode,
            uri: mockUri,
            statusController: statusController,
          );

      // Each of these used to throw a TypeError, an Error that no
      // `on Exception` arm catches, so the caller waited forever.
      for (final body in ['[1,2]', '"text"', '42', 'null', 'true']) {
        test('$body is a FormatException, not a TypeError', () {
          expect(() => call(body), throwsFormatException);
        });
      }

      test('a non-2xx body with no result is a ServiceException', () {
        expect(
          () => call('{"status":500,"message":"boom"}', statusCode: 500),
          throwsA(
            isA<ServiceException>()
                .having((e) => e.code, 'code', 'internal-server-error')
                .having((e) => e.displayMessageKey, 'key', isNull),
          ),
        );
      });

      // The subscriber PATCH's real answer to an invalid date
      // (chargeplus_partner#600), with the result missing or null.
      for (final body in [
        '{"message":"Fail On Date Validation","status":400}',
        '{"message":"Fail On Date Validation","status":400,"result":null}',
      ]) {
        test('$body is a bad-request', () {
          expect(
            () => call(body),
            throwsA(
              isA<ServiceException>()
                  .having((e) => e.code, 'code', 'bad-request')
                  .having((e) => e.displayMessageKey, 'key', isNull),
            ),
          );
        });
      }

      test('a result that is not a map still raises the ServiceException', () {
        expect(
          () => call('{"status":400,"result":"nope"}'),
          throwsA(
            isA<ServiceException>().having(
              (e) => e.displayMessageKey,
              'key',
              isNull,
            ),
          ),
        );
      });

      test('a display_message_key that is not a string is ignored', () {
        expect(
          () => call('{"status":400,"result":{"display_message_key":7}}'),
          throwsA(
            isA<ServiceException>().having(
              (e) => e.displayMessageKey,
              'key',
              isNull,
            ),
          ),
        );
      });

      test('a message that is not a string does not break the exception', () {
        expect(
          () => call('{"status":400,"message":{"a":1},"result":{}}'),
          throwsA(isA<ServiceException>()),
        );
      });

      // A FormatException prints its message and its source; neither may
      // carry any part of the body.
      for (final (name, body, statusCode) in [
        ('a body that is not JSON', '<html>secret-marker</html>', 502),
        ('a truncated JSON body', '{"token":"secret-marker"', 200),
        // A contract violation stays loud, not a success.
        (
          'a body status that is not an integer',
          '{"status":"secret-marker","result":{"data":1}}',
          200,
        ),
      ]) {
        test('$name throws a FormatException without the body', () {
          expect(
            () => call(body, statusCode: statusCode),
            throwsA(
              isA<FormatException>()
                  .having((e) => e.source, 'source', isNull)
                  .having(
                    (e) => e.toString(),
                    'toString',
                    isNot(contains('secret-marker')),
                  ),
            ),
          );
        });
      }

      test('a string message reaches an unmapped code, and msg is the '
          'fallback', () {
        expect(
          () => call('{"status":418,"message":"teapot","result":{}}'),
          throwsA(
            isA<ServiceException>()
                .having((e) => e.code, 'code', '418')
                .having((e) => e.message, 'message', 'teapot'),
          ),
        );
        expect(
          () => call('{"status":418,"message":null,"msg":"short","result":{}}'),
          throwsA(
            isA<ServiceException>().having(
              (e) => e.message,
              'message',
              'short',
            ),
          ),
        );
      });

      test('a 200 with no result still returns null (unchanged)', () {
        // Callers cast this themselves. Making it an error is a decision for
        // every consumer in lockstep, so it is not made here.
        expect(call('{"status":200,"message":"ok"}'), isNull);
      });
    });

    group('getException', () {
      const defaultDisplayMessageKey = 'display-message-key';

      group('301', () {
        const defaultCode = 'invalid-credentials';
        const defaultMessage = 'Credentials are invalid';

        test('w/o displayMessageKey', () {
          final exception = RequestFunctions.getException(statusCode: 301);
          expect(exception.code, defaultCode);
          expect(exception.message, defaultMessage);
          expect(exception.displayMessageKey, isNull);
        });
        test('w/ displayMessageKey', () {
          final exception = RequestFunctions.getException(
            statusCode: 301,
            displayMessageKey: defaultDisplayMessageKey,
          );
          expect(exception.code, defaultCode);
          expect(exception.message, defaultMessage);
          expect(exception.displayMessageKey, defaultDisplayMessageKey);
        });
      });

      group('400', () {
        const defaultCode = 'bad-request';
        const defaultMessage = 'The server could not process the request';

        test('w/o displayMessageKey', () {
          final exception = RequestFunctions.getException(statusCode: 400);
          expect(exception.code, defaultCode);
          expect(exception.message, defaultMessage);
          expect(exception.displayMessageKey, isNull);
        });
        test('w/ displayMessageKey', () {
          final exception = RequestFunctions.getException(
            statusCode: 400,
            displayMessageKey: defaultDisplayMessageKey,
          );
          expect(exception.code, defaultCode);
          expect(exception.message, defaultMessage);
          expect(exception.displayMessageKey, defaultDisplayMessageKey);
        });
      });

      group('401', () {
        const defaultCode = 'unauthorized';
        const defaultMessage = 'Could not authorize user';

        test('w/o displayMessageKey', () {
          final exception = RequestFunctions.getException(statusCode: 401);
          expect(exception.code, defaultCode);
          expect(exception.message, defaultMessage);
          expect(exception.displayMessageKey, isNull);
        });
        test('w/ displayMessageKey', () {
          final exception = RequestFunctions.getException(
            statusCode: 401,
            displayMessageKey: defaultDisplayMessageKey,
          );
          expect(exception.code, defaultCode);
          expect(exception.message, defaultMessage);
          expect(exception.displayMessageKey, defaultDisplayMessageKey);
        });
      });

      group('403', () {
        const defaultCode = 'insufficient-permission';
        const defaultMessage = 'User do not have permission';

        test('w/o displayMessageKey', () {
          final exception = RequestFunctions.getException(statusCode: 403);
          expect(exception.code, defaultCode);
          expect(exception.message, defaultMessage);
          expect(exception.displayMessageKey, isNull);
        });
        test('w/ displayMessageKey', () {
          final exception = RequestFunctions.getException(
            statusCode: 403,
            displayMessageKey: defaultDisplayMessageKey,
          );
          expect(exception.code, defaultCode);
          expect(exception.message, defaultMessage);
          expect(exception.displayMessageKey, defaultDisplayMessageKey);
        });
      });

      group('404', () {
        const defaultCode = 'not-found';
        const defaultMessage = 'Could not retrieve resource';

        test('w/o displayMessageKey', () {
          final exception = RequestFunctions.getException(statusCode: 404);
          expect(exception.code, defaultCode);
          expect(exception.message, defaultMessage);
          expect(exception.displayMessageKey, isNull);
        });
        test('w/ displayMessageKey', () {
          final exception = RequestFunctions.getException(
            statusCode: 404,
            displayMessageKey: defaultDisplayMessageKey,
          );
          expect(exception.code, defaultCode);
          expect(exception.message, defaultMessage);
          expect(exception.displayMessageKey, defaultDisplayMessageKey);
        });
      });

      group('405', () {
        const defaultCode = 'method-not-allowed';
        const defaultMessage = 'Could not perform action';

        test('w/o displayMessageKey', () {
          final exception = RequestFunctions.getException(statusCode: 405);
          expect(exception.code, defaultCode);
          expect(exception.message, defaultMessage);
          expect(exception.displayMessageKey, isNull);
        });
        test('w/ displayMessageKey', () {
          final exception = RequestFunctions.getException(
            statusCode: 405,
            displayMessageKey: defaultDisplayMessageKey,
          );
          expect(exception.code, defaultCode);
          expect(exception.message, defaultMessage);
          expect(exception.displayMessageKey, defaultDisplayMessageKey);
        });
      });

      group('406', () {
        const defaultCode = 'not-acceptable';
        const defaultMessage = 'Could not perform action';

        test('w/o displayMessageKey', () {
          final exception = RequestFunctions.getException(statusCode: 406);
          expect(exception.code, defaultCode);
          expect(exception.message, defaultMessage);
          expect(exception.displayMessageKey, isNull);
        });
        test('w/ displayMessageKey', () {
          final exception = RequestFunctions.getException(
            statusCode: 406,
            displayMessageKey: defaultDisplayMessageKey,
          );
          expect(exception.code, defaultCode);
          expect(exception.message, defaultMessage);
          expect(exception.displayMessageKey, defaultDisplayMessageKey);
        });
      });

      group('408', () {
        const defaultCode = 'request-timeout';
        const defaultMessage = 'Request has timed out';

        test('w/o displayMessageKey', () {
          final exception = RequestFunctions.getException(statusCode: 408);
          expect(exception.code, defaultCode);
          expect(exception.message, defaultMessage);
          expect(exception.displayMessageKey, isNull);
        });
        test('w/ displayMessageKey', () {
          final exception = RequestFunctions.getException(
            statusCode: 408,
            displayMessageKey: defaultDisplayMessageKey,
          );
          expect(exception.code, defaultCode);
          expect(exception.message, defaultMessage);
          expect(exception.displayMessageKey, defaultDisplayMessageKey);
        });
      });

      group('422', () {
        const defaultCode = 'unprocessable-entity';
        const defaultMessage =
            'Could not process due to possible semantic errors';

        test('w/o displayMessageKey', () {
          final exception = RequestFunctions.getException(statusCode: 422);
          expect(exception.code, defaultCode);
          expect(exception.message, defaultMessage);
          expect(exception.displayMessageKey, isNull);
        });
        test('w/ displayMessageKey', () {
          final exception = RequestFunctions.getException(
            statusCode: 422,
            displayMessageKey: defaultDisplayMessageKey,
          );
          expect(exception.code, defaultCode);
          expect(exception.message, defaultMessage);
          expect(exception.displayMessageKey, defaultDisplayMessageKey);
        });
      });

      group('428', () {
        const defaultCode = 'security-rejections';
        const defaultMessage = 'Security Rejections';

        test('w/o displayMessageKey', () {
          final exception = RequestFunctions.getException(statusCode: 428);
          expect(exception.code, defaultCode);
          expect(exception.message, defaultMessage);
          expect(exception.displayMessageKey, isNull);
        });
        test('w/ displayMessageKey', () {
          final exception = RequestFunctions.getException(
            statusCode: 428,
            displayMessageKey: defaultDisplayMessageKey,
          );
          expect(exception.code, defaultCode);
          expect(exception.message, defaultMessage);
          expect(exception.displayMessageKey, defaultDisplayMessageKey);
        });
      });

      group('429', () {
        const defaultCode = 'too-many-requests';
        const defaultMessage = 'Too many requests';

        test('w/o displayMessageKey', () {
          final exception = RequestFunctions.getException(statusCode: 429);
          expect(exception.code, defaultCode);
          expect(exception.message, defaultMessage);
          expect(exception.displayMessageKey, isNull);
        });
        test('w/ displayMessageKey', () {
          final exception = RequestFunctions.getException(
            statusCode: 429,
            displayMessageKey: defaultDisplayMessageKey,
          );
          expect(exception.code, defaultCode);
          expect(exception.message, defaultMessage);
          expect(exception.displayMessageKey, defaultDisplayMessageKey);
        });
      });

      group('500', () {
        const defaultCode = 'internal-server-error';
        const defaultMessage = 'Server has encountered issue';

        test('w/o displayMessageKey', () {
          final exception = RequestFunctions.getException(statusCode: 500);
          expect(exception.code, defaultCode);
          expect(exception.message, defaultMessage);
          expect(exception.displayMessageKey, isNull);
        });
        test('w/ displayMessageKey', () {
          final exception = RequestFunctions.getException(
            statusCode: 500,
            displayMessageKey: defaultDisplayMessageKey,
          );
          expect(exception.code, defaultCode);
          expect(exception.message, defaultMessage);
          expect(exception.displayMessageKey, defaultDisplayMessageKey);
        });
      });

      group('502', () {
        const defaultCode = 'bad-gateway';
        const defaultMessage = 'Server received invalid response';

        test('w/o displayMessageKey', () {
          final exception = RequestFunctions.getException(statusCode: 502);
          expect(exception.code, defaultCode);
          expect(exception.message, defaultMessage);
          expect(exception.displayMessageKey, isNull);
        });
        test('w/ displayMessageKey', () {
          final exception = RequestFunctions.getException(
            statusCode: 502,
            displayMessageKey: defaultDisplayMessageKey,
          );
          expect(exception.code, defaultCode);
          expect(exception.message, defaultMessage);
          expect(exception.displayMessageKey, defaultDisplayMessageKey);
        });
      });

      group('503', () {
        const defaultCode = 'server-unavailable';
        const defaultMessage = 'Server is not available';

        test('w/o displayMessageKey', () {
          final exception = RequestFunctions.getException(statusCode: 503);
          expect(exception.code, defaultCode);
          expect(exception.message, defaultMessage);
          expect(exception.displayMessageKey, isNull);
        });
        test('w/ displayMessageKey', () {
          final exception = RequestFunctions.getException(
            statusCode: 503,
            displayMessageKey: defaultDisplayMessageKey,
          );
          expect(exception.code, defaultCode);
          expect(exception.message, defaultMessage);
          expect(exception.displayMessageKey, defaultDisplayMessageKey);
        });
      });

      group('504', () {
        const defaultCode = 'gateway-timeout';
        const defaultMessage = 'Server has timed out';

        test('w/o displayMessageKey', () {
          final exception = RequestFunctions.getException(statusCode: 504);
          expect(exception.code, defaultCode);
          expect(exception.message, defaultMessage);
          expect(exception.displayMessageKey, isNull);
        });
        test('w/ displayMessageKey', () {
          final exception = RequestFunctions.getException(
            statusCode: 504,
            displayMessageKey: defaultDisplayMessageKey,
          );
          expect(exception.code, defaultCode);
          expect(exception.message, defaultMessage);
          expect(exception.displayMessageKey, defaultDisplayMessageKey);
        });
      });

      group('default handling', () {
        const defaultMessage = 'unknown error';

        test('w/o displayMessageKey', () {
          final exception = RequestFunctions.getException(
            statusCode: 999,
            errorMessage: defaultMessage,
          );
          expect(exception.code, '999');
          expect(exception.message, defaultMessage);
          expect(exception.displayMessageKey, isNull);
        });
        test('w/ displayMessageKey', () {
          final exception = RequestFunctions.getException(
            statusCode: 999,
            displayMessageKey: defaultDisplayMessageKey,
            errorMessage: defaultMessage,
          );
          expect(exception.code, '999');
          expect(exception.message, defaultMessage);
          expect(exception.displayMessageKey, defaultDisplayMessageKey);
        });
      });
    });
  });
}
