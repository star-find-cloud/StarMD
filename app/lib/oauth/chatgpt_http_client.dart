import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';

class ChatGptProxyResolutionException extends HttpException {
  const ChatGptProxyResolutionException()
    : super('System proxy resolution failed');
}

/// Send an OAuth form with a known byte length, including through HTTP proxies.
void writeChatGptForm(HttpClientRequest request, Map<String, String> form) {
  final bytes = utf8.encode(Uri(queryParameters: form).query);
  request.headers.contentType = ContentType(
    'application',
    'x-www-form-urlencoded',
  );
  request.contentLength = bytes.length;
  request.add(bytes);
}

/// Resolve the system route for a subscription request before opening its TLS connection.
Future<void> configureChatGptHttpClient(HttpClient client, Uri uri) async {
  if (Platform.isAndroid) {
    if (uri.scheme != 'https' ||
        uri.port != 443 ||
        uri.userInfo.isNotEmpty ||
        !const {'auth.openai.com', 'api.openai.com'}.contains(uri.host)) {
      throw const HttpException('Unexpected subscription endpoint');
    }
    try {
      final route = await const MethodChannel('starmd/chatgpt')
          .invokeMethod<String>('selectProxy', uri.toString())
          .timeout(const Duration(seconds: 10));
      if (route == null || route.isEmpty) {
        throw const ChatGptProxyResolutionException();
      }
      client.findProxy = (target) =>
          target == uri ? route : HttpClient.findProxyFromEnvironment(target);
    } on PlatformException {
      throw const ChatGptProxyResolutionException();
    } on TimeoutException {
      throw const ChatGptProxyResolutionException();
    }
    return;
  }
  if (!Platform.isWindows) return;
  final settings = _manualProxySettings();
  if (settings == null) return;
  final resolver = chatGptWindowsProxyResolver(
    settings.proxy,
    settings.bypass,
    Platform.environment,
  );
  if (resolver != null) client.findProxy = resolver;
}

final class _ProxyConfig extends Struct {
  @Int32()
  external int autoDetect;
  external Pointer<Utf16> autoConfigUrl;
  external Pointer<Utf16> proxy;
  external Pointer<Utf16> bypass;
}

({String proxy, String bypass})? _manualProxySettings() {
  try {
    final read = DynamicLibrary.open('winhttp.dll')
        .lookupFunction<
          Int32 Function(Pointer<_ProxyConfig>),
          int Function(Pointer<_ProxyConfig>)
        >('WinHttpGetIEProxyConfigForCurrentUser');
    final free = DynamicLibrary.open('kernel32.dll')
        .lookupFunction<
          Pointer<Void> Function(Pointer<Void>),
          Pointer<Void> Function(Pointer<Void>)
        >('GlobalFree');
    return using((arena) {
      final config = arena<_ProxyConfig>();
      if (read(config) == 0) return null;
      final c = config.ref;
      try {
        if (c.proxy == nullptr || c.autoConfigUrl != nullptr) return null;
        return (
          proxy: c.proxy.toDartString(),
          bypass: c.bypass == nullptr ? '' : c.bypass.toDartString(),
        );
      } finally {
        for (final ptr in [c.autoConfigUrl, c.proxy, c.bypass]) {
          if (ptr != nullptr) free(ptr.cast<Void>());
        }
      }
    });
  } on ArgumentError {
    return null; // Missing native API: retain the SDK's ordinary resolver.
  }
}

/// Build a resolver from WinHTTP's manual proxy and bypass strings. An
/// explicit SDK environment route takes precedence over Windows settings.
String Function(Uri)? chatGptWindowsProxyResolver(
  String proxy,
  String bypass,
  Map<String, String> environment,
) {
  final rules = proxy.trim().split(RegExp(r'[;\s]+'));
  final value = rules.length == 1 && !rules.first.contains('=')
      ? rules.first
      : rules
            .where((s) => s.toLowerCase().startsWith('https='))
            .firstOrNull
            ?.substring(6);
  if (value == null || value.isEmpty) return null;
  // Dart's PROXY route is a plain HTTP CONNECT proxy. Never reinterpret a
  // SOCKS/HTTPS endpoint, embedded credentials, or a routing directive.
  final match = RegExp(
    r'^(?:http://)?(\[[A-Fa-f0-9:]+\]|[A-Za-z0-9.-]+)(?::([0-9]{1,5}))?$',
    caseSensitive: false,
  ).firstMatch(value);
  if (match == null) return null;
  final port = int.tryParse(match[2] ?? '80');
  if (port == null || port == 0 || port > 65535) return null;
  final route = '${match[1]}:$port';
  final exclusions = bypass
      .toLowerCase()
      .split(RegExp(r'[;\s]+'))
      .where((s) => s.isNotEmpty)
      .map((s) => RegExp('^${s.split('*').map(RegExp.escape).join('.*')}\$'))
      .toList();
  final explicit = environment['https_proxy'] ?? environment['HTTPS_PROXY'];
  final noProxy = environment['no_proxy'] ?? environment['NO_PROXY'] ?? '';
  return (uri) {
    if (uri.scheme != 'https' ||
        uri.port != 443 ||
        uri.userInfo.isNotEmpty ||
        !const {'auth.openai.com', 'api.openai.com'}.contains(uri.host) ||
        (explicit != null && explicit.isNotEmpty)) {
      return HttpClient.findProxyFromEnvironment(uri, environment: environment);
    }
    if (noProxy.split(',').any((s) => s.trim() == '*') ||
        exclusions.any(
          (r) => r.hasMatch(uri.host) || r.hasMatch('${uri.host}:443'),
        )) {
      return 'DIRECT';
    }
    return HttpClient.findProxyFromEnvironment(
      uri,
      environment: {'https_proxy': route, 'no_proxy': noProxy},
    );
  };
}
