import 'package:flutter/material.dart';
import 'dart:ui' as ui;
import 'package:intl/intl.dart';
import '../../l10n/generated/app_localizations.dart';
import '../../routes/app_routes.dart';
import '../../theme/app_theme.dart';
import '../../widgets/app_shell.dart';
import '../../theme/glass_toast.dart';
import '../../models/report_model.dart';
import '../../services/report_service.dart';
import '../../widgets/app_loader.dart';

String formatIndianCurrency(num value, {bool withSymbol = true}) {
  final isNegative = value < 0;
  final intVal = value.abs().round();
  final str = intVal.toString();

  String formatted;
  if (str.length <= 3) {
    formatted = str;
  } else {
    final lastThree = str.substring(str.length - 3);
    final rest = str.substring(0, str.length - 3);
    final buffer = StringBuffer();
    for (int i = 0; i < rest.length; i++) {
      final posFromEnd = rest.length - i;
      buffer.write(rest[i]);
      if (posFromEnd > 1 && posFromEnd % 2 == 1) {
        buffer.write(',');
      }
    }
    formatted = '${buffer.toString()},$lastThree';
  }

  return '${withSymbol ? '₹' : ''}${isNegative ? '-' : ''}$formatted';
}

String formatCompact(num value) {
  if (value >= 1000) return '${(value / 1000).toStringAsFixed(0)}k';
  return value.round().toString();
}

String formatSlashDate(DateTime d) => DateFormat('dd/MM/yyyy').format(d);

String formatBackendDate(String raw) {
  if (raw.isEmpty) return '';
  final datePart = raw.split(' ').first.split('T').first;
  final parsed = DateTime.tryParse(datePart);
  if (parsed == null) return raw;
  return formatSlashDate(parsed);
}

String formatBackendTime(String raw) {
  final parsed = DateTime.tryParse(raw);
  if (parsed == null) return '';
  return DateFormat('h:mm a').format(parsed);
}

enum ReportTab { daily, monthly, agent }

class ReportsScreen extends StatefulWidget {
  const ReportsScreen({super.key});

