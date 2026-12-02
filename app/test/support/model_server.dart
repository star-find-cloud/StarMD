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
        if (request.method != 'GET') {
          fixture.bodies.add(
            jsonDecode(await utf8.decoder.bind(request).join())
                as Map<String, dynamic>,
          );
        }
        if (fixture.handler != null) {
          await fixture.handler!(request);
        } else {
          startModelSse(request.response);
          writeChatDelta(request.response, 'synthetic response');
          finishChatSse(request.response);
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

void startModelSse(HttpResponse response) {
  response.headers.contentType = ContentType(
    'text',
    'event-stream',
    charset: 'utf-8',
  );
  response.bufferOutput = false;
}

void writeChatDelta(HttpResponse response, String text) => response.write(
  'data: ${jsonEncode({
    'choices': [
      {
        'delta': {'content': text},
        'finish_reason': null,
      },
    ],
  })}\n\n',
);

void writeChatToolFragment(
  HttpResponse response,
  Map<String, Object> fragment,
) => response.write(
  'data: ${jsonEncode({
    'choices': [
      {
        'delta': {
          'tool_calls': [fragment],
        },
        'finish_reason': null,
      },
    ],
  })}\n\n',
);

void writeChatTool(
  HttpResponse response,
  int index,
  String name,
  Map<String, Object> args,
) {
  final arguments = jsonEncode(args);
  final split = arguments.length ~/ 2;
  writeChatToolFragment(response, {
    'index': index,
    'id': 'call-$name-$index',
    'type': 'function',
    'function': {'name': name, 'arguments': arguments.substring(0, split)},
  });
  writeChatToolFragment(response, {
    'index': index,
    'function': {'arguments': arguments.substring(split)},
  });
}

void finishChatSse(
  HttpResponse response, {
  bool tools = false,
}) => response.write(
  'data: {"choices":[{"delta":{},"finish_reason":"${tools ? 'tool_calls' : 'stop'}"}]}\n\ndata: [DONE]\n\n',
);
