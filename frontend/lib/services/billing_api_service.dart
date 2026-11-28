import 'dart:convert';
import 'package:http/http.dart' as http;
import '../config/api_config.dart';
import '../models/subscription.dart';
import 'session_service.dart';

/// The company's NambikkaiFin plan and plan payments (billing.php).
/// Works while the company is locked, so an expired admin can still pay.
class BillingApiService {
  static String get _endpoint => '${ApiConfig.normalizedBaseUrl}/billing.php';

  static Map<String, String> get _headers {
    final token = SessionService.instance.token;
    return {
      'Content-Type': 'application/json',
      'Accept': 'application/json',
      if (token != null) 'Authorization': 'Bearer $token',
    };
  }

  static Uri _uri(String action) =>
      Uri.parse(_endpoint).replace(queryParameters: {'action': action});

  static Future<SubscriptionOverview> fetchOverview() async {
    final response = await http.get(_uri('overview'), headers: _headers);
    if (response.statusCode >= 200 && response.statusCode < 300) {
      return SubscriptionOverview.fromJson(
          jsonDecode(response.body) as Map<String, dynamic>);
    }
    throw Exception(_errorMessage(response, 'Failed to load subscription'));
  }

  /// Sends a plan payment for the Super Admin to approve.
  /// [proof] is an optional `data:image/...;base64,` screenshot.
  static Future<PlanPayment> submitPayment({
    required int planId,
    required String method,
    required String reference,
    String? proof,
    String? note,
  }) async {
    final response = await http.post(
      _uri('submit'),
      headers: _headers,
      body: jsonEncode({
        'plan_id': planId,
        'method': method,
        'reference': reference,
        if (proof != null && proof.isNotEmpty) 'proof': proof,
        if (note != null && note.isNotEmpty) 'note': note,
      }),
    );
    if (response.statusCode >= 200 && response.statusCode < 300) {
      return PlanPayment.fromJson(
          jsonDecode(response.body) as Map<String, dynamic>);
    }
    throw Exception(_errorMessage(response, 'Failed to submit payment'));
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