  @override
  State<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends State<ReportsScreen> {
  final ScrollController _scrollController = ScrollController();
  final ReportService _reportService = ReportService.instance;

  ReportTab _tab = ReportTab.daily;
  DateTime _startDate = DateTime.now().subtract(const Duration(days: 13));
  DateTime _endDate = DateTime.now();

  bool _isLoading = false;
  String? _errorMessage;

  DailyReport? _dailyReport;
  MonthlyReport? _monthlyReport;
  AgentReport? _agentReport;

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  Future<void> _loadData() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      switch (_tab) {
        case ReportTab.daily:
          final report = await _reportService.fetchDailyReport(date: _endDate);
          if (!mounted) return;
          setState(() => _dailyReport = report);
          break;
        case ReportTab.monthly:
          final report = await _reportService.fetchMonthlyReport(
            start: _startDate,
            end: _endDate,
          );
          if (!mounted) return;
          setState(() => _monthlyReport = report);
          break;
        case ReportTab.agent:
          final report = await _reportService.fetchAgentReport(
            start: _startDate,
            end: _endDate,
          );
          if (!mounted) return;
          setState(() => _agentReport = report);
          break;
      }
    } on ReportApiException catch (e) {
      if (!mounted) return;
      setState(() => _errorMessage = e.message);
    } catch (e) {
      if (!mounted) return;
      final l10n = AppLocalizations.of(context);
      setState(() => _errorMessage = l10n.reportsGenericErrorMessage);
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _changeTab(ReportTab t) {
    if (t == _tab) return;
    setState(() => _tab = t);
    _loadData();
  }

  Future<void> _pickDate({required bool isStart}) async {
    final initial = isStart ? _startDate : _endDate;
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(1990),
      lastDate: DateTime(2100),
      builder: (context, child) => Theme(
        data: Theme.of(context).copyWith(
          colorScheme:
              Theme.of(context).colorScheme.copyWith(primary: AppColors.kGold),
        ),
        child: child!,
      ),
    );
    if (picked == null) return;
    setState(() {
      if (isStart) {
        _startDate = picked;
      } else {
        _endDate = picked;
      }
    });
    _loadData();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return AppShell(
      currentRoute: AppRoutes.reports,
      title: l10n.reportsScreenTitle,
      body: LayoutBuilder(
        builder: (context, constraints) {
          final isDesktop = constraints.maxWidth >= 900;
          final isTablet = constraints.maxWidth >= 600 && constraints.maxWidth < 900;

          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1200), // Max width for web
              child: RefreshIndicator(
                onRefresh: _loadData,
                child: ListView(
                  controller: _scrollController,
                  padding: const EdgeInsets.fromLTRB(24, 24, 24, 40),
                  children: [
                    _SegmentedTabs(
                      selected: _tab,
                      onChanged: _changeTab,
                    ),
                    const SizedBox(height: 24),
                    Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 800),
                        child: Row(
                          children: [
                            const Icon(Icons.calendar_today_outlined,
                                size: 18, color: AppColors.kTextMuted),
                            const SizedBox(width: 12),
                            Expanded(
                              child: _DateField(
                                date: _startDate,
                                onTap: () => _pickDate(isStart: true),
                              ),
                            ),
                            const Padding(
                              padding: EdgeInsets.symmetric(horizontal: 16),
                              child: Icon(Icons.arrow_forward,
                                  size: 16, color: AppColors.kTextMuted),
                            ),
                            Expanded(
                              child: _DateField(
                                date: _endDate,
                                onTap: () => _pickDate(isStart: false),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (_tab == ReportTab.daily) ...[
                      const SizedBox(height: 8),
                      Center(
                        child: Text(
                          l10n.reportsDailyHint,
                          style: const TextStyle(
                              color: AppColors.kTextMuted, fontSize: 12),
                        ),
                      ),
                    ],
                    const SizedBox(height: 32),
                    _buildBody(l10n, isDesktop, isTablet),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildBody(AppLocalizations l10n, bool isDesktop, bool isTablet) {
    if (_isLoading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 60),
        child: AppLoader(),
      );
    }

    if (_errorMessage != null) {
      return _ErrorState(message: _errorMessage!, onRetry: _loadData);
    }

    switch (_tab) {
      case ReportTab.daily:
        if (_dailyReport == null) return const SizedBox.shrink();
        return _DailyReportSection(report: _dailyReport!, isDesktop: isDesktop);
      case ReportTab.monthly:
        if (_monthlyReport == null) return const SizedBox.shrink();
        return _MonthlyReportSection(
            report: _monthlyReport!, isDesktop: isDesktop, isTablet: isTablet);
      case ReportTab.agent:
        if (_agentReport == null) return const SizedBox.shrink();
        return _AgentPerformanceSection(
            report: _agentReport!, isDesktop: isDesktop);
    }
  }
}

class _ErrorState extends StatelessWidget {
  const _ErrorState({required this.message, required this.onRetry});
  final String message;
  final Future<void> Function() onRetry;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 20),
      decoration: BoxDecoration(
        color: AppColors.kGlass,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.kGlassBorder),
      ),
      child: Column(
        children: [
          const Icon(Icons.cloud_off_outlined,
              size: 40, color: AppColors.kTextMuted),
          const SizedBox(height: 12),
          Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppColors.kTextMuted, fontSize: 13),
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: onRetry,
            icon: const Icon(Icons.refresh, size: 18),
            label: Text(l10n.reportsRetryButton),
          ),
        ],
      ),
    );
  }
}

class _SegmentedTabs extends StatelessWidget {
  const _SegmentedTabs({required this.selected, required this.onChanged});
  final ReportTab selected;
  final ValueChanged<ReportTab> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Container(
      padding: const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: AppColors.gold50,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          _tabButton(context, ReportTab.daily, l10n.reportsTabDaily),
          _tabButton(context, ReportTab.monthly, l10n.reportsTabMonthly),
          _tabButton(context, ReportTab.agent, l10n.reportsTabAgent),
        ],
      ),
    );
  }

  Widget _tabButton(BuildContext context, ReportTab tab, String label) {
    final isSelected = tab == selected;
    return Expanded(
      child: InkWell(
        onTap: () => onChanged(tab),
        borderRadius: BorderRadius.circular(12),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          padding: const EdgeInsets.symmetric(vertical: 14),
          decoration: BoxDecoration(
  gradient: isSelected
      ? const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [AppColors.gold600, AppColors.gold500],
        )
      : null,
  color: isSelected ? null : Colors.transparent,
  borderRadius: BorderRadius.circular(12),
  boxShadow: isSelected
      ? [
          BoxShadow(
            color: AppColors.ink500.withValues(alpha: 0.04),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ]
      : null,
),
          child: Text(
            label,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 14,
              height: 1.2,
              fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
              color: isSelected ? const Color.fromARGB(255, 255, 255, 255) : AppColors.kTextMuted,
            ),
          ),
        ),
      ),
    );
  }
}

