// models/license_status.dart

/// Effective state from license.php — `status` already accounts for an
/// expiry date in the past, so the app never has to work that out itself.
enum LicenseState { trial, active, expired, suspended }

class LicenseStatus {
  final String plan; // 'trial' | 'active' | 'suspended'
  final LicenseState state;
  final bool locked;
  final int? daysLeft; // null = no end date
  final DateTime? startsAt;
  final DateTime? expiresAt;

  /// The catalogue plan the company is on, when one was assigned.
  final String? planName;
  final String? planDescription;

  /// True for the Super Admin, whom the server never locks out.
  final bool exempt;

  const LicenseStatus({
    required this.plan,
    required this.state,
    required this.locked,
    this.daysLeft,
    this.startsAt,
    this.expiresAt,
    this.planName,
    this.planDescription,
    this.exempt = false,
  });

  factory LicenseStatus.fromJson(Map<String, dynamic> json) {
    return LicenseStatus(
      plan: (json['plan'] ?? 'trial').toString(),
      state: _stateFrom(json['status']?.toString()),
      locked: json['locked'] == true,
      daysLeft: (json['days_left'] as num?)?.toInt(),
      startsAt: _date(json['starts_at']),
      expiresAt: _date(json['expires_at']),
      planName: _text(json['plan_name']),
      planDescription: _text(json['plan_description']),
      exempt: json['exempt'] == true,
    );
  }

  /// Whether the app should keep this user out of everything but the
  /// subscription pages — the same rule the server applies with a 402.
  bool get blocksApp => locked && !exempt;

  static String? _text(dynamic raw) {
    final s = raw?.toString().trim();
    return s == null || s.isEmpty ? null : s;
  }

  // MySQL DATETIME "2026-11-05 10:00:00" in server time.
  static DateTime? _date(dynamic raw) {
    final s = raw?.toString();
    if (s == null || s.isEmpty) return null;
    return DateTime.tryParse(s.replaceFirst(' ', 'T'));
  }

  /// Share of the current period already used, 0–1. Null when the period
  /// has no start or end date.
  double? get periodUsed {
    if (startsAt == null || expiresAt == null) return null;
    final total = expiresAt!.difference(startsAt!).inSeconds;
    if (total <= 0) return null;
    final used = DateTime.now().difference(startsAt!).inSeconds;
    return (used / total).clamp(0.0, 1.0);
  }

  static LicenseState _stateFrom(String? v) {
    switch (v?.toLowerCase()) {
      case 'active':
        return LicenseState.active;
      case 'expired':
        return LicenseState.expired;
      case 'suspended':
        return LicenseState.suspended;
      default:
        return LicenseState.trial;
    }
  }
}
