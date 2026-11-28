import 'dart:convert';
import 'package:http/http.dart' as http;
import '../config/api_config.dart';
import '../models/branch_model.dart';
import 'method_override_http.dart';
import 'session_service.dart';

class BranchApiException implements Exception {
  final String message;
  final int? statusCode;
  const BranchApiException(this.message, [this.statusCode]);
  @override
  String toString() => message;
}

class BranchListResponse {
  final List<Branch> branches;

  /// Customers with no `branch_id`, so missing from every branch's totals.
  final int unassignedCustomers;

  /// Every customer the signed-in user can see, branch or no branch.
  final int totalCustomers;

  const BranchListResponse({
    required this.branches,
    this.unassignedCustomers = 0,
    this.totalCustomers = 0,
  });
}

/// Branch offices, through `rest.php?table=branches` (BranchController).
///
/// Anyone signed in may read branches; only an admin may create, edit or
/// delete one. The server generates the branch code, stores the manager's
/// name beside their id, and refuses to delete a branch that still has
/// customers or staff attached — its message says so and is surfaced as-is.
class BranchApiService {
  BranchApiService._();
  static final BranchApiService instance = BranchApiService._();

  static String get _baseUrl => ApiConfig.normalizedBaseUrl;
  static String get _restEndpoint => '$_baseUrl/rest.php';

  static Map<String, String> get _headers {
    final token = SessionService.instance.token;
    return {
      'Content-Type': 'application/json',
      'Accept': 'application/json',
      if (token != null && token.isNotEmpty) 'Authorization': 'Bearer $token',
    };
  }

  static Uri _restUri(String table, [Map<String, String>? query]) {
    return Uri.parse(_restEndpoint).replace(
      queryParameters: {'table': table, ...?query},
    );
  }

  static Never _throwFromResponse(http.Response res, dynamic data) {
    String message = 'Request failed (${res.statusCode})';
    if (data is Map && data['error'] != null) {
      message = data['error'].toString();
    } else if (data is Map && data['message'] != null) {
      message = data['message'].toString();
    }
    throw BranchApiException(message, res.statusCode);
  }

  static dynamic _decode(http.Response res) {
    dynamic data;
    if (res.body.isNotEmpty) {
      try {
        data = jsonDecode(res.body);
      } catch (_) {
        if (res.statusCode < 200 || res.statusCode >= 300) {
          _throwFromResponse(res, null);
        }
        throw BranchApiException('Invalid server response', res.statusCode);
      }
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      _throwFromResponse(res, data);
    }
    return data;
  }

  static List<Map<String, dynamic>> _decodeList(http.Response res) {
    final data = _decode(res);
    final list = (data is Map && data['data'] is List)
        ? data['data'] as List
        : (data is List ? data : const []);
    return list.whereType<Map>().map(Map<String, dynamic>.from).toList();
  }

  static Map<String, dynamic> _decodeObject(http.Response res) {
    final data = _decode(res);
    if (data is List && data.isNotEmpty && data.first is Map) {
      return Map<String, dynamic>.from(data.first as Map);
    }
    if (data is Map && data['data'] is Map) {
      return Map<String, dynamic>.from(data['data'] as Map);
    }
    if (data is Map<String, dynamic> && data.isNotEmpty) return data;
    throw BranchApiException('Invalid server response', res.statusCode);
  }

  Future<List<Map<String, dynamic>>> _getList(String table,
      [Map<String, String>? query]) async {
    final res = await http.get(_restUri(table, query), headers: _headers);
    return _decodeList(res);
  }

  /// GET /rest.php?table=branches — the branches alone, no totals.
  ///
  /// This is what the customer and agent forms load. With [activeOnly] the
  /// server filters out inactive offices; forms that edit an existing record
  /// should instead load everything and use [Branch.selectable], so a record
  /// already sitting in an inactive branch keeps it.
  Future<List<Branch>> fetchBranches({bool activeOnly = false}) async {
    final rows = await _getList('branches', {
      'order': 'name.asc',
      if (activeOnly) 'status': 'eq.active',
    });
    return rows.map(Branch.fromJson).toList();
  }