class _DateField extends StatelessWidget {
  const _DateField({required this.date, required this.onTap});
  final DateTime date;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        decoration: BoxDecoration(
          color: AppColors.kGlass,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: AppColors.kGlassBorder),
        ),
        child: Text(
          formatSlashDate(date),
          textAlign: TextAlign.center,
          style: const TextStyle(color: AppColors.kTextDark, fontSize: 14),
        ),
      ),
    );
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.count,
    required this.child,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final int count;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.kGlass,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.kGlassBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 16),
            child: Row(
              children: [
                Icon(icon, size: 22, color: iconColor),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                      color: AppColors.kTextDark,
                    ),
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                  decoration: BoxDecoration(
                    color: const Color(0xFFEDE9FE),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '$count',
                    style: const TextStyle(
                      color: Color(0xFF7C3AED),
                      fontWeight: FontWeight.w700,
                      fontSize: 13,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Padding(padding: const EdgeInsets.all(20), child: child),
        ],
      ),
    );
  }
}

class _EmptyMini extends StatelessWidget {
  const _EmptyMini(
      {required this.icon, required this.title, required this.message});
  final IconData icon;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 32),
      child: Center(
        child: Column(
          children: [
            Container(
              width: 72,
              height: 72,
              decoration: BoxDecoration(
                color: const Color(0xFFF1EFE8),
                borderRadius: BorderRadius.circular(18),
              ),
              child: Icon(icon, size: 32, color: AppColors.kTextMuted),
            ),
            const SizedBox(height: 16),
            Text(
              title,
              style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: AppColors.kTextDark),
            ),
            const SizedBox(height: 6),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.kTextMuted, fontSize: 14),
            ),
          ],
        ),
      ),
    );
  }
}

class _DailyReportSection extends StatelessWidget {
  const _DailyReportSection({required this.report, required this.isDesktop});
  final DailyReport report;
  final bool isDesktop;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final collections = report.collections;
    final newLoans = report.newLoans;

    final collectionsWidget = _SectionCard(
      icon: Icons.account_balance_wallet_outlined,
      iconColor: AppColors.kInfo,
      title: l10n.reportsTodaysCollectionsTitle,
      count: collections.length,
      child: collections.isEmpty
          ? _EmptyMini(
              icon: Icons.account_balance_wallet_outlined,
              title: l10n.reportsNoCollectionsTodayTitle,
              message: l10n.reportsNoCollectionsTodayMessage,
            )
          : Column(
              children: collections
                  .map(
                    (c) => ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(c.customerName),
                      subtitle: Text(formatBackendTime(c.createdAt)),
                      trailing: Text(
                        formatIndianCurrency(c.collectionAmount),
                        style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            color: AppColors.kSuccess),
                      ),
                    ),
                  )
                  .toList(),
            ),
    );

    final loansWidget = _SectionCard(
      icon: Icons.currency_rupee_rounded,
      iconColor: const Color(0xFF7C3AED),
      title: l10n.reportsNewLoansTodayTitle,
      count: newLoans.length,
      child: newLoans.isEmpty
          ? _EmptyMini(
              icon: Icons.description_outlined,
              title: l10n.reportsNoNewLoansTodayTitle,
              message: l10n.reportsNoNewLoansTodayMessage,
            )
          : Column(
              children: newLoans
                  .map(
                    (l) => ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(l.customerName),
                      subtitle: Text(l.loanNumber),
                      trailing: Text(
                        formatIndianCurrency(l.loanAmount),
                        style: const TextStyle(
                            fontWeight: FontWeight.w700,
                            color: AppColors.kTextDark),
                      ),
                    ),
                  )
                  .toList(),
            ),
    );

    if (isDesktop) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: collectionsWidget),
          const SizedBox(width: 24),
          Expanded(child: loansWidget),
        ],
      );
    }

    return Column(
      children: [
        collectionsWidget,
        const SizedBox(height: 16),
        loansWidget,
      ],
    );
  }
}

