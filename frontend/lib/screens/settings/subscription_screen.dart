import 'dart:convert';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import '../../models/license_status.dart';
import '../../models/subscription.dart';
import '../../routes/app_routes.dart';
import '../../services/license_service.dart';
import '../../services/billing_api_service.dart';
import '../../theme/app_theme.dart';
import '../../theme/glass_toast.dart';
import '../../utils/responsive.dart';
import '../../widgets/app_loader.dart';
import '../../widgets/app_shell.dart';
import '../../widgets/dashed_border.dart';
import '../../widgets/glass.dart';

/// Admin: the company's NambikkaiFin plan. Pick a plan, pay CloudHawk by
/// UPI / QR / bank transfer, then submit the UTR for the Super Admin to
/// approve (billing.php). Approval activates the plan on the backend.
class SubscriptionScreen extends StatefulWidget {
  const SubscriptionScreen({super.key});

  @override
  State<SubscriptionScreen> createState() => _SubscriptionScreenState();
}

enum _PayView { qr, upi, bank }

class _SubscriptionScreenState extends State<SubscriptionScreen> {
  // billing.php refuses screenshots above this (Billing::MAX_PROOF_BYTES).
  static const _maxProofBytes = 3000000;

  SubscriptionOverview? _data;
  bool _loading = true;
  String? _loadError;

  int? _planId;
  _PayView? _payView;

