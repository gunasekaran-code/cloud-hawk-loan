import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../models/branch_model.dart';
import '../../models/user_role.dart';
import '../../routes/app_routes.dart';
import '../../services/branch_api_service.dart';
import '../../services/session_service.dart';
import '../../theme/app_theme.dart';
import '../../theme/confirm_dialog.dart';
import '../../theme/glass_toast.dart';
import '../../widgets/app_shell.dart';
import '../../widgets/page_header.dart';
import '../../widgets/responsive_stat_grid.dart';
import '../../widgets/app_loader.dart';

class BranchesScreen extends StatefulWidget {
  const BranchesScreen({super.key});

  @override
  State<BranchesScreen> createState() => _BranchesScreenState();
}

class _BranchesScreenState extends State<BranchesScreen> {
  final _api = BranchApiService.instance;

  bool _loading = true;
  String? _error;

  List<Branch> _branches = [];
  List<BranchManagerOption> _managers = [];
  int _unassignedCustomers = 0;
  int _allCustomers = 0;

  /// BranchController lets anyone read branches but only an admin write them.
  bool get _canManage {
    final role = SessionService.instance.currentUser?.role;
    return role == UserRole.admin || role == UserRole.owner;
  }

  // --- Computed Stats ---
  int get _totalBranches => _branches.length;
  int get _activeBranches => _branches.where((b) => b.isActive).length;
  int get _totalCustomers => _allCustomers;
  double get _totalOutstanding =>
      _branches.fold(0.0, (sum, b) => sum + b.outstandingAmount);
  double get _totalCollectedThisMonth =>
      _branches.fold(0.0, (sum, b) => sum + b.collectedThisMonth);

  @override
  void initState() {
    super.initState();
    _loadData();
    _loadManagers();
  }

  Future<void> _loadData() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await _api.fetchAll();
      if (!mounted) return;
      setState(() {
        _branches = res.branches;
        _unassignedCustomers = res.unassignedCustomers;
        _allCustomers = res.totalCustomers;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
      ToastService.show(
        title: 'Failed to Load Branches',
        message: _error!,
        type: ToastType.error,
      );
    }
  }

  Future<void> _loadManagers() async {
    try {
      final managers = await _api.fetchManagerOptions();
      if (!mounted) return;
      setState(() => _managers = managers);
    } catch (_) {
      // The form still opens without the list; it just offers "No manager".
    }
  }

  String _formatCurrency(double amount) {
    if (amount == 0) return '₹0';
    final intVal = amount.round();
    final str = intVal.toString();
    if (str.length <= 3) return '₹$str';
    final lastThree = str.substring(str.length - 3);
    final otherNumbers = str.substring(0, str.length - 3);
    final reg = RegExp(r'(\d+?)(?=(\d\d)+$)', multiLine: true);
    final formattedOther =
        otherNumbers.replaceAllMapped(reg, (Match m) => '${m[1]},');
    return '₹$formattedOther,$lastThree';
  }

  Future<void> _deleteBranch(Branch b) async {
    final confirmed = await AppConfirmDialog.show(
      context: context,
      title: 'Delete Branch',
      message:
          'Are you sure you want to delete ${b.name}? This action cannot be undone.',
      confirmLabel: 'Delete',
      confirmButtonColor: AppColors.kDanger,
    );
    if (confirmed != true || !mounted) return;

    try {
      await _api.delete(b.id);
      if (!mounted) return;
      await _loadData();
      if (!mounted) return;
      ToastService.show(
        title: 'Branch Deleted',
        message: '${b.name} has been removed.',
        type: ToastType.success,
      );
    } catch (e) {
      if (!mounted) return;
      ToastService.show(
        title: 'Delete Failed',
        message: e.toString(),
        type: ToastType.error,
      );
    }
  }