class _MonthlyReportSection extends StatelessWidget {
  const _MonthlyReportSection(
      {required this.report, required this.isDesktop, required this.isTablet});
  final MonthlyReport report;
  final bool isDesktop;
  final bool isTablet;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final s = report.summary;

    final metrics = [
      _MetricRow(
        label: l10n.reportsMetricDisbursement,
        value: formatIndianCurrency(s.disbursement),
        icon: Icons.account_balance_wallet_outlined,
        iconBg: const Color(0xFFDCEAFE),
        iconColor: AppColors.kInfo,
      ),
      _MetricRow(
        label: l10n.reportsMetricInterest,
        value: formatIndianCurrency(s.interest),
        icon: Icons.trending_up_rounded,
        iconBg: const Color(0xFFDCFCE7),
        iconColor: AppColors.kSuccess,
      ),
      _MetricRow(
        label: l10n.reportsMetricCollectionTotal,
        value: formatIndianCurrency(s.collected),
        icon: Icons.currency_rupee_rounded,
        iconBg: const Color(0xFFEDE9FE),
        iconColor: const Color(0xFF7C3AED),
      ),
      _MetricRow(
        label: l10n.reportsMetricNewCustomers,
        value: '${s.newCustomers}',
        icon: Icons.people_alt_outlined,
        iconBg: const Color(0xFFFEF3C7),
        iconColor: AppColors.kWarning,
      ),
    ];

    Widget metricsLayout;
    if (isDesktop) {
      metricsLayout = Row(
        children: metrics
            .map((m) => Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(
                        right: m == metrics.last ? 0.0 : 16.0),
                    child: m,
                  ),
                ))
            .toList(),
      );
    } else if (isTablet) {
      metricsLayout = Column(
        children: [
          Row(
            children: [
              Expanded(child: metrics[0]),
              const SizedBox(width: 16),
              Expanded(child: metrics[1])
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Expanded(child: metrics[2]),
              const SizedBox(width: 16),
              Expanded(child: metrics[3])
            ],
          ),
        ],
      );
    } else {
      metricsLayout = Column(
        children: metrics
            .map((m) => Padding(
                  padding: const EdgeInsets.only(bottom: 12.0),
                  child: m,
                ))
            .toList(),
      );
    }

    final chartsLayout = isDesktop
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _ChartCard(
                  title: l10n.reportsCollectionsTrendTitle,
                  subtitle: l10n.reportsLastNMonths(report.collectionTrend.length),
                  child: _SimpleLineChart(points: report.collectionTrend),
                ),
              ),
              const SizedBox(width: 24),
              Expanded(
                child: _ChartCard(
                  title: l10n.reportsLoanDisbursementTitle,
                  subtitle: l10n.reportsByMonth,
                  child: _SimpleBarChart(
                      points: report.disbursementTrend,
                      valueFormatter: formatCompact),
                ),
              ),
            ],
          )
        : Column(
            children: [
              _ChartCard(
                title: l10n.reportsCollectionsTrendTitle,
                subtitle: l10n.reportsLastNMonths(report.collectionTrend.length),
                child: _SimpleLineChart(points: report.collectionTrend),
              ),
              const SizedBox(height: 16),
              _ChartCard(
                title: l10n.reportsLoanDisbursementTitle,
                subtitle: l10n.reportsByMonth,
                child: _SimpleBarChart(
                    points: report.disbursementTrend,
                    valueFormatter: formatCompact),
              ),
            ],
          );

    return Column(
      children: [
        metricsLayout,
        const SizedBox(height: 24),
        chartsLayout,
      ],
    );
  }
}

