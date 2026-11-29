// XAME_TRANSLATE_V1
import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import '../core/config/constants.dart';

class TranslateApi {
  TranslateApi({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;
  String? lastError;

  Future<String?> translate(String text, String source, String target) async {
    try {
      final token = await _storage.read(key: AppConstants.keySessionToken);
      if (token == null || token.isEmpty) {
        lastError = 'no session';
        return null;
      }
      final res = await http
          .post(
            Uri.parse('${AppConstants.serverUrl}/api/translate'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer $token',
            },
            body: jsonEncode({'text': text, 'source': source, 'target': target}),
          )
          .timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) {
        lastError = 'HTTP ${res.statusCode}';
        return null;
      }
      final data = jsonDecode(res.body);
      if (data is Map && data['translatedText'] is String) {
        return data['translatedText'] as String;
      }
      return null;
    } catch (_) {
      lastError = 'network';
      return null;
    }
  }
}
