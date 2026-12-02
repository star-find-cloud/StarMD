import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart' show MethodChannel;

import '../core/errors/app_error.dart';

/// Verify RS256 using the Windows CNG RSA provider. Only public key material
/// and the digest cross the native boundary.
bool verifyWindowsRs256({
  required Uint8List modulus,
  required Uint8List exponent,
  required Uint8List signature,
  required List<int> signedBytes,
}) {
  if (modulus.length < 256 ||
      modulus.length > 1024 ||
      modulus.first < 128 ||
      signature.length != modulus.length ||
      exponent.isEmpty ||
      exponent.length > 4) {
    return false;
  }
  final library = DynamicLibrary.open('bcrypt.dll');
  final open = library
      .lookupFunction<
        Int32 Function(
          Pointer<Pointer<Void>>,
          Pointer<Utf16>,
          Pointer<Utf16>,
          Uint32,
        ),
        int Function(
          Pointer<Pointer<Void>>,
          Pointer<Utf16>,
          Pointer<Utf16>,
          int,
        )
      >('BCryptOpenAlgorithmProvider');
  final close = library
      .lookupFunction<
        Int32 Function(Pointer<Void>, Uint32),
        int Function(Pointer<Void>, int)
      >('BCryptCloseAlgorithmProvider');
  final import = library
      .lookupFunction<
        Int32 Function(
          Pointer<Void>,
          Pointer<Void>,
          Pointer<Utf16>,
          Pointer<Pointer<Void>>,
          Pointer<Uint8>,
          Uint32,
          Uint32,
        ),
        int Function(
          Pointer<Void>,
          Pointer<Void>,
          Pointer<Utf16>,
          Pointer<Pointer<Void>>,
          Pointer<Uint8>,
          int,
          int,
        )
      >('BCryptImportKeyPair');
  final destroy = library
      .lookupFunction<
        Int32 Function(Pointer<Void>),
        int Function(Pointer<Void>)
      >('BCryptDestroyKey');
  final verify = library
      .lookupFunction<
        Int32 Function(
          Pointer<Void>,
          Pointer<Void>,
          Pointer<Uint8>,
          Uint32,
          Pointer<Uint8>,
          Uint32,
          Uint32,
        ),
        int Function(
          Pointer<Void>,
          Pointer<Void>,
          Pointer<Uint8>,
          int,
          Pointer<Uint8>,
          int,
          int,
        )
      >('BCryptVerifySignature');
  return using((arena) {
    final algorithm = arena<Pointer<Void>>();
    if (open(algorithm, 'RSA'.toNativeUtf16(allocator: arena), nullptr, 0) !=
        0) {
      throw const AppError(AppErrorCode.modelAuthenticationFailed);
    }
    try {
      // BCRYPT_RSAPUBLIC_BLOB, followed by big-endian exponent and modulus.
      final header = ByteData(24)
        ..setUint32(0, 0x31415352, Endian.little)
        ..setUint32(4, modulus.length * 8, Endian.little)
        ..setUint32(8, exponent.length, Endian.little)
        ..setUint32(12, modulus.length, Endian.little);
      final bytes = [...header.buffer.asUint8List(), ...exponent, ...modulus];
      final blob = arena<Uint8>(bytes.length)
        ..asTypedList(bytes.length).setAll(0, bytes);
      final key = arena<Pointer<Void>>();
      if (import(
            algorithm.value,
            nullptr,
            'RSAPUBLICBLOB'.toNativeUtf16(allocator: arena),
            key,
            blob,
            bytes.length,
            0,
          ) !=
          0) {
        return false;
      }
      try {
        final digestBytes = sha256.convert(signedBytes).bytes;
        final digest = arena<Uint8>(digestBytes.length)
          ..asTypedList(digestBytes.length).setAll(0, digestBytes);
        final sig = arena<Uint8>(signature.length)
          ..asTypedList(signature.length).setAll(0, signature);
        // BCRYPT_PKCS1_PADDING_INFO contains only the hash algorithm pointer.
        final padding = arena<Pointer<Utf16>>()
          ..value = 'SHA256'.toNativeUtf16(allocator: arena);
        return verify(
              key.value,
              padding.cast(),
              digest,
              digestBytes.length,
              sig,
              signature.length,
              2,
            ) ==
            0;
      } finally {
        destroy(key.value);
      }
    } finally {
      close(algorithm.value, 0);
    }
  });
}

Future<String> validateChatGptIdentity(
  String token,
  List<dynamic> keys,
  String clientId,
  String nonce,
  DateTime now,
) async {
  const invalid = AppError(AppErrorCode.modelAuthenticationFailed);
  final parts = token.split('.');
  if (parts.length != 3 || token.length > 64 * 1024) throw invalid;
  Uint8List decode(String value) =>
      base64Url.decode(base64Url.normalize(value));
  final header = jsonDecode(utf8.decode(decode(parts[0]))) as Map;
  if (header['alg'] != 'RS256' ||
      header['kid'] is! String ||
      (header['kid'] as String).isEmpty ||
      header.containsKey('crit')) {
    throw invalid;
  }
  final matches = keys
      .whereType<Map>()
      .where((k) => k['kid'] == header['kid'])
      .toList();
  if (matches.length != 1) throw invalid;
  final key = matches.single;
  if (key['kty'] != 'RSA' ||
      (key['use'] != null && key['use'] != 'sig') ||
      (key['alg'] != null && key['alg'] != 'RS256')) {
    throw invalid;
  }
  final modulus = decode(key['n'] as String);
  final exponent = decode(key['e'] as String);
  final signature = decode(parts.last);
  final signedBytes = ascii.encode('${parts[0]}.${parts[1]}');
  final verified = Platform.isAndroid
      ? await const MethodChannel('starmd/chatgpt')
            .invokeMethod<bool>('verifyRs256', {
              'modulus': modulus,
              'exponent': exponent,
              'signature': signature,
              'signedBytes': signedBytes,
            })
      : verifyWindowsRs256(
          modulus: modulus,
          exponent: exponent,
          signature: signature,
          signedBytes: signedBytes,
        );
  if (verified != true) throw invalid;
  final claims = jsonDecode(utf8.decode(decode(parts[1]))) as Map;
  final aud = claims['aud'];
  final azp = claims['azp'];
  final seconds = now.millisecondsSinceEpoch ~/ 1000;
  if (claims['iss'] != 'https://auth.openai.com' ||
      claims['nonce'] != nonce ||
      !(aud == clientId ||
          (aud is List &&
              aud.contains(clientId) &&
              (aud.length == 1 || azp == clientId))) ||
      (azp != null && azp != clientId) ||
      claims['sub'] is! String ||
      (claims['sub'] as String).trim().isEmpty ||
      claims['exp'] is! int ||
      (claims['exp'] as int) <= seconds ||
      claims['iat'] is! int ||
      (claims['iat'] as int) > seconds + 5 ||
      (claims.containsKey('nbf') &&
          (claims['nbf'] is! int || (claims['nbf'] as int) > seconds + 5))) {
    throw invalid;
  }
  return claims['sub'] as String;
}