class _MetricRow extends StatelessWidget {
  const _MetricRow({
    required this.label,
    required this.value,
    required this.icon,
    required this.iconBg,
    required this.iconColor,
  });

  final String label;
  final String value;
  final IconData icon;
  final Color iconBg;
  final Color iconColor;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: AppColors.kGlass,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.kGlassBorder),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: AppColors.kTextMuted,
                    letterSpacing: 0.3,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  value,
                  style: const TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.w700,
                      color: AppColors.kTextDark),
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
                color: iconBg, borderRadius: BorderRadius.circular(14)),
            child: Icon(icon, color: iconColor, size: 24),
          ),
        ],
      ),
    );
  }
}

class _AgentPerformanceSection extends StatelessWidget {
  const _AgentPerformanceSection(
      {required this.report, required this.isDesktop});
  final AgentReport report;
  final bool isDesktop;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final agents = report.agents;

    final tableWidget = _SectionCard(
      icon: Icons.people_alt_outlined,
      iconColor: AppColors.kInfo,
      title: l10n.reportsAgentPerformanceTitle,
      count: agents.length,
      child: agents.isEmpty
          ? _EmptyMini(
              icon: Icons.people_alt_outlined,
              title: l10n.reportsNoAgentDataTitle,
              message: l10n.reportsNoAgentDataMessage,
            )
          : SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DataTable(
                headingRowHeight: 40,
                dataRowMinHeight: 48,
                dataRowMaxHeight: 56,
                columnSpacing: isDesktop ? 48 : 28,
                headingTextStyle: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: AppColors.kTextMuted,
                  letterSpacing: 0.3,
                ),
                dataTextStyle:
                    const TextStyle(fontSize: 14, color: AppColors.kTextDark),
                columns: [
                  DataColumn(label: Text(l10n.reportsColumnAgent)),
                  DataColumn(label: Text(l10n.reportsColumnAssigned)),
                  DataColumn(label: Text(l10n.reportsColumnCollected)),
                  DataColumn(label: Text(l10n.reportsColumnEfficiency)),
                ],
                rows: agents
                    .map(
                      (a) => DataRow(
                        cells: [
                          DataCell(Text(a.name,
                              style: const TextStyle(
                                  fontWeight: FontWeight.w600))),
                          DataCell(Text('${a.assigned}')),
                          DataCell(Text(
                              '${a.collCount} / ${formatIndianCurrency(a.collSum)}')),
                          DataCell(Text('${a.efficiency}%')),
                        ],
                      ),
                    )
                    .toList(),
              ),
            ),
    );

    final chartWidget = _ChartCard(
      title: l10n.reportsCollectionsByAgentTitle,
      subtitle: l10n.reportsTotalAmountCollected,
      child: _SimpleBarChart(
          points: report.chart, valueFormatter: formatCompact),
    );

    if (isDesktop) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(flex: 3, child: tableWidget),
          const SizedBox(width: 24),
          Expanded(flex: 2, child: chartWidget),
        ],
      );
    }

    return Column(
      children: [
        tableWidget,
        const SizedBox(height: 24),
        chartWidget,
      ],
    );
  }
}

class _ChartCard extends StatelessWidget {
  const _ChartCard(
      {required this.title, required this.subtitle, required this.child});
  final String title;
  final String subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: AppColors.kGlass,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppColors.kGlassBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title,
              style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: AppColors.kTextDark)),
          const SizedBox(height: 4),
          Text(subtitle,
              style:
                  const TextStyle(fontSize: 13, color: AppColors.kTextMuted)),
          const SizedBox(height: 24),
          SizedBox(height: 200, width: double.infinity, child: child),
        ],
      ),
    );
  }
}

class _SimpleLineChart extends StatelessWidget {
  const _SimpleLineChart({required this.points});
  final List<MonthPoint> points;

  @override
  Widget build(BuildContext context) {
    if (points.isEmpty) {
      final l10n = AppLocalizations.of(context);
      return Center(
          child: Text(l10n.reportsNoData,
              style: const TextStyle(color: AppColors.kTextMuted)));
    }
    return CustomPaint(
      painter: _LineChartPainter(points: points),
      child: Container(),
    );
  }
}