  void _showBranchFormModal({Branch? existingBranch}) {
    if (!_canManage) return;
    if (_managers.isEmpty) _loadManagers();
    final isEditing = existingBranch != null;
    final isNarrow = MediaQuery.of(context).size.width < 650;

    if (isNarrow) {
      // On mobile/narrow screens, push inside AppShell just like CustomersScreen
      Navigator.of(context).push(
        MaterialPageRoute(
          builder: (pageContext) => AppShell(
            currentRoute: AppRoutes.branches,
            title: isEditing ? 'Edit Branch' : 'Add Branch',
            showBackButton: true,
            body: Container(
              color: AppColors.kGlass,
              child: SingleChildScrollView(
                child: _BranchForm(
                  initialData: existingBranch,
                  managers: _managers,
                  onSave: (updated) =>
                      _handleSaveBranch(pageContext, updated, isEditing),
                ),
              ),
            ),
          ),
        ),
      );
    } else {
      // On desktop/tablet screens, show as a clean centered modal dialog
      showDialog(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => Dialog(
          backgroundColor: AppColors.kSurface,
          surfaceTintColor: Colors.transparent,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          insetPadding:
              const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: SingleChildScrollView(
              child: _BranchForm(
                initialData: existingBranch,
                managers: _managers,
                isModal: true,
                onSave: (updated) =>
                    _handleSaveBranch(dialogContext, updated, isEditing),
              ),
            ),
          ),
        ),
      );
    }
  }

  Future<void> _handleSaveBranch(
      BuildContext modalContext, Branch updated, bool isEditing) async {
    try {
      final Branch saved;
      if (isEditing) {
        saved = await _api.update(updated.id, updated);
      } else {
        saved = await _api.create(updated);
      }
      if (modalContext.mounted) Navigator.pop(modalContext);
      ToastService.show(
        title: isEditing ? 'Branch Updated' : 'Branch Added',
        message: isEditing
            ? "${saved.name}'s details have been updated."
            : '${saved.name} (${saved.branchCode}) has been added.',
        type: ToastType.success,
      );
      if (mounted) await _loadData();
    } catch (e) {
      ToastService.show(
        title: 'Save Failed',
        message: e.toString(),
        type: ToastType.error,
      );
    }
  }

  Widget _buildStatsRow() {
    return ResponsiveStatGrid(
      children: [
        _BranchStatCard(
          label: 'BRANCHES',
          value: '$_totalBranches',
          sublabel: '$_activeBranches active',
          icon: Icons.apartment_rounded,
          iconColor: AppColors.kGold,
          iconBg: AppColors.gold50,
          iconBorder: AppColors.gold200,
        ),
        _BranchStatCard(
          label: 'CUSTOMERS',
          value: '$_totalCustomers',
          sublabel: '$_unassignedCustomers unassigned',
          icon: Icons.groups_outlined,
          iconColor: AppColors.kGold,
          iconBg: AppColors.gold100.withValues(alpha: 0.6),
          iconBorder: AppColors.gold300,
        ),
        _BranchStatCard(
          label: 'OUTSTANDING',
          value: _formatCurrency(_totalOutstanding),
          sublabel: 'across all branches',
          icon: Icons.account_balance_outlined,
          iconColor: AppColors.kGold,
          iconBg: AppColors.gold50,
          iconBorder: AppColors.gold200,
        ),
        _BranchStatCard(
          label: 'COLLECTED',
          value: _formatCurrency(_totalCollectedThisMonth),
          sublabel: 'this month',
          icon: Icons.account_balance_wallet_outlined,
          iconColor: AppColors.kSuccess,
          iconBg: const Color(0xFFECFDF5),
          iconBorder: const Color(0xFFA7F3D0),
        ),
      ],
    );
  }

  Widget _buildUnassignedWarning() {
    if (_unassignedCustomers <= 0) return const SizedBox.shrink();

    return Container(
      margin: const EdgeInsets.only(bottom: 24),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: AppColors.gold50,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AppColors.gold200),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 1),
            child: Icon(
              Icons.error_outline_rounded,
              size: 20,
              color: AppColors.kGoldDark,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: RichText(
              text: TextSpan(
                style: const TextStyle(
                  fontSize: 13,
                  color: AppColors.kGoldDark,
                  height: 1.4,
                ),
                children: [
                  TextSpan(
                    text: '$_unassignedCustomers customers ',
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  const TextSpan(
                    text:
                        'are not attached to any branch, so their loans are missing from the per-branch totals. Set a branch on the customer record to include them.',
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 56, horizontal: 20),
      decoration: BoxDecoration(
        color: AppColors.kGlass,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.kGlassBorder),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: AppColors.ink100,
              borderRadius: BorderRadius.circular(16),
            ),
            child: const Icon(
              Icons.apartment_rounded,
              size: 28,
              color: AppColors.kTextMuted,
            ),
          ),
          const SizedBox(height: 16),
          const Text(
            'No branches yet',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w700,
              color: AppColors.kTextDark,
            ),
          ),
          const SizedBox(height: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: const Text(
              'Add your first office to start attributing customers, loans and collections to a branch.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                color: AppColors.kTextMuted,
                height: 1.4,
              ),
            ),
          ),
          if (_canManage) ...[
            const SizedBox(height: 20),
            ElevatedButton.icon(
              onPressed: () => _showBranchFormModal(),
              icon: const Icon(Icons.add, size: 18),
              label: const Text(
                'Add Branch',
                style: TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final screenWidth = MediaQuery.of(context).size.width;
    final isMobile = screenWidth < 600;

    return AppShell(
      currentRoute: AppRoutes.branches,
      title: 'Branch Management',
      body: Container(
        color: Colors.transparent,
        child: RefreshIndicator(
          onRefresh: _loadData,
          child: ListView(
            padding: EdgeInsets.all(isMobile ? 16 : 20),
            children: [
              // --- Title & Subtitle ---
              const PageHeader(
                title: 'Branch Management',
                subtitle: 'Offices, who runs them, and what each one carries',
              ),
              const SizedBox(height: 16),

              // --- Action Buttons Under the Words ---
              Wrap(
                spacing: 10,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (_canManage)
                    ElevatedButton.icon(
                      onPressed: () => _showBranchFormModal(),
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text(
                        'Add Branch',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                  IconButton(
                    onPressed: _loading ? null : _loadData,
                    tooltip: 'Refresh',
                    style: IconButton.styleFrom(
                      backgroundColor: AppColors.kSurface,
                      side: const BorderSide(color: AppColors.kBorder),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                      padding: const EdgeInsets.all(12),
                    ),
                    icon: const Icon(
                      Icons.refresh_rounded,
                      size: 20,
                      color: AppColors.kTextDark,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),

              // --- KPI Stat Cards ---
              _buildStatsRow(),
              const SizedBox(height: 20),

              // --- Unassigned Customers Warning Banner ---
              _buildUnassignedWarning(),

              // --- Body Content ---
              if (_loading)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 64),
                  child: AppLoader(),
                )
              else if (_error != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 48),
                  child: Center(
                    child: Column(
                      children: [
                        Text(_error!,
                            style: const TextStyle(color: AppColors.kDanger)),
                        const SizedBox(height: 12),
                        OutlinedButton(
                          onPressed: _loadData,
                          child: const Text('Retry'),
                        ),
                      ],
                    ),
                  ),
                )
              else if (_branches.isEmpty)
                _buildEmptyState()
              else
                LayoutBuilder(
                  builder: (context, constraints) {
                    // Use 2-column grid on tablets/desktops (>= 700px) and 1-column list on mobile
                    final useGrid = constraints.maxWidth >= 700;
                    if (!useGrid) {
                      return ListView.separated(
                        shrinkWrap: true,
                        physics: const NeverScrollableScrollPhysics(),
                        itemCount: _branches.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 16),
                        itemBuilder: (context, i) {
                          final b = _branches[i];
                          return _BranchCard(
                            branch: b,
                            managers: _managers,
                            formatCurrency: _formatCurrency,
                            onEdit: _canManage
                                ? () => _showBranchFormModal(existingBranch: b)
                                : null,
                            onDelete:
                                _canManage ? () => _deleteBranch(b) : null,
                          );
                        },
                      );
                    }

                    // 2-column responsive layout for wider screens (Tablet / Desktop)
                    final cardWidth = (constraints.maxWidth - 16) / 2;
                    return Wrap(
                      spacing: 16,
                      runSpacing: 16,
                      children: _branches.map((b) {
                        return SizedBox(
                          width: cardWidth,
                          child: _BranchCard(
                            branch: b,
                            managers: _managers,
                            formatCurrency: _formatCurrency,
                            onEdit: _canManage
                                ? () => _showBranchFormModal(existingBranch: b)
                                : null,
                            onDelete:
                                _canManage ? () => _deleteBranch(b) : null,
                          ),
                        );
                      }).toList(),
                    );
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------
// TOP KPI STAT CARD (Matches Branch Management Screenshot)
// ---------------------------------------------------------

class _BranchStatCard extends StatelessWidget {
  final String label;
  final String value;
  final String sublabel;
  final IconData icon;
  final Color iconColor;
  final Color iconBg;
  final Color iconBorder;

  const _BranchStatCard({
    required this.label,
    required this.value,
    required this.sublabel,
    required this.icon,
    required this.iconColor,
    required this.iconBg,
    required this.iconBorder,
  });

  @override
  Widget build(BuildContext context) {
    final isMobile = MediaQuery.of(context).size.width < 600;

    return Container(
      padding: EdgeInsets.all(isMobile ? 16 : 20),
      decoration: BoxDecoration(
        color: AppColors.kGlass,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.kGlassBorder),
        boxShadow: [
          BoxShadow(
            color: AppColors.ink900.withValues(alpha: 0.02),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color: AppColors.kTextMuted,
                    letterSpacing: 0.6,
                  ),
                ),
                const SizedBox(height: 8),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    value,
                    style: TextStyle(
                      fontSize: isMobile ? 22 : 26,
                      fontWeight: FontWeight.w800,
                      color: AppColors.kTextDark,
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  sublabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12,
                    color: AppColors.kTextMuted,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Container(
            width: isMobile ? 40 : 46,
            height: isMobile ? 40 : 46,
            decoration: BoxDecoration(
              color: iconBg,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: iconBorder),
            ),
            child: Icon(icon, color: iconColor, size: isMobile ? 20 : 22),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------
// BRANCH CARD (Matches Screenshot 3 — Mobile & Tablet Ready)
// ---------------------------------------------------------

class _BranchCard extends StatelessWidget {
  final Branch branch;
  final List<BranchManagerOption> managers;
  final String Function(double) formatCurrency;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;

  const _BranchCard({
    required this.branch,
    required this.managers,
    required this.formatCurrency,
    this.onEdit,
    this.onDelete,
  });

  String? get _managerDisplayName {
    if (branch.managerName != null && branch.managerName!.trim().isNotEmpty) {
      return branch.managerName;
    }
    final id = branch.managerId;
    if (id != null && id.isNotEmpty) {
      for (final m in managers) {
        if (m.id == id) return m.name;
      }
    }
    return null;
  }

  String get _formattedAddress {
    final parts = <String>[
      if (branch.address != null && branch.address!.trim().isNotEmpty)
        branch.address!.trim(),
      if (branch.city != null && branch.city!.trim().isNotEmpty)
        branch.city!.trim(),
      if (branch.pinCode != null && branch.pinCode!.trim().isNotEmpty)
        branch.pinCode!.trim(),
    ];
    return parts.join(', ');
  }

  String? get _formattedOpenedDate {
    final raw = branch.openedOn;
    if (raw == null || raw.trim().isEmpty) return null;
    final dt = DateTime.tryParse(raw);
    if (dt == null) return raw;
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
    ];
    return '${dt.day.toString().padLeft(2, '0')} ${months[dt.month - 1]} ${dt.year}';
  }

  @override
  Widget build(BuildContext context) {
    final isActive = branch.isActive;
    final addressStr = _formattedAddress;
    final managerStr = _managerDisplayName;
    final openedStr = _formattedOpenedDate;

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: AppColors.kGlass,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppColors.kGlassBorder),
        boxShadow: [
          BoxShadow(
            color: AppColors.ink900.withValues(alpha: 0.03),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // --- Card Header ---
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: AppColors.gold50,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: AppColors.gold200),
                ),
                child: const Icon(
                  Icons.apartment_rounded,
                  color: AppColors.kGoldDark,
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        Text(
                          branch.name,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                            color: AppColors.kTextDark,
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 3),
                          decoration: BoxDecoration(
                            color: isActive
                                ? AppColors.kSuccess.withValues(alpha: 0.12)
                                : AppColors.kTextMuted.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(20),
                          ),
                          child: Text(
                            isActive ? 'Active' : 'Inactive',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: isActive
                                  ? AppColors.kSuccess
                                  : AppColors.kTextMuted,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      branch.branchCode.isEmpty ? '-' : branch.branchCode,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: AppColors.kTextMuted,
                      ),
                    ),
                  ],
                ),
              ),
              if (onEdit != null)
                IconButton(
                  onPressed: onEdit,
                  icon: const Icon(Icons.edit_outlined, size: 18),
                  color: AppColors.kTextMuted,
                  tooltip: 'Edit Branch',
                  visualDensity: VisualDensity.compact,
                ),
              if (onDelete != null)
                IconButton(
                  onPressed: onDelete,
                  icon: const Icon(Icons.delete_outline, size: 18),
                  color: AppColors.kTextMuted,
                  tooltip: 'Delete Branch',
                  visualDensity: VisualDensity.compact,
                ),
            ],
          ),
          const SizedBox(height: 16),

          // --- Contact & Info Details ---
          if (addressStr.isNotEmpty)
            _BranchDetailRow(
              icon: Icons.location_on_outlined,
              text: addressStr,
            ),
          if (branch.phone != null && branch.phone!.trim().isNotEmpty)
            _BranchDetailRow(
              icon: Icons.phone_outlined,
              text: branch.phone!.trim(),
            ),
          if (branch.email != null && branch.email!.trim().isNotEmpty)
            _BranchDetailRow(
              icon: Icons.email_outlined,
              text: branch.email!.trim(),
            ),
          if (managerStr != null && managerStr.isNotEmpty)
            _BranchDetailRow(
              icon: Icons.manage_accounts_outlined,
              text: managerStr,
            ),
          if (openedStr != null)
            Padding(
              padding: const EdgeInsets.only(left: 26, top: 2, bottom: 4),
              child: Text(
                'Opened $openedStr',
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.kTextMuted,
                ),
              ),
            ),

          const SizedBox(height: 12),
          const Divider(color: AppColors.kBorder, height: 1),
          const SizedBox(height: 14),

          // --- 4 Mini Stat Boxes (Responsive: 2x2 on narrow mobile, 1x4 on wider cards) ---
          LayoutBuilder(
            builder: (context, boxConstraints) {
              final isCompactCard = boxConstraints.maxWidth < 340;
              if (isCompactCard) {
                return Column(
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: _MiniMetricBox(
                            label: 'CUSTOMERS',
                            value: '${branch.customerCount}',
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _MiniMetricBox(
                            label: 'STAFF',
                            value: '${branch.staffCount}',
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: _MiniMetricBox(
                            label: 'ACTIVE LOANS',
                            value: '${branch.activeLoansCount}',
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _MiniMetricBox(
                            label: 'OUTSTANDING',
                            value: formatCurrency(branch.outstandingAmount),
                          ),
                        ),
                      ],
                    ),
                  ],
                );
              }

              return Row(
                children: [
                  Expanded(
                    child: _MiniMetricBox(
                      label: 'CUSTOMERS',
                      value: '${branch.customerCount}',
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _MiniMetricBox(
                      label: 'STAFF',
                      value: '${branch.staffCount}',
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _MiniMetricBox(
                      label: 'ACTIVE LOANS',
                      value: '${branch.activeLoansCount}',
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _MiniMetricBox(
                      label: 'OUTSTANDING',
                      value: formatCurrency(branch.outstandingAmount),
                    ),
                  ),
                ],
              );
            },
          ),
          const SizedBox(height: 14),

          // --- Collected This Month ---
          RichText(
            text: TextSpan(
              style: const TextStyle(
                fontSize: 12,
                color: AppColors.kTextMuted,
              ),
              children: [
                const TextSpan(text: 'Collected this month: '),
                TextSpan(
                  text: formatCurrency(branch.collectedThisMonth),
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    color: AppColors.kSuccess,
                  ),
                ),
              ],
            ),
          ),

          // --- Notes Box ---
          if (branch.notes != null && branch.notes!.trim().isNotEmpty) ...[
            const SizedBox(height: 12),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: AppColors.kBackground,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                branch.notes!.trim(),
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.kTextMuted,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _BranchDetailRow extends StatelessWidget {
  final IconData icon;
  final String text;

  const _BranchDetailRow({
    required this.icon,
    required this.text,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 17, color: AppColors.kTextMuted),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(
                fontSize: 13.5,
                color: AppColors.kTextDark,
                height: 1.3,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MiniMetricBox extends StatelessWidget {
  final String label;
  final String value;

  const _MiniMetricBox({
    required this.label,
    required this.value,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.kBackground,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 9.5,
              fontWeight: FontWeight.w700,
              color: AppColors.kTextMuted,
              letterSpacing: 0.3,
            ),
          ),
          const SizedBox(height: 6),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              value,
              style: const TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w800,
                color: AppColors.kTextDark,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------
// ADD / EDIT BRANCH FORM (Matches Screenshots 2 & 4)
// ---------------------------------------------------------

class _BranchForm extends StatefulWidget {
  final Branch? initialData;
  final List<BranchManagerOption> managers;
  final bool isModal;
  final Future<void> Function(Branch updated) onSave;

  const _BranchForm({
    this.initialData,
    required this.managers,
    this.isModal = false,
    required this.onSave,
  });

  @override
  State<_BranchForm> createState() => _BranchFormState();
}

class _BranchFormState extends State<_BranchForm> {
  final _formKey = GlobalKey<FormState>();

  late TextEditingController _nameCtrl;
  late TextEditingController _cityCtrl;
  late TextEditingController _addressCtrl;
  late TextEditingController _pinCodeCtrl;
  late TextEditingController _phoneCtrl;
  late TextEditingController _emailCtrl;
  late TextEditingController _openedOnDisplayCtrl;
  late TextEditingController _notesCtrl;

  String? _selectedManagerId;
  String _status = 'active';
  DateTime? _openedOnDate;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final d = widget.initialData;
    _nameCtrl = TextEditingController(text: d?.name ?? '');
    _cityCtrl = TextEditingController(text: d?.city ?? '');
    _addressCtrl = TextEditingController(text: d?.address ?? '');
    _pinCodeCtrl = TextEditingController(text: d?.pinCode ?? '');
    _phoneCtrl = TextEditingController(text: d?.phone ?? '');
    _emailCtrl = TextEditingController(text: d?.email ?? '');
    _notesCtrl = TextEditingController(text: d?.notes ?? '');

    _selectedManagerId = d?.managerId;
    _status = (d?.status.toLowerCase() == 'inactive') ? 'inactive' : 'active';

    if (d?.openedOn != null && d!.openedOn!.isNotEmpty) {
      _openedOnDate = DateTime.tryParse(d.openedOn!);
    }
    _openedOnDisplayCtrl = TextEditingController(
      text: _openedOnDate != null ? _formatDisplayDate(_openedOnDate!) : '',
    );
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _cityCtrl.dispose();
    _addressCtrl.dispose();
    _pinCodeCtrl.dispose();
    _phoneCtrl.dispose();
    _emailCtrl.dispose();
    _openedOnDisplayCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  String _formatDisplayDate(DateTime dt) {
    final dd = dt.day.toString().padLeft(2, '0');
    final mm = dt.month.toString().padLeft(2, '0');
    return '$dd/$mm/${dt.year}';
  }

  String _formatIsoDate(DateTime dt) {
    final dd = dt.day.toString().padLeft(2, '0');
    final mm = dt.month.toString().padLeft(2, '0');
    return '${dt.year}-$mm-$dd';
  }

  Future<void> _pickOpenedDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _openedOnDate ?? now,
      firstDate: DateTime(2000),
      lastDate: DateTime(now.year + 5),
    );
    if (picked != null) {
      setState(() {
        _openedOnDate = picked;
        _openedOnDisplayCtrl.text = _formatDisplayDate(picked);
      });
    }
  }

  // --- Validators ---
  String? _validateName(String? v) {
    if (v == null || v.trim().isEmpty) return 'Branch name is required';
    return null;
  }

  String? _validatePinCode(String? v) {
    final val = v?.trim() ?? '';
    if (val.isEmpty) return null;
    if (!RegExp(r'^\d{6}$').hasMatch(val)) return 'Enter a valid 6-digit PIN';
    return null;
  }

  // Same rule as BranchController, so a landline with its STD code passes.
  String? _validatePhone(String? v) {
    final val = v?.trim() ?? '';
    if (val.isEmpty) return null;
    if (!RegExp(r'^\+?[\d\s-]{6,20}$').hasMatch(val)) {
      return 'Enter a valid phone number';
    }
    return null;
  }

  String? _validateEmail(String? v) {
    final val = v?.trim() ?? '';
    if (val.isEmpty) return null;
    final ok = RegExp(r'^[\w.+-]+@[\w-]+\.[a-zA-Z]{2,}$').hasMatch(val);
    if (!ok) return 'Enter a valid email address';
    return null;
  }

  String? _orNull(TextEditingController c) {
    final v = c.text.trim();
    return v.isEmpty ? null : v;
  }

  Future<void> _submit() async {
    if (_saving) return;
    final valid = _formKey.currentState?.validate() ?? false;
    if (!valid) {
      ToastService.show(
        title: 'Validation Error',
        message: 'Please fix the highlighted fields.',
        type: ToastType.error,
      );
      return;
    }

    final updated = Branch(
      id: widget.initialData?.id ?? '',
      branchCode: widget.initialData?.branchCode ?? '',
      name: _nameCtrl.text.trim(),
      city: _orNull(_cityCtrl),
      address: _orNull(_addressCtrl),
      pinCode: _orNull(_pinCodeCtrl),
      phone: _orNull(_phoneCtrl),
      email: _orNull(_emailCtrl),
      managerId: _selectedManagerId,
      openedOn: _openedOnDate != null ? _formatIsoDate(_openedOnDate!) : null,
      status: _status,
      notes: _orNull(_notesCtrl),
    );

    setState(() => _saving = true);
    try {
      await widget.onSave(updated);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isEditing = widget.initialData != null;

    return LayoutBuilder(
      builder: (context, constraints) {
        final isNarrow = constraints.maxWidth < 520;

        return Form(
          key: _formKey,
          autovalidateMode: AutovalidateMode.onUserInteraction,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // --- Modal Header ---
              Padding(
                padding: EdgeInsets.fromLTRB(
                    isNarrow ? 16 : 24, 20, 16, 16),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      isEditing ? 'Edit Branch' : 'Add Branch',
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        color: AppColors.kTextDark,
                      ),
                    ),
                    if (widget.isModal)
                      IconButton(
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.close_rounded,
                            color: AppColors.kTextMuted),
                      ),
                  ],
                ),
              ),
              const Divider(color: AppColors.kBorder, height: 1),

              // --- Form Fields ---
              Padding(
                padding: EdgeInsets.all(isNarrow ? 16 : 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Row 1: Branch Name & City/Town
                    if (isNarrow) ...[
                      _buildField(
                        label: 'BRANCH NAME',
                        isRequired: true,
                        hint: 'e.g. Tiruvannamalai Main',
                        controller: _nameCtrl,
                        validator: _validateName,
                      ),
                      _buildField(
                        label: 'CITY / TOWN',
                        hint: 'e.g. Tiruvannamalai',
                        controller: _cityCtrl,
                      ),
                    ] else
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: _buildField(
                              label: 'BRANCH NAME',
                              isRequired: true,
                              hint: 'e.g. Tiruvannamalai Main',
                              controller: _nameCtrl,
                              validator: _validateName,
                            ),
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: _buildField(
                              label: 'CITY / TOWN',
                              hint: 'e.g. Tiruvannamalai',
                              controller: _cityCtrl,
                            ),
                          ),
                        ],
                      ),

                    // Row 2: Address (left) & Pin Code + Phone (right)
                    if (isNarrow) ...[
                      _buildField(
                        label: 'ADDRESS',
                        hint: 'Street, landmark',
                        controller: _addressCtrl,
                        maxLines: 4,
                      ),
                      _buildField(
                        label: 'PIN CODE',
                        hint: '606601',
                        controller: _pinCodeCtrl,
                        validator: _validatePinCode,
                        keyboardType: TextInputType.number,
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                          LengthLimitingTextInputFormatter(6),
                        ],
                      ),
                      _buildField(
                        label: 'PHONE',
                        hint: '10-digit number',
                        controller: _phoneCtrl,
                        validator: _validatePhone,
                        keyboardType: TextInputType.phone,
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                          LengthLimitingTextInputFormatter(10),
                        ],
                      ),
                    ] else
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: _buildField(
                              label: 'ADDRESS',
                              hint: 'Street, landmark',
                              controller: _addressCtrl,
                              maxLines: 5,
                            ),
                          ),
                          const SizedBox(width: 16),
                          Expanded(
                            child: Column(
                              children: [
                                _buildField(
                                  label: 'PIN CODE',
                                  hint: '606601',
                                  controller: _pinCodeCtrl,
                                  validator: _validatePinCode,
                                  keyboardType: TextInputType.number,
                                  inputFormatters: [
                                    FilteringTextInputFormatter.digitsOnly,
                                    LengthLimitingTextInputFormatter(6),
                                  ],
                                ),
                                _buildField(
                                  label: 'PHONE',
                                  hint: '10-digit number',
                                  controller: _phoneCtrl,
                                  validator: _validatePhone,
                                  keyboardType: TextInputType.phone,
                                  inputFormatters: [
                                    FilteringTextInputFormatter.digitsOnly,
                                    LengthLimitingTextInputFormatter(10),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),

                    // Row 3: Email & Branch Manager
                    if (isNarrow) ...[
                      _buildField(
                        label: 'EMAIL',
                        hint: 'branch@example.com',
                        controller: _emailCtrl,
                        validator: _validateEmail,
                        keyboardType: TextInputType.emailAddress,
                      ),
                      _buildManagerDropdown(),
                    ] else
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: _buildField(
                              label: 'EMAIL',
                              hint: 'branch@example.com',
                              controller: _emailCtrl,
                              validator: _validateEmail,
                              keyboardType: TextInputType.emailAddress,
                            ),
                          ),
                          const SizedBox(width: 16),
                          Expanded(child: _buildManagerDropdown()),
                        ],
                      ),

                    // Row 4: Opened On & Status
                    if (isNarrow) ...[
                      _buildDateField(),
                      _buildStatusDropdown(),
                    ] else
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(child: _buildDateField()),
                          const SizedBox(width: 16),
                          Expanded(child: _buildStatusDropdown()),
                        ],
                      ),

                    // Row 5: Notes
                    _buildField(
                      label: 'NOTES',
                      hint: 'Anything worth recording about this office',
                      controller: _notesCtrl,
                      maxLines: 3,
                    ),

                    const SizedBox(height: 8),

                    // --- Responsive Action Buttons ---
                    if (isNarrow)
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          ElevatedButton(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppColors.kGold,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 16),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            onPressed: _saving ? null : _submit,
                            child: _saving
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : Text(
                                    isEditing ? 'Save Changes' : 'Add Branch',
                                    style: const TextStyle(
                                        fontWeight: FontWeight.w700),
                                  ),
                          ),
                          const SizedBox(height: 12),
                          OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 16),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            onPressed: _saving
                                ? null
                                : () => Navigator.of(context).pop(),
                            child: const Text(
                              'Cancel',
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                color: AppColors.kTextDark,
                              ),
                            ),
                          ),
                        ],
                      )
                    else
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 22, vertical: 16),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            onPressed: _saving
                                ? null
                                : () => Navigator.of(context).pop(),
                            child: const Text(
                              'Cancel',
                              style: TextStyle(
                                fontWeight: FontWeight.w700,
                                color: AppColors.kTextDark,
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          ElevatedButton(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppColors.kGold,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 24, vertical: 16),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            onPressed: _saving ? null : _submit,
                            child: _saving
                                ? const SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : Text(
                                    isEditing ? 'Save Changes' : 'Add Branch',
                                    style: const TextStyle(
                                        fontWeight: FontWeight.w700),
                                  ),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildLabel(String text, {bool isRequired = false}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: RichText(
        text: TextSpan(
          style: const TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: AppColors.kTextMuted,
            letterSpacing: 0.4,
          ),
          children: [
            TextSpan(text: text),
            if (isRequired)
              const TextSpan(
                text: ' *',
                style: TextStyle(color: AppColors.kDanger),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildField({
    required String label,
    required String hint,
    required TextEditingController controller,
    bool isRequired = false,
    int maxLines = 1,
    String? Function(String?)? validator,
    TextInputType? keyboardType,
    List<TextInputFormatter>? inputFormatters,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildLabel(label, isRequired: isRequired),
          TextFormField(
            controller: controller,
            maxLines: maxLines,
            validator: validator,
            keyboardType: keyboardType,
            inputFormatters: inputFormatters,
            style: const TextStyle(color: AppColors.kTextDark, fontSize: 14),
            decoration: InputDecoration(
              hintText: hint,
              hintStyle: TextStyle(
                color: AppColors.kTextMuted.withValues(alpha: 0.7),
                fontSize: 14,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildManagerDropdown() {
    // The current manager may have been deactivated, or the staff list may
    // not have loaded; keep them selectable rather than tripping the
    // dropdown's "value must be one of the items" assertion.
    final options = [...widget.managers];
    final currentId = _selectedManagerId;
    if (currentId != null && !options.any((m) => m.id == currentId)) {
      options.add(BranchManagerOption(
        id: currentId,
        name: widget.initialData?.managerName ?? 'Current manager',
        roleLabel: 'Staff',
      ));
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildLabel('BRANCH MANAGER'),
          DropdownButtonFormField<String?>(
            initialValue: _selectedManagerId,
            isExpanded: true,
            icon: const Icon(Icons.keyboard_arrow_down_rounded,
                color: AppColors.kTextMuted),
            style: const TextStyle(color: AppColors.kTextDark, fontSize: 14),
            items: [
              const DropdownMenuItem<String?>(
                value: null,
                child: Text('No manager'),
              ),
              ...options.map(
                (m) => DropdownMenuItem<String?>(
                  value: m.id,
                  child: Text(m.displayLabel), // e.g. "Cloud Hawk — Admin"
                ),
              ),
            ],
            onChanged: (val) => setState(() => _selectedManagerId = val),
          ),
          const SizedBox(height: 6),
          const Text(
            'Any staff account — admin, manager or agent',
            style: TextStyle(fontSize: 11.5, color: AppColors.kTextMuted),
          ),
        ],
      ),
    );
  }

  Widget _buildDateField() {
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildLabel('OPENED ON'),
          TextFormField(
            controller: _openedOnDisplayCtrl,
            readOnly: true,
            onTap: _pickOpenedDate,
            style: const TextStyle(color: AppColors.kTextDark, fontSize: 14),
            decoration: InputDecoration(
              hintText: 'dd/mm/yyyy',
              hintStyle: TextStyle(
                color: AppColors.kTextMuted.withValues(alpha: 0.7),
                fontSize: 14,
              ),
              suffixIcon: const Icon(
                Icons.calendar_today_outlined,
                size: 18,
                color: AppColors.kTextDark,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatusDropdown() {
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildLabel('STATUS'),
          DropdownButtonFormField<String>(
            initialValue: _status,
            isExpanded: true,
            icon: const Icon(Icons.keyboard_arrow_down_rounded,
                color: AppColors.kTextMuted),
            style: const TextStyle(color: AppColors.kTextDark, fontSize: 14),
            items: const [
              DropdownMenuItem(value: 'active', child: Text('Active')),
              DropdownMenuItem(value: 'inactive', child: Text('Inactive')),
            ],
            onChanged: (val) {
              if (val != null) setState(() => _status = val);
            },
          ),
          const SizedBox(height: 6),
          const Text(
            'Inactive branches stay on records but are not offered on forms',
            style: TextStyle(
              fontSize: 11.5,
              color: AppColors.kTextMuted,
              height: 1.3,
            ),
          ),
        ],
      ),
    );
  }
}