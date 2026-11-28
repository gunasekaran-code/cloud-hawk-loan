class Branch {
  final String id;
  final String branchCode; // e.g. "BR-0003"
  final String name;
  final String? city;
  final String? address;
  final String? pinCode;
  final String? phone;
  final String? email;
  final String? managerId;
  final String? managerName;
  final String? openedOn;
  final String status; // 'active' or 'inactive'
  final String? notes;

  // Aggregated metrics. The `branches` table carries none of these — they are
  // worked out by BranchApiService.fetchAll() from the customers, staff,
  // loans and collections that point at this branch.
  final int customerCount;
  final int staffCount;
  final int activeLoansCount;
  final double outstandingAmount;
  final double collectedThisMonth;

  const Branch({
    required this.id,
    required this.branchCode,
    required this.name,
    this.city,
    this.address,
    this.pinCode,
    this.phone,
    this.email,
    this.managerId,
    this.managerName,
    this.openedOn,
    this.status = 'active',
    this.notes,
    this.customerCount = 0,
    this.staffCount = 0,
    this.activeLoansCount = 0,
    this.outstandingAmount = 0.0,
    this.collectedThisMonth = 0.0,
  });

  bool get isActive => status.toLowerCase() == 'active';

  /// "Tiruvannamalai Main (BR-0003)" — how a branch reads in a dropdown.
  String get label => branchCode.isEmpty ? name : '$name ($branchCode)';

  factory Branch.fromJson(Map<String, dynamic> json) {
    String? nonEmpty(dynamic v) {
      final s = v?.toString().trim();
      return (s == null || s.isEmpty) ? null : s;
    }

    return Branch(
      id: (json['id'] ?? '').toString(),
      branchCode: (json['branch_code'] ?? json['code'] ?? '').toString(),
      name: (json['name'] ?? json['branch_name'] ?? '').toString(),
      city: nonEmpty(json['city']),
      address: nonEmpty(json['address']),
      pinCode: nonEmpty(json['pincode'] ?? json['pin_code']),
      phone: nonEmpty(json['phone']),
      email: nonEmpty(json['email']),
      managerId: nonEmpty(json['manager_id']),
      managerName: nonEmpty(json['manager_name']),
      openedOn: nonEmpty(json['opened_on']),
      status: (json['status'] ?? 'active').toString(),
      notes: nonEmpty(json['notes']),
      customerCount: int.tryParse('${json['customer_count'] ?? 0}') ?? 0,
      staffCount: int.tryParse('${json['staff_count'] ?? 0}') ?? 0,
      activeLoansCount: int.tryParse('${json['active_loans_count'] ?? 0}') ?? 0,
      outstandingAmount:
          double.tryParse('${json['outstanding_amount'] ?? 0}') ?? 0.0,
      collectedThisMonth:
          double.tryParse('${json['collected_this_month'] ?? 0}') ?? 0.0,
    );
  }

  /// The body BranchController accepts. `branch_code`, `manager_name`, `id`
  /// and `created_at` are the server's to fill in, so they are not sent.
  Map<String, dynamic> toJson() {
    return {
      'name': name,
      'city': city,
      'address': address,
      'pincode': pinCode,
      'phone': phone,
      'email': email,
      'manager_id': managerId,
      'opened_on': openedOn,
      'status': isActive ? 'active' : 'inactive',
      'notes': notes,
    };
  }

  Branch withMetrics({
    int customerCount = 0,
    int staffCount = 0,
    int activeLoansCount = 0,
    double outstandingAmount = 0.0,
    double collectedThisMonth = 0.0,
  }) {
    return Branch(
      id: id,
      branchCode: branchCode,
      name: name,
      city: city,
      address: address,
      pinCode: pinCode,
      phone: phone,
      email: email,
      managerId: managerId,
      managerName: managerName,
      openedOn: openedOn,
      status: status,
      notes: notes,
      customerCount: customerCount,
      staffCount: staffCount,
      activeLoansCount: activeLoansCount,
      outstandingAmount: outstandingAmount,
      collectedThisMonth: collectedThisMonth,
    );
  }

  /// The branches a form should offer: active ones only, since an inactive
  /// office stays on its records but takes no new customers or staff.
  ///
  /// [keepId] is the branch the record already belongs to. It is kept even
  /// when inactive, so opening and saving an edit form does not silently
  /// move the record out of its branch.
  static List<Branch> selectable(List<Branch> all, {String? keepId}) {
    return all
        .where((b) => b.isActive || (keepId != null && b.id == keepId))
        .toList();
  }

  /// The branch with [id] from [all], or null when unset or unknown.
  static Branch? find(List<Branch> all, String? id) {
    if (id == null || id.isEmpty) return null;
    for (final b in all) {
      if (b.id == id) return b;
    }
    return null;
  }
}

class BranchManagerOption {
  final String id;
  final String name;
  final String roleLabel; // e.g., "Admin" or "Agent"

  const BranchManagerOption({
    required this.id,
    required this.name,
    required this.roleLabel,
  });

  String get displayLabel => '$name — $roleLabel';

  factory BranchManagerOption.fromJson(Map<String, dynamic> json) {
    final role = (json['role_label'] ?? json['role'] ?? 'Staff').toString();
    return BranchManagerOption(
      id: (json['id'] ?? '').toString(),
      name: (json['full_name'] ?? json['name'] ?? '').toString(),
      roleLabel:
          role.isEmpty ? 'Staff' : role[0].toUpperCase() + role.substring(1),
    );
  }
}