  /// Branches with their totals, for the Branch Management screen.
  ///
  /// The backend stores no per-branch figures, so they are counted here from
  /// what each branch owns: customers and staff name their branch directly;
  /// loans and collections belong to the branch of the customer they are for.
  /// Collections are fetched for the current month only — each row carries
  /// its receipt images, so the full history would be a heavy download.
  Future<BranchListResponse> fetchAll() async {
    final now = DateTime.now();
    final monthStart = '${now.year.toString().padLeft(4, '0')}-'
        '${now.month.toString().padLeft(2, '0')}-01';

    final results = await Future.wait([
      fetchBranches(),
      _getList('customers'),
      _getList('profiles'),
      _getList('loans'),
      _getList('collections', {'collection_date': 'gte.$monthStart'}),
    ]);
    final branches = results[0] as List<Branch>;
    final customers = results[1] as List<Map<String, dynamic>>;
    final profiles = results[2] as List<Map<String, dynamic>>;
    final loans = results[3] as List<Map<String, dynamic>>;
    final collections = results[4] as List<Map<String, dynamic>>;

    String? str(dynamic v) {
      final s = v?.toString().trim();
      return (s == null || s.isEmpty) ? null : s;
    }

    double num(dynamic v) => double.tryParse('${v ?? 0}') ?? 0.0;

    final customerCount = <String, int>{};
    final staffCount = <String, int>{};
    final activeLoans = <String, int>{};
    final outstanding = <String, double>{};
    final collected = <String, double>{};

    final branchOfCustomer = <String, String>{};
    var unassigned = 0;
    for (final c in customers) {
      final branchId = str(c['branch_id']);
      if (branchId == null) {
        unassigned++;
        continue;
      }
      customerCount[branchId] = (customerCount[branchId] ?? 0) + 1;
      final id = str(c['id']);
      if (id != null) branchOfCustomer[id] = branchId;
    }

    for (final p in profiles) {
      final branchId = str(p['branch_id']);
      final role = (p['role'] ?? '').toString().toLowerCase();
      if (branchId == null || role == 'customer') continue;
      staffCount[branchId] = (staffCount[branchId] ?? 0) + 1;
    }

    final branchOfLoan = <String, String>{};
    for (final l in loans) {
      final branchId = branchOfCustomer[str(l['customer_id']) ?? ''];
      if (branchId == null) continue;
      final loanId = str(l['id']);
      if (loanId != null) branchOfLoan[loanId] = branchId;
      final status = (l['status'] ?? '').toString().toLowerCase();
      if (status != 'active' && status != 'overdue') continue;
      activeLoans[branchId] = (activeLoans[branchId] ?? 0) + 1;
      outstanding[branchId] =
          (outstanding[branchId] ?? 0) + num(l['outstanding_balance']);
    }

    for (final c in collections) {
      final branchId = branchOfCustomer[str(c['customer_id']) ?? ''] ??
          branchOfLoan[str(c['loan_id']) ?? ''];
      if (branchId == null) continue;
      collected[branchId] =
          (collected[branchId] ?? 0) + num(c['collection_amount']);
    }

    return BranchListResponse(
      branches: branches
          .map((b) => b.withMetrics(
                customerCount: customerCount[b.id] ?? 0,
                staffCount: staffCount[b.id] ?? 0,
                activeLoansCount: activeLoans[b.id] ?? 0,
                outstandingAmount: outstanding[b.id] ?? 0,
                collectedThisMonth: collected[b.id] ?? 0,
              ))
          .toList(),
      unassignedCustomers: unassigned,
      totalCustomers: customers.length,
    );
  }

  /// Staff who may run a branch. BranchController accepts any account that
  /// is not a customer; inactive accounts are left out of the picker.
  Future<List<BranchManagerOption>> fetchManagerOptions() async {
    final rows = await _getList('profiles', {'order': 'full_name.asc'});
    return rows
        .where((p) {
          final role = (p['role'] ?? '').toString().toLowerCase();
          final status = (p['status'] ?? 'active').toString().toLowerCase();
          return role.isNotEmpty && role != 'customer' && status != 'inactive';
        })
        .map(BranchManagerOption.fromJson)
        .toList();
  }

  /// POST /rest.php?table=branches — the server assigns the branch code.
  Future<Branch> create(Branch branch) async {
    final res = await http.post(
      _restUri('branches'),
      headers: _headers,
      body: jsonEncode(branch.toJson()),
    );
    return Branch.fromJson(_decodeObject(res));
  }

  /// PATCH /rest.php?table=branches&id=eq.{id}
  Future<Branch> update(String id, Branch branch) async {
    final res = await postWithMethodOverride(
      _restUri('branches', {'id': 'eq.$id'}),
      method: 'PATCH',
      headers: _headers,
      body: jsonEncode(branch.toJson()),
    );
    return Branch.fromJson(_decodeObject(res));
  }

  /// DELETE /rest.php?table=branches&id=eq.{id} — a soft delete, refused
  /// with a 409 while customers or staff are still attached.
  Future<void> delete(String id) async {
    final res = await postWithMethodOverride(
      _restUri('branches', {'id': 'eq.$id'}),
      method: 'DELETE',
      headers: _headers,
    );
    _decode(res);
  }
}