class _LineChartPainter extends CustomPainter {
  _LineChartPainter({required this.points});
  final List<MonthPoint> points;

  @override
  void paint(Canvas canvas, Size size) {
    const bottomAxisHeight = 20.0;
    final chartHeight = size.height - bottomAxisHeight;
    final maxVal =
        points.map((p) => p.value).fold<double>(0, (a, b) => a > b ? a : b);
    final safeMax = maxVal <= 0 ? 1 : maxVal;
    final stepX =
        points.length > 1 ? size.width / (points.length - 1) : size.width;

    final linePath = Path();
    final fillPath = Path();
    final dotOffsets = <Offset>[];

    for (int i = 0; i < points.length; i++) {
      final x = stepX * i;
      final y = chartHeight - (points[i].value / safeMax) * chartHeight;
      dotOffsets.add(Offset(x, y));
      if (i == 0) {
        linePath.moveTo(x, y);
        fillPath.moveTo(x, chartHeight);
        fillPath.lineTo(x, y);
      } else {
        linePath.lineTo(x, y);
        fillPath.lineTo(x, y);
      }
    }
    fillPath.lineTo(stepX * (points.length - 1), chartHeight);
    fillPath.close();

    final fillPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          AppColors.kInfo.withValues(alpha: 0.25),
          AppColors.kInfo.withValues(alpha: 0.0)
        ],
      ).createShader(Rect.fromLTWH(0, 0, size.width, chartHeight));
    canvas.drawPath(fillPath, fillPaint);

    final linePaint = Paint()
      ..color = AppColors.kInfo
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(linePath, linePaint);

    final dotPaint = Paint()..color = AppColors.kInfo;
    for (final o in dotOffsets) {
      canvas.drawCircle(o, 3, dotPaint);
    }

    final basePaint = Paint()
      ..color = AppColors.kBorder
      ..strokeWidth = 1;
    canvas.drawLine(
        Offset(0, chartHeight), Offset(size.width, chartHeight), basePaint);

    const textStyle = TextStyle(color: AppColors.kTextMuted, fontSize: 10);
    for (int i = 0; i < points.length; i++) {
  final tp = TextPainter(
    text: TextSpan(text: points[i].label, style: textStyle),
    textDirection: ui.TextDirection.ltr,
  )..layout();
  
  final x = (stepX * i - tp.width / 2).clamp(0.0, size.width - tp.width);
  tp.paint(canvas, Offset(x.toDouble(), chartHeight + 4));
}
  }

  @override
  bool shouldRepaint(covariant _LineChartPainter oldDelegate) =>
      oldDelegate.points != points;
}

class _SimpleBarChart extends StatelessWidget {
  const _SimpleBarChart({required this.points, required this.valueFormatter});
  final List<MonthPoint> points;
  final String Function(num) valueFormatter;

  @override
  Widget build(BuildContext context) {
    if (points.isEmpty) {
      final l10n = AppLocalizations.of(context);
      return Center(
          child: Text(l10n.reportsNoData,
              style: const TextStyle(color: AppColors.kTextMuted)));
    }
    final maxVal =
        points.map((p) => p.value).fold<double>(0, (a, b) => a > b ? a : b);
    final safeMax = maxVal <= 0 ? 1 : maxVal;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: points.map((p) {
        final heightFraction = (p.value / safeMax).clamp(0.02, 1.0);
        return Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                Text(
                  valueFormatter(p.value),
                  style: const TextStyle(
                      fontSize: 10,
                      color: AppColors.kTextMuted,
                      fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                Expanded(
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: FractionallySizedBox(
                      heightFactor: heightFraction,
                      child: Container(
                        decoration: const BoxDecoration(
                          color: AppColors.kInfo,
                          borderRadius: BorderRadius.vertical(
                              top: Radius.circular(6)),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  p.label,
                  style: const TextStyle(
                      fontSize: 10, color: AppColors.kTextMuted),
                  textAlign: TextAlign.center,
                ),
              ],
            ),
          ),
        );
      }).toList(),
    );
  }
}