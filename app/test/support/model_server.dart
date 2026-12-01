import 'dart:convert';
import 'dart:io';

/// Synthetic loopback TLS service. Its CA is injected per client, never installed.
class ModelServer {
  ModelServer._(this.directory, this.server, this.trusted);
  final Directory directory;
  final HttpServer server;
  final SecurityContext trusted;
  Future<void> Function(HttpRequest)? handler;
  final bodies = <Map<String, dynamic>>[];
  final paths = <String>[];
  final authorizations = <String?>[];
  String get endpoint => 'https://127.0.0.1:${server.port}/v1';
  HttpClient client() => HttpClient(context: trusted);
  static Future<ModelServer> create() async {
    final directory = await Directory.systemTemp.createTemp(
      'starmd-model-tls-',
    );
    var appRoot = Directory.current;
    while (!await File('${appRoot.path}/test/support/tls_certificate.py')
        .exists()) {
      if (appRoot.parent.path == appRoot.path) {
        throw StateError('Test TLS fixture not found');
      }
      appRoot = appRoot.parent;
    }
    final generated = await Process.run('python', [
      '${appRoot.path}/test/support/tls_certificate.py',
      directory.path,
    ]);
    if (generated.exitCode != 0) {
      throw StateError('Synthetic TLS fixture generation failed');
    }
    final tls = SecurityContext()
      ..useCertificateChain('${directory.path}/server.pem')
      ..usePrivateKey('${directory.path}/server-key.pem');
    final trusted = SecurityContext(withTrustedRoots: false)
      ..setTrustedCertificates('${directory.path}/ca.pem');
    final server = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      tls,
    );
    final fixture = ModelServer._(directory, server, trusted);
    server.listen((request) async {
      try {
        fixture.paths.add(request.uri.path);
        fixture.authorizations.add(
          request.headers.value(HttpHeaders.authorizationHeader),
        );
        fixture.bodies.add(
          jsonDecode(await utf8.decoder.bind(request).join())
              as Map<String, dynamic>,
        );
        if (fixture.handler != null) {
          await fixture.handler!(request);
        } else {
          request.response.headers.contentType = ContentType.json;
          request.response.write(
            jsonEncode({
              'choices': [
                {
                  'message': {'content': 'synthetic response'},
                  'finish_reason': 'stop',
                },
              ],
            }),
          );
        }
        await request.response.close();
      } on SocketException {
        /* Client cancellation intentionally closes sockets. */
      } on HttpException {
        /* Same cancellation boundary. */
      }
    });
    return fixture;
  }

  Future<void> close() async {
    await server.close(force: true);
    await directory.delete(recursive: true);
  }
}
