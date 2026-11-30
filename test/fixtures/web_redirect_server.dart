import 'dart:convert';
import 'dart:io';

Future<void> main(List<String> args) async {
  final port = args.isEmpty ? 8765 : int.parse(args.single);
  final target = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final source = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
  var targetRequests = 0;

  target.listen((request) async {
    if (request.method != 'OPTIONS') targetRequests++;
    await _respond(request, {'platform': request.headers.value('platform')});
  });

  source.listen((request) async {
    if (request.method == 'OPTIONS') {
      await _respond(request, null);
      return;
    }

    switch (request.uri.path) {
      case '/redirect':
      case '/redirect-301':
      case '/redirect-302':
      case '/redirect-303':
      case '/redirect-307':
      case '/redirect-308':
        await request.drain<void>();
        _setCorsHeaders(request);
        request.response
          ..statusCode = switch (request.uri.path) {
            '/redirect-301' => HttpStatus.movedPermanently,
            '/redirect-303' => HttpStatus.seeOther,
            '/redirect-307' => HttpStatus.temporaryRedirect,
            '/redirect-308' => HttpStatus.permanentRedirect,
            _ => HttpStatus.found,
          }
          ..headers.set('location', 'http://127.0.0.1:${target.port}/');
        await request.response.close();
      case '/target-requests':
        await _respond(request, targetRequests);
      default:
        await _respond(request, {
          'platform': request.headers.value('platform'),
        });
    }
  });

  stdout.writeln(source.port);
}

void _setCorsHeaders(HttpRequest request) {
  request.response.headers
    ..set('access-control-allow-origin', '*')
    ..set(
      'access-control-allow-methods',
      'GET, POST, PATCH, PUT, DELETE, OPTIONS',
    )
    ..set('access-control-allow-headers', '*');
}

Future<void> _respond(HttpRequest request, Object? body) async {
  await request.drain<void>();
  _setCorsHeaders(request);
  request.response.headers.contentType = ContentType.json;
  request.response.write(jsonEncode(body));
  await request.response.close();
}
