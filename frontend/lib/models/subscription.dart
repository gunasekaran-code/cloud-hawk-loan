// models/subscription.dart

import 'license_status.dart';

/// A plan from the Super Admin's catalogue (finvexa_master.plans).
class SubscriptionPlan {
  final int id;
  final String name;
  final double price;
  final int durationDays; // 0 = no end date
  final String description;

  const SubscriptionPlan({
    required this.id,
    required this.name,
    required this.price,
    required this.durationDays,
    required this.description,
  });

  factory SubscriptionPlan.fromJson(Map<String, dynamic> json) {
    return SubscriptionPlan(
      id: (json['id'] as num?)?.toInt() ?? 0,
      name: (json['name'] ?? '').toString(),
      price: double.tryParse(json['price']?.toString() ?? '') ?? 0,
      durationDays: (json['duration_days'] as num?)?.toInt() ?? 0,
      description: (json['description'] ?? '').toString(),
    );
  }

  String get durationLabel {
    final d = durationDays;
    if (d <= 0) return 'No end date';
    if (d % 365 == 0) return d == 365 ? '1 year' : '${d ~/ 365} years';
    if (d % 30 == 0) return d == 30 ? '1 month' : '${d ~/ 30} months';
    return d == 1 ? '1 day' : '$d days';
  }
}

/// One payment this company submitted for a plan.
class PlanPayment {
  final int id;
  final String planName;
  final double amount;
  final String method; // 'upi' | 'bank'
  final String reference;
  final String status; // 'pending' | 'approved' | 'rejected'
  final String? rejectReason;
  final DateTime? createdAt;

  const PlanPayment({
    required this.id,
    required this.planName,
    required this.amount,
    required this.method,
    required this.reference,
    required this.status,
    this.rejectReason,
    this.createdAt,
  });

  factory PlanPayment.fromJson(Map<String, dynamic> json) {
    final created = json['created_at']?.toString();
    return PlanPayment(
      id: (json['id'] as num?)?.toInt() ?? 0,
      planName: (json['plan_name'] ?? '').toString(),
      amount: double.tryParse(json['amount']?.toString() ?? '') ?? 0,
      method: (json['method'] ?? 'upi').toString(),
      reference: (json['reference'] ?? '').toString(),
      status: (json['status'] ?? 'pending').toString(),
      rejectReason: json['reject_reason']?.toString(),
      createdAt: created == null
          ? null
          : DateTime.tryParse(created.replaceFirst(' ', 'T')),
    );
  }

  bool get isPending => status == 'pending';
}

/// billing.php?action=overview — everything the Subscription screen draws.
class SubscriptionOverview {
  final LicenseStatus license;
  final List<SubscriptionPlan> plans;

  /// CloudHawk's "where to pay" details (PaymentDetails keys).
  final Map<String, String> payTo;
  final List<PlanPayment> payments;
  final String? company;

  const SubscriptionOverview({
    required this.license,
    required this.plans,
    required this.payTo,
    required this.payments,
    this.company,
  });

  factory SubscriptionOverview.fromJson(Map<String, dynamic> json) {
    final payTo = json['pay_to'];
    return SubscriptionOverview(
      license: LicenseStatus.fromJson(
          (json['license'] as Map?)?.cast<String, dynamic>() ?? const {}),
      plans: ((json['plans'] as List?) ?? const [])
          .map((p) => SubscriptionPlan.fromJson((p as Map).cast<String, dynamic>()))
          .toList(),
      payTo: payTo is Map
          ? payTo.map((k, v) => MapEntry(k.toString(), v?.toString().trim() ?? ''))
          : const {},
      payments: ((json['payments'] as List?) ?? const [])
          .map((p) => PlanPayment.fromJson((p as Map).cast<String, dynamic>()))
          .toList(),
      company: json['company']?.toString(),
    );
  }

  bool get hasPendingPayment => payments.any((p) => p.isPending);
}
