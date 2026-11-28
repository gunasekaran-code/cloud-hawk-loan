import 'dart:convert';
import 'package:http/http.dart' as http;
import '../config/api_config.dart';
import 'session_service.dart';

/// The company's own "where customers pay" details (gateway.php).
/// Keys match backend PaymentDetails::KEYS; every value is a string and an
/// empty string means "not set".
class GatewayApiService {
  static String get _endpoint => '${ApiConfig.normalizedBaseUrl}/gateway.php';

  static Map<String, String> get _headers {
    final token = SessionService.instance.token;
    return {
      'Content-Type': 'application/json',
      'Accept': 'application/json',
      if (token != null) 'Authorization': 'Bearer $token',
    };
  }

  static Uri get _settingsUri =>
      Uri.parse(_endpoint).replace(queryParameters: {'action': 'settings'});

  static Future<Map<String, String>> fetchSettings() async {
    final response = await http.get(_settingsUri, headers: _headers);
    if (response.statusCode >= 200 && response.statusCode < 300) {
      return _asStrings(jsonDecode(response.body));
    }
    throw Exception(_errorMessage(response, 'Failed to load payment details'));
  }

  /// Admin only. Returns the saved settings as the server stored them
  /// (IFSC upper-cased, account number without spaces, etc.).
  static Future<Map<String, String>> saveSettings(
      Map<String, String> settings) async {
    final response = await http.post(
      _settingsUri,
      headers: _headers,
      body: jsonEncode(settings),
    );
    if (response.statusCode >= 200 && response.statusCode < 300) {
      return _asStrings(jsonDecode(response.body));
    }
    throw Exception(_errorMessage(response, 'Failed to save payment details'));
  }

  static Map<String, String> _asStrings(dynamic decoded) {
    if (decoded is! Map) return {};
    return decoded.map((k, v) => MapEntry(k.toString(), v?.toString() ?? ''));
  }

  static String _errorMessage(http.Response response, String fallback) {
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map && decoded['error'] != null) {
        return decoded['error'].toString();
      }
    } catch (_) {}
    return '$fallback (${response.statusCode})';
  }
}
