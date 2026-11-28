import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../config/api_config.dart';
import '../models/license_status.dart';
import 'api_client.dart';
import 'session_service.dart';

/// Reads the signed-in company's trial / plan state from license.php.
/// That endpoint keeps answering even when the company is locked, so the
/// dashboard can still say why.
///
/// [current] is the app-wide copy the shell gates every page on. It is
/// refreshed by [fetchStatus] and also set by [reportLocked] whenever any
/// other endpoint answers with the server's 402 "license locked" response.
class LicenseService {
  LicenseService._() {
    SessionService.instance.userListenable.addListener(() {
      if (SessionService.instance.currentUser == null) current.value = null;
    });
  }
  static final LicenseService instance = LicenseService._();

  static String get _endpoint => '${ApiConfig.normalizedBaseUrl}/license.php';

  /// Null until the first successful fetch, and again after sign-out.
  final ValueNotifier<LicenseStatus?> current = ValueNotifier(null);

  Future<LicenseStatus?>? _inFlight;

  /// Fetches the status once per session; later calls are no-ops.
  void ensureLoaded() {
    if (current.value == null && _inFlight == null) fetchStatus();
  }

  /// Returns null when not signed in or the server can't be reached — the
  /// banner simply stays hidden rather than showing a wrong status.
  Future<LicenseStatus?> fetchStatus() {
    return _inFlight ??= _fetch().whenComplete(() => _inFlight = null);
  }

  Future<LicenseStatus?> _fetch() async {
    final token = ApiClient.instance.authToken;
    if (token == null || token.isEmpty) return null;
    try {
      final res = await http.get(
        Uri.parse(_endpoint),
        headers: {
          'Accept': 'application/json',
          'Authorization': 'Bearer $token',
        },
      ).timeout(const Duration(seconds: 15));
      if (res.statusCode < 200 || res.statusCode >= 300) return null;
      final status =
          LicenseStatus.fromJson(jsonDecode(res.body) as Map<String, dynamic>);
      if (SessionService.instance.currentUser != null) current.value = status;
      return status;
    } catch (_) {
      return null;
    }
  }

  /// The `license` object from a 402 response. It carries no plan name, so
  /// the one already known is kept.
  void reportLocked(Map<String, dynamic> license) {
    if (SessionService.instance.currentUser == null) return;
    final prev = current.value;
    current.value = LicenseStatus.fromJson({
      'plan_name': prev?.planName,
      'plan_description': prev?.planDescription,
      ...license,
    });
  }
}
