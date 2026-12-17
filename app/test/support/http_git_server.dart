import 'dart:convert';
import 'dart:io';

Future<HttpServer> startGitHttpServer({
  required Directory root,
  required String backend,
  SecurityContext? tls,
  bool authenticated = false,
  String? redirectTo,
  void Function(String?)? observe,
  bool Function(Uri)? unavailable,
  Future<void>? waitUntil,
}) async {
  final server = tls == null
      ? await HttpServer.bind(InternetAddress.loopbackIPv4, 0)
      : await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, tls);
  server.listen((request) async {
    final authorization = request.headers.value('authorization');
    observe?.call(authorization);
    await waitUntil;
    if (unavailable?.call(request.uri) == true) {
      await request.drain<void>();
      request.response.statusCode = HttpStatus.serviceUnavailable;
      await request.response.close();
      return;
    }
    if (authenticated &&
        authorization !=
            'Basic ${base64.encode(utf8.encode('synthetic:correct'))}') {
      await request.drain<void>();
      request.response.statusCode = HttpStatus.unauthorized;
      request.response.headers.set(
        'WWW-Authenticate',
        'Basic realm="synthetic"',
      );
      await request.response.close();
      return;
    }
    if (redirectTo != null) {
      await request.drain<void>();
      request.response.statusCode = HttpStatus.temporaryRedirect;
      request.response.headers.set('location', redirectTo);
      await request.response.close();
      return;
    }
    final body = await request.fold<List<int>>([], (a, b) => a..addAll(b));
    final process = await Process.start(
      backend,
      [],
      environment: {
        'GIT_PROJECT_ROOT': root.path,
        'GIT_HTTP_EXPORT_ALL': '1',
        'REQUEST_METHOD': request.method,
        'PATH_INFO': request.uri.path,
        'QUERY_STRING': request.uri.query,
        'CONTENT_TYPE': request.headers.contentType?.mimeType ?? '',
        'CONTENT_LENGTH': '${body.length}',
        'REMOTE_ADDR': '127.0.0.1',
      },
    );
    process.stdin.add(body);
    await process.stdin.close();
    final err = process.stderr.drain<void>();
    final bytes = await process.stdout.fold<List<int>>(
      [],
      (a, b) => a..addAll(b),
    );
    await process.exitCode;
    await err;
    var split = -1;
    var delimiter = 4;
    for (var i = 0; i < bytes.length - 3; i++) {
      if (bytes[i] == 13 &&
          bytes[i + 1] == 10 &&
          bytes[i + 2] == 13 &&
          bytes[i + 3] == 10) {
        split = i;
        break;
      }
    }
    if (split < 0) {
      delimiter = 2;
      for (var i = 0; i < bytes.length - 1; i++) {
        if (bytes[i] == 10 && bytes[i + 1] == 10) {
          split = i;
          break;
        }
      }
    }
    if (split < 0) {
      request.response.statusCode = 500;
      await request.response.close();
      return;
    }
    for (final line
        in latin1.decode(bytes.sublist(0, split)).split(RegExp(r'\r?\n'))) {
      final colon = line.indexOf(':');
      if (colon < 0) continue;
      final key = line.substring(0, colon);
      final value = line.substring(colon + 1).trim();
      if (key.toLowerCase() == 'status') {
        request.response.statusCode = int.parse(value.split(' ').first);
      } else {
        request.response.headers.set(key, value);
      }
    }
    request.response.add(bytes.sublist(split + delimiter));
    await request.response.close();
  });
  return server;
}