  // Step 3 form
  final _referenceController = TextEditingController();
  final _noteController = TextEditingController();
  String _method = 'upi';
  String? _proof;
  String? _proofName;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    _referenceController.addListener(() => setState(() {}));
    _load();
  }

  @override
  void dispose() {
    _referenceController.dispose();
    _noteController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = _data == null;
      _loadError = null;
    });
    try {
      final data = await BillingApiService.fetchOverview();
      // Keeps the app-wide lock in step, e.g. once a payment is approved.
      LicenseService.instance.fetchStatus();
      if (!mounted) return;
      setState(() {
        _data = data;
        if (!data.plans.any((p) => p.id == _planId)) {
          _planId = data.plans.isNotEmpty ? data.plans.first.id : null;
        }
        final views = _availableViews;
        if (!views.contains(_payView)) {
          _payView = views.isNotEmpty ? views.first : null;
        }
      });
    } catch (e) {
      if (mounted) {
        setState(
            () => _loadError = e.toString().replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  // ---- derived -------------------------------------------------------------

  Map<String, String> get _payTo => _data?.payTo ?? const {};
  String _p(String key) => _payTo[key] ?? '';

  bool get _bankFilled =>
      _p('bank_account_name').isNotEmpty &&
      _p('bank_account_number').isNotEmpty &&
      _p('bank_ifsc').isNotEmpty;

  List<_PayView> get _availableViews => [
        if (_p('qr_image').isNotEmpty || _p('upi_id').isNotEmpty) _PayView.qr,
        if (_p('upi_id').isNotEmpty) _PayView.upi,
        if (_bankFilled) _PayView.bank,
      ];

  SubscriptionPlan? get _plan {
    final plans = _data?.plans ?? const <SubscriptionPlan>[];
    for (final p in plans) {
      if (p.id == _planId) return p;
    }
    return null;
  }

  String _money(double v) => NumberFormat.currency(
        locale: 'en_IN',
        symbol: '₹',
        decimalDigits: v == v.roundToDouble() ? 0 : 2,
      ).format(v);

  String _date(DateTime d) => DateFormat('dd MMM yyyy').format(d);

  /// UPI deep link with the plan amount filled in — used for the QR and
  /// the "Open UPI app" button.
  String _upiUri(SubscriptionPlan plan) {
    final params = {
      'pa': _p('upi_id'),
      if (_p('payee_name').isNotEmpty) 'pn': _p('payee_name'),
      'am': plan.price.toStringAsFixed(2),
      'cu': 'INR',
      'tn': '${plan.name} plan',
    };
    return 'upi://pay?${params.entries.map((e) => '${e.key}=${Uri.encodeComponent(e.value)}').join('&')}';
  }

  // ---- actions -------------------------------------------------------------

  Future<void> _copy(String label, String value) async {
    await Clipboard.setData(ClipboardData(text: value));
    ToastService.show(
        title: '$label copied', message: value, type: ToastType.success);
  }

  Future<void> _openUpiApp(SubscriptionPlan plan) async {
    final ok = await launchUrl(Uri.parse(_upiUri(plan)),
            mode: LaunchMode.externalApplication)
        .catchError((_) => false);
    if (!ok) {
      ToastService.show(
        title: 'No UPI app found',
        message: 'Copy the UPI ID and pay from any UPI app.',
        type: ToastType.warning,
      );
    }
  }

  Future<void> _pickProof() async {
    final image = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      maxWidth: 1600,
      maxHeight: 1600,
      imageQuality: 80,
    );
    if (image == null) return;
    final bytes = await image.readAsBytes();
    final name = image.name.toLowerCase();
    final type = name.endsWith('.png')
        ? 'png'
        : name.endsWith('.webp')
            ? 'webp'
            : 'jpeg';
    final dataUri = 'data:image/$type;base64,${base64Encode(bytes)}';
    if (dataUri.length > _maxProofBytes) {
      ToastService.show(
        title: 'Screenshot too large',
        message: 'Please choose a smaller image.',
        type: ToastType.error,
      );
      return;
    }
    setState(() {
      _proof = dataUri;
      _proofName = image.name;
    });
  }

  bool get _canSubmit =>
      !_submitting &&
      _plan != null &&
      _referenceController.text.trim().length >= 4;

  Future<void> _submit() async {
    final plan = _plan;
    if (plan == null || !_canSubmit) return;
    setState(() => _submitting = true);
    try {
      await BillingApiService.submitPayment(
        planId: plan.id,
        method: _method,
        reference: _referenceController.text.trim(),
        proof: _proof,
        note: _noteController.text.trim(),
      );
      if (!mounted) return;
      _referenceController.clear();
      _noteController.clear();
      setState(() {
        _proof = null;
        _proofName = null;
      });
      ToastService.show(
        title: 'Payment submitted',
        message: "We'll verify it and activate ${plan.name} shortly.",
        type: ToastType.success,
      );
      await _load();
    } catch (e) {
      ToastService.show(
        title: 'Could not submit payment',
        message: e.toString().replaceFirst('Exception: ', ''),
        type: ToastType.error,
      );
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  // ---- layout --------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return AppShell(
      currentRoute: AppRoutes.subscription,
      title: 'Subscription',
      body: _loading
          ? const AppLoader()
          : _data == null
              ? _errorView()
              : RefreshIndicator(
                  onRefresh: _load,
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final pad = constraints.maxWidth < Breakpoints.tablet
                          ? 16.0
                          : 24.0;
                      return ListView(
                        padding: EdgeInsets.fromLTRB(pad, pad, pad, 32),
                        children: [
                          MaxWidthBox(maxWidth: 1100, child: _content()),
                        ],
                      );
                    },
                  ),
                ),
    );
  }

  Widget _errorView() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_loadError ?? 'Something went wrong.',
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppColors.kDanger)),
            const SizedBox(height: 12),
            ElevatedButton(onPressed: _load, child: const Text('Retry')),
          ],
        ),
      ),
    );
  }

  Widget _content() {
    final data = _data!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Row(
          children: [
            Icon(Icons.credit_card_outlined,
                color: AppColors.kTextDark, size: 24),
            SizedBox(width: 10),
            Text('Subscription',
                style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    color: AppColors.kTextDark)),
          ],
        ),
        const SizedBox(height: 4),
        const Text('Your NambikkaiFin plan and payments',
            style: TextStyle(fontSize: 14, color: AppColors.kTextMuted)),
        const SizedBox(height: 16),
        _statusCard(data.license),
        const SizedBox(height: 24),
        _stepTitle('1. Choose a plan'),
        const SizedBox(height: 12),
        _planGrid(data.plans),
        if (_plan != null) ...[
          const SizedBox(height: 20),
          ResponsiveColumns(
            minChildWidth: 400,
            spacing: 20,
            children: [_payCard(_plan!), _submitCard()],
          ),
        ],
        if (data.payments.isNotEmpty) ...[
          const SizedBox(height: 20),
          _historyCard(data.payments),
        ],
      ],
    );
  }

  Widget _card({required Widget child}) {
    return GlassCard(
      padding: EdgeInsets.all(context.isMobile ? 18 : 24),
      radius: 20,
      child: child,
    );
  }

  Widget _stepTitle(String text) => Text(text,
      style: const TextStyle(
          fontSize: 17,
          fontWeight: FontWeight.w700,
          color: AppColors.kTextDark));

  Widget _fieldLabel(String text, {bool required = false}) {
    return Padding(
      padding: const EdgeInsets.only(top: 16, bottom: 8),
      child: Text.rich(TextSpan(
        text: text.toUpperCase(),
        style: const TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: AppColors.kTextDark,
            letterSpacing: 0.4),
        children: [
          if (required)
            const TextSpan(
                text: ' *', style: TextStyle(color: AppColors.kDanger)),
        ],
      )),
    );
  }

  // ---- status --------------------------------------------------------------

  Widget _statusCard(LicenseStatus s) {
    final days = s.daysLeft;
    final until = s.expiresAt != null
        ? 'Valid until ${_date(s.expiresAt!)}.'
        : 'No end date.';
    final dayText = days == null ? '' : ' — $days day(s) left';

    late final String title;
    late final String subtitle;
    late final Color color;
    late final IconData icon;
    switch (s.state) {
      case LicenseState.trial:
        title = 'Free trial$dayText';
        subtitle = until;
        color = (days ?? 99) <= 2 ? AppColors.kWarning : AppColors.ink600;
        icon = Icons.schedule_rounded;
      case LicenseState.active:
        title = 'Plan active$dayText';
        subtitle = until;
        color = AppColors.kSuccess;
        icon = Icons.verified_outlined;
      case LicenseState.expired:
        title = s.plan == 'trial'
            ? 'Your free trial has ended'
            : 'Your plan has expired';
        subtitle = 'Choose a plan and pay below to unlock NambikkaiFin.';
        color = AppColors.kDanger;
        icon = Icons.lock_clock_outlined;
      case LicenseState.suspended:
        title = 'Account suspended';
        subtitle = 'Please contact NambikkaiFin By CloudHawk.';
        color = AppColors.kDanger;
        icon = Icons.block_rounded;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
      decoration: BoxDecoration(
        color: color == AppColors.ink600
            ? AppColors.ink50
            : color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
            color: color == AppColors.ink600
                ? AppColors.ink200
                : color.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          Icon(icon, color: color, size: 26),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: color == AppColors.ink600
                            ? AppColors.kTextDark
                            : color)),
                const SizedBox(height: 2),
                Text(subtitle,
                    style: const TextStyle(
                        fontSize: 14, color: AppColors.kTextDark)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ---- 1. plans ------------------------------------------------------------

  Widget _planGrid(List<SubscriptionPlan> plans) {
    if (plans.isEmpty) {
      return _card(
        child: const Text(
          'No plans are available right now. Please contact NambikkaiFin By CloudHawk.',
          style: TextStyle(color: AppColors.kTextMuted),
        ),
      );
    }
    return LayoutBuilder(builder: (context, constraints) {
      final w = constraints.maxWidth;
      final cols = w >= 900 ? 3 : (w >= Breakpoints.tablet ? 2 : 1);
      const gap = 16.0;
      final itemWidth = (w - gap * (cols - 1)) / cols;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [
          for (final p in plans)
            SizedBox(width: itemWidth, child: _planCard(p)),
        ],
      );
    });
  }

  Widget _planCard(SubscriptionPlan p) {
    final selected = p.id == _planId;
    // Glass card, with a theme-blue outline drawn over it when selected.
    return GestureDetector(
      onTap: () => setState(() => _planId = p.id),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        foregroundDecoration: BoxDecoration(
          borderRadius: BorderRadius.circular(20),
          border:
              selected ? Border.all(color: AppColors.ink500, width: 2) : null,
        ),
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GlassCard(
            padding: const EdgeInsets.all(22),
            radius: 20,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(p.name,
                          style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                              color: AppColors.kTextDark)),
                    ),
                    Icon(
                      selected
                          ? Icons.check_circle_outline_rounded
                          : Icons.radio_button_unchecked,
                      color: selected ? AppColors.ink500 : AppColors.kBorder,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(_money(p.price),
                    style: const TextStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.w800,
                        color: AppColors.ink600)),
                Text(p.durationLabel,
                    style: const TextStyle(
                        fontSize: 14, color: AppColors.kTextMuted)),
                if (p.description.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(p.description,
                      style: const TextStyle(
                          fontSize: 14,
                          color: AppColors.kTextDark,
                          height: 1.45)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ---- 2. pay --------------------------------------------------------------

  Widget _payCard(SubscriptionPlan plan) {
    final views = _availableViews;
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _stepTitle('2. Pay for ${plan.name}'),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 18),
            decoration: BoxDecoration(
              color: AppColors.ink50,
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: AppColors.ink200),
            ),
            child: Row(
              children: [
                const Expanded(
                  child: Text('Amount to pay',
                      style: TextStyle(fontSize: 15, color: AppColors.ink600)),
                ),
                Text(_money(plan.price),
                    style: const TextStyle(
                        fontSize: 26,
                        fontWeight: FontWeight.w800,
                        color: AppColors.ink600)),
              ],
            ),
          ),
          const SizedBox(height: 16),
          if (views.isEmpty)
            const Text(
              'Payment details are not set up yet. Please contact NambikkaiFin By CloudHawk.',
              style: TextStyle(color: AppColors.kTextMuted),
            )
          else ...[
            if (views.length > 1) ...[
              _segments<_PayView>(
                value: _payView!,
                options: {
                  for (final v in views)
                    v: switch (v) {
                      _PayView.qr => (Icons.qr_code_2_rounded, 'Scan QR'),
                      _PayView.upi => (Icons.smartphone_outlined, 'UPI ID'),
                      _PayView.bank => (Icons.account_balance_outlined, 'Bank'),
                    },
                },
                onChanged: (v) => setState(() => _payView = v),
              ),
              const SizedBox(height: 16),
            ],
            switch (_payView!) {
              _PayView.qr => _qrView(plan),
              _PayView.upi => _upiView(plan),
              _PayView.bank => _bankView(),
            },
            if (_p('instructions').isNotEmpty) ...[
              const SizedBox(height: 14),
              Text(_p('instructions'),
                  style: const TextStyle(
                      fontSize: 13, color: AppColors.kTextMuted, height: 1.4)),
            ],
          ],
        ],
      ),
    );
  }

  Widget _segments<T>({
    required T value,
    required Map<T, (IconData, String)> options,
    required ValueChanged<T> onChanged,
  }) {
    return Row(
      children: [
        for (final (i, e) in options.entries.indexed) ...[
          if (i > 0) const SizedBox(width: 12),
          Expanded(
            child: _segment(
              icon: e.value.$1,
              label: e.value.$2,
              selected: e.key == value,
              onTap: () => onChanged(e.key),
            ),
          ),
        ],
      ],
    );
  }

  Widget _segment({
    required IconData icon,
    required String label,
    required bool selected,
    required VoidCallback onTap,
  }) {
    final fg = selected ? AppColors.kSurface : AppColors.kTextDark;
    return Material(
      color: selected ? AppColors.ink500 : AppColors.kSurface,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          height: 48,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
                color: selected ? AppColors.ink500 : AppColors.kBorder),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 18, color: fg),
              const SizedBox(width: 8),
              Flexible(
                child: Text(label,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        fontSize: 15, fontWeight: FontWeight.w600, color: fg)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _qrView(SubscriptionPlan plan) {
    final uploaded = _p('qr_image');
    final payee = _p('payee_name');
    // An uploaded QR is shown as-is; otherwise one is made from the UPI ID
    // with the amount filled in (same rule as the web app).
    final amountFilled = uploaded.isEmpty;
    Widget qr;
    if (!amountFilled) {
      final bytes = base64Decode(uploaded.substring(uploaded.indexOf(',') + 1));
      qr = Image.memory(bytes, width: 220, height: 220, fit: BoxFit.contain);
    } else {
      qr = QrImageView(
        data: _upiUri(plan),
        size: 220,
        padding: EdgeInsets.zero,
        backgroundColor: AppColors.kSurface,
        eyeStyle: const QrEyeStyle(
            eyeShape: QrEyeShape.square, color: AppColors.ink950),
        dataModuleStyle: const QrDataModuleStyle(
            dataModuleShape: QrDataModuleShape.square, color: AppColors.ink950),
      );
    }
    return Column(
      children: [
        Container(
          padding: const EdgeInsets.all(18),
          decoration: BoxDecoration(
            color: AppColors.kSurface,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: AppColors.kBorder),
          ),
          child: qr,
        ),
        const SizedBox(height: 14),
        Text.rich(
          TextSpan(
            text: 'Amount: ',
            style: const TextStyle(fontSize: 16, color: AppColors.kTextDark),
            children: [
              TextSpan(
                  text: _money(plan.price),
                  style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      color: AppColors.ink600)),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Text(
          amountFilled
              ? 'Scan with Google Pay, PhonePe, Paytm or any UPI app.\nThe amount is filled in for you.'
              : 'Scan with Google Pay, PhonePe, Paytm or any UPI app.\nEnter ${_money(plan.price)} when you pay.',
          textAlign: TextAlign.center,
          style: const TextStyle(
              fontSize: 14, color: AppColors.kTextDark, height: 1.45),
        ),
        if (payee.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text.rich(
            TextSpan(
              text: 'Paying: ',
              style: const TextStyle(fontSize: 13, color: AppColors.kTextMuted),
              children: [
                TextSpan(
                    text: payee,
                    style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        color: AppColors.kTextDark)),
              ],
            ),
            textAlign: TextAlign.center,
          ),
        ],
      ],
    );
  }

  Widget _upiView(SubscriptionPlan plan) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _copyBox([
          ('UPI ID', _p('upi_id'), true),
          if (_p('payee_name').isNotEmpty) ('Name', _p('payee_name'), false),
        ]),
        const SizedBox(height: 16),
        SizedBox(
          height: 50,
          child: ElevatedButton.icon(
            onPressed: () => _openUpiApp(plan),
            icon: const Icon(Icons.smartphone_outlined, size: 20),
            label: Text('Open UPI app to pay ${_money(plan.price)}',
                overflow: TextOverflow.ellipsis),
            style: _primaryStyle(),
          ),
        ),
        const SizedBox(height: 10),
        const Text(
          kIsWeb
              ? 'The button works on a phone with a UPI app. On a computer, copy the UPI ID.'
              : 'Opens Google Pay, PhonePe, Paytm or any UPI app with the amount filled in.',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 13, color: AppColors.kTextMuted),
        ),
      ],
    );
  }

  Widget _bankView() {
    final bank = [_p('bank_name'), _p('bank_branch')]
        .where((s) => s.isNotEmpty)
        .join(' · ');
    final type = _p('bank_account_type');
    return _copyBox([
      ('Account name', _p('bank_account_name'), false),
      ('Account number', _p('bank_account_number'), true),
      ('IFSC', _p('bank_ifsc'), true),
      if (bank.isNotEmpty) ('Bank', bank, false),
      if (type.isNotEmpty)
        ('Account type', '${type[0].toUpperCase()}${type.substring(1)}', false),
    ]);
  }

  /// Rows of (label, value, monospace) — each with a Copy button.
  Widget _copyBox(List<(String, String, bool)> rows) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 6),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: AppColors.kBorder),
      ),
      child: Column(
        children: [
          for (final (i, r) in rows.indexed) ...[
            if (i > 0)
              Divider(
                  height: 1, color: AppColors.kBorder.withValues(alpha: 0.6)),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(r.$1.toUpperCase(),
                            style: const TextStyle(
                                fontSize: 12,
                                color: AppColors.kTextMuted,
                                letterSpacing: 0.3)),
                        const SizedBox(height: 4),
                        Text(r.$2,
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w600,
                              color: AppColors.kTextDark,
                              fontFamily: r.$3 ? 'monospace' : null,
                            )),
                      ],
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () => _copy(r.$1, r.$2),
                    icon: const Icon(Icons.copy_rounded, size: 18),
                    label: const Text('Copy'),
                    style: TextButton.styleFrom(
                        foregroundColor: AppColors.kTextDark),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  ButtonStyle _primaryStyle() => ElevatedButton.styleFrom(
        backgroundColor: AppColors.ink500,
        foregroundColor: AppColors.kSurface,
        disabledBackgroundColor: AppColors.ink300,
        disabledForegroundColor: AppColors.kSurface,
        elevation: 0,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      );

  // ---- 3. tell us you've paid ------------------------------------------------

  Widget _submitCard() {
    if (_data!.hasPendingPayment) {
      final p = _data!.payments.firstWhere((p) => p.isPending);
      return _card(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _stepTitle("3. Tell us you've paid"),
            const SizedBox(height: 16),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.hourglass_top_rounded,
                    color: AppColors.kWarning),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    'Your payment of ${_money(p.amount)} for ${p.planName} '
                    '(ref ${p.reference}) is waiting for approval. '
                    "We'll activate your plan as soon as it's verified.",
                    style: const TextStyle(
                        fontSize: 14, color: AppColors.kTextDark, height: 1.45),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    }

    final isBank = _method == 'bank';
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _stepTitle("3. Tell us you've paid"),
          const SizedBox(height: 16),
          _segments<String>(
            value: _method,
            options: const {
              'upi': (Icons.qr_code_2_rounded, 'UPI'),
              'bank': (Icons.account_balance_outlined, 'Bank transfer'),
            },
            onChanged: (v) => setState(() => _method = v),
          ),
          _fieldLabel(
              isBank
                  ? 'Bank reference / UTR number'
                  : 'UPI transaction ID / UTR',
              required: true),
          TextField(
            controller: _referenceController,
            enabled: !_submitting,
            maxLength: 100,
            style: const TextStyle(fontSize: 15, color: AppColors.kTextDark),
            decoration: _inputDecoration(
                    isBank ? 'e.g. HDFCR52024110512345' : 'e.g. 412345678901')
                .copyWith(counterText: ''),
          ),
          _fieldLabel('Payment screenshot (optional)'),
          _proofPicker(),
          _fieldLabel('Note (optional)'),
          TextField(
            controller: _noteController,
            enabled: !_submitting,
            maxLines: 3,
            style: const TextStyle(fontSize: 15, color: AppColors.kTextDark),
            decoration: _inputDecoration('Anything we should know'),
          ),
          const SizedBox(height: 20),
          SizedBox(
            height: 50,
            child: ElevatedButton.icon(
              onPressed: _canSubmit ? _submit : null,
              icon: _submitting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                          strokeWidth: 2.2, color: AppColors.kSurface))
                  : const Icon(Icons.send_outlined, size: 20),
              label: const Text('Submit payment for approval'),
              style: _primaryStyle(),
            ),
          ),
        ],
      ),
    );
  }

  InputDecoration _inputDecoration(String hint) {
    OutlineInputBorder border(Color color, [double width = 1]) =>
        OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: color, width: width),
        );
    return InputDecoration(
      hintText: hint,
      hintStyle: TextStyle(color: AppColors.kTextMuted.withValues(alpha: 0.6)),
      filled: true,
      fillColor: AppColors.kSurface,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
      enabledBorder: border(AppColors.kBorder),
      disabledBorder: border(AppColors.kBorder),
      focusedBorder: border(AppColors.ink500, 1.5),
    );
  }

  Widget _proofPicker() {
    if (_proof != null) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: AppColors.ink50,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppColors.kBorder),
        ),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: Image.memory(
                base64Decode(_proof!.substring(_proof!.indexOf(',') + 1)),
                width: 44,
                height: 44,
                fit: BoxFit.cover,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(_proofName ?? 'Screenshot attached',
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: AppColors.kTextDark)),
            ),
            IconButton(
              tooltip: 'Remove',
              onPressed: _submitting
                  ? null
                  : () => setState(() {
                        _proof = null;
                        _proofName = null;
                      }),
              icon: const Icon(Icons.close_rounded, color: AppColors.kDanger),
            ),
          ],
        ),
      );
    }
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: _submitting ? null : _pickProof,
      child: const CustomPaint(
        painter: DashedBorderPainter(color: AppColors.kBorder),
        child: SizedBox(
          height: 52,
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                Icon(Icons.upload_outlined,
                    size: 20, color: AppColors.kTextDark),
                SizedBox(width: 12),
                Text('Attach screenshot',
                    style: TextStyle(fontSize: 15, color: AppColors.kTextDark)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ---- history -------------------------------------------------------------

  Widget _historyCard(List<PlanPayment> payments) {
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _stepTitle('Your payments'),
          const SizedBox(height: 8),
          for (final (i, p) in payments.indexed) ...[
            if (i > 0)
              Divider(
                  height: 1, color: AppColors.kBorder.withValues(alpha: 0.6)),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('${p.planName} · ${_money(p.amount)}',
                            style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                                color: AppColors.kTextDark)),
                        const SizedBox(height: 2),
                        Text(
                          [
                            p.method.toUpperCase(),
                            'Ref ${p.reference}',
                            if (p.createdAt != null) _date(p.createdAt!),
                          ].join(' · '),
                          style: const TextStyle(
                              fontSize: 13, color: AppColors.kTextMuted),
                        ),
                        if (p.status == 'rejected' &&
                            (p.rejectReason ?? '').isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text('Reason: ${p.rejectReason}',
                              style: const TextStyle(
                                  fontSize: 13, color: AppColors.kDanger)),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  _statusChip(p.status),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _statusChip(String status) {
    final color = switch (status) {
      'approved' => AppColors.kSuccess,
      'rejected' => AppColors.kDanger,
      _ => AppColors.kWarning,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        '${status[0].toUpperCase()}${status.substring(1)}',
        style:
            TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: color),
      ),
    );
  }
}
