import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';
import '../../routes/app_routes.dart';
import '../../services/gateway_api_service.dart';
import '../../theme/app_theme.dart';
import '../../theme/glass_toast.dart';
import '../../utils/responsive.dart';
import '../../widgets/app_loader.dart';
import '../../widgets/app_shell.dart';
import '../../widgets/app_upload.dart';
import '../../widgets/dashed_border.dart';
import '../../widgets/glass.dart';

/// Admin: where this company's customers pay their EMIs — UPI ID, an
/// uploaded QR and/or a bank account. Saved through gateway.php; customers
/// only see the methods that are filled in.
class PaymentGatewayScreen extends StatefulWidget {
  const PaymentGatewayScreen({super.key});

  @override
  State<PaymentGatewayScreen> createState() => _PaymentGatewayScreenState();
}

class _PaymentGatewayScreenState extends State<PaymentGatewayScreen> {
  // Text fields, keyed by the backend's PaymentDetails::KEYS.
  static const _textKeys = [
    'upi_id',
    'payee_name',
    'bank_account_name',
    'bank_account_number',
    'bank_ifsc',
    'bank_name',
    'bank_branch',
    'instructions',
  ];
  static const _accountTypes = {'savings': 'Savings', 'current': 'Current'};
  // The backend rejects anything bigger (PaymentDetails::MAX_QR_BYTES).
  static const _maxQrBytes = 1500000;
  // Sample amount for the customer preview.
  static const _sampleAmount = 999;

  final _formKey = GlobalKey<FormState>();
  late final Map<String, TextEditingController> _c = {
    for (final k in _textKeys) k: TextEditingController(),
  };
  String _qrImage = '';
  String _accountType = '';

  bool _loading = true;
  bool _saving = false;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    for (final c in _c.values) {
      c.addListener(_onChanged);
    }
    _load();
  }

  @override
  void dispose() {
    for (final c in _c.values) {
      c.dispose();
    }
    super.dispose();
  }

  // Keeps the "what your customers see" preview in step with the form.
  void _onChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _load() async {
    setState(() => _loadError = null);
    try {
      final settings = await GatewayApiService.fetchSettings();
      if (!mounted) return;
      setState(() => _apply(settings));
    } catch (e) {
      if (mounted) {
        setState(
            () => _loadError = e.toString().replaceFirst('Exception: ', ''));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _apply(Map<String, String> s) {
    for (final k in _textKeys) {
      _c[k]!.text = s[k] ?? '';
    }
    _qrImage = s['qr_image'] ?? '';
    _accountType = (s['bank_account_type'] ?? '').trim().toLowerCase();
  }

  Future<void> _pickQr() async {
    // Shared camera / gallery sheet; we toast ourselves after the size check.
    final image = await AppUpload.showImagePickerModal(
      context,
      title: 'Upload QR code',
      successMessage: null,
    );
    if (image == null || !mounted) return;

    final bytes = await image.readAsBytes();
    final name = image.name.toLowerCase();
    final type = name.endsWith('.png')
        ? 'png'
        : name.endsWith('.webp')
            ? 'webp'
            : 'jpeg';
    final dataUri = 'data:image/$type;base64,${base64Encode(bytes)}';
    if (dataUri.length > _maxQrBytes) {
      ToastService.show(
        title: 'Image too large',
        message: 'Please choose a smaller QR image.',
        type: ToastType.error,
      );
      return;
    }
    setState(() => _qrImage = dataUri);
    ToastService.show(
      title: 'QR image added',
      message: 'Tap "Save payment details" to publish it.',
      type: ToastType.success,
    );
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _saving = true);
    try {
      final saved = await GatewayApiService.saveSettings({
        for (final k in _textKeys) k: _c[k]!.text.trim(),
        'qr_image': _qrImage,
        'bank_account_type': _accountType,
      });
      if (!mounted) return;
      setState(() => _apply(saved));
      ToastService.show(
        title: 'Payment details saved',
        message: 'Your customers will see these when they pay online.',
        type: ToastType.success,
      );
    } catch (e) {
      ToastService.show(
        title: 'Could not save',
        message: e.toString().replaceFirst('Exception: ', ''),
        type: ToastType.error,
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  String _v(String key) => _c[key]!.text.trim();

  bool get _bankFilled =>
      _v('bank_account_name').isNotEmpty &&
      _v('bank_account_number').isNotEmpty &&
      _v('bank_ifsc').isNotEmpty;

  bool get _upiValid =>
      _v('upi_id').isNotEmpty && _validateUpi(_v('upi_id')) == null;

  /// UPI deep link for the preview QR, with the sample amount filled in.
  String get _previewUpiUri {
    final params = {
      'pa': _v('upi_id'),
      if (_v('payee_name').isNotEmpty) 'pn': _v('payee_name'),
      'am': _sampleAmount.toStringAsFixed(2),
      'cu': 'INR',
    };
    return 'upi://pay?${params.entries.map((e) => '${e.key}=${Uri.encodeComponent(e.value)}').join('&')}';
  }

  // ---- validators (same rules as backend PaymentDetails::clean) ----------

  String? _validateUpi(String? v) {
    final s = (v ?? '').trim();
    if (s.isEmpty) return null;
    return RegExp(r'^[A-Za-z0-9._-]{2,256}@[A-Za-z][A-Za-z0-9.]{1,64}$')
            .hasMatch(s)
        ? null
        : 'Enter a valid UPI ID, e.g. yourname@okhdfcbank';
  }

  // Name, number and IFSC go together — all three or none.
  String? _requiredWithBank(String key, String label) {
    final anyBank = _v('bank_account_name').isNotEmpty ||
        _v('bank_account_number').isNotEmpty ||
        _v('bank_ifsc').isNotEmpty;
    if (anyBank && _v(key).isEmpty) {
      return '$label is required for bank transfer';
    }
    return null;
  }

  String? _validateAccountNumber(String? v) {
    final s = (v ?? '').replaceAll(RegExp(r'\s+'), '');
    if (s.isEmpty) {
      return _requiredWithBank('bank_account_number', 'Account number');
    }
    return RegExp(r'^\d{9,18}$').hasMatch(s)
        ? null
        : 'Account number should be 9 to 18 digits';
  }

  String? _validateIfsc(String? v) {
    final s = (v ?? '').trim().toUpperCase();
    if (s.isEmpty) return _requiredWithBank('bank_ifsc', 'IFSC code');
    return RegExp(r'^[A-Z]{4}0[A-Z0-9]{6}$').hasMatch(s)
        ? null
        : 'Enter a valid 11-character IFSC code, e.g. HDFC0001234';
  }

  // ---- layout --------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return AppShell(
      currentRoute: AppRoutes.paymentGateway,
      title: 'Payment Gateway',
      body: _loading
          ? const AppLoader()
          : _loadError != null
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
                          MaxWidthBox(
                            maxWidth: 1100,
                            child: Form(key: _formKey, child: _content()),
                          ),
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
            Text(_loadError!,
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Row(
          children: [
            Icon(Icons.credit_card_outlined,
                color: AppColors.kTextDark, size: 24),
            SizedBox(width: 10),
            Flexible(
              child: Text('Payment Gateway',
                  style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w700,
                      color: AppColors.kTextDark)),
            ),
          ],
        ),
        const SizedBox(height: 4),
        const Text(
          'Where your customers pay their EMIs. Fill in any of the three — '
          'customers only see the ones you fill.',
          style:
              TextStyle(fontSize: 14, color: AppColors.kTextMuted, height: 1.4),
        ),
        const SizedBox(height: 20),
        ResponsiveColumns(
          minChildWidth: 400,
          spacing: 20,
          children: [_upiCard(), _qrCard()],
        ),
        const SizedBox(height: 20),
        _bankCard(),
        const SizedBox(height: 20),
        ResponsiveColumns(
          minChildWidth: 400,
          spacing: 20,
          children: [_saveCard(), _previewCard()],
        ),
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

  Widget _sectionTitle(IconData icon, String text) {
    return Row(
      children: [
        Icon(icon, size: 22, color: AppColors.kTextDark),
        const SizedBox(width: 10),
        Flexible(
          child: Text(text,
              style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  color: AppColors.kTextDark)),
        ),
      ],
    );
  }

  Widget _fieldLabel(String text) {
    return Padding(
      padding: const EdgeInsets.only(top: 16, bottom: 8),
      child: Text(text.toUpperCase(),
          style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: AppColors.kTextDark,
              letterSpacing: 0.4)),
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
      errorBorder: border(AppColors.kDanger),
      focusedErrorBorder: border(AppColors.kDanger, 1.5),
    );
  }

  /// A labelled text field for one of [_textKeys].
  Widget _field(
    String key, {
    required String label,
    required String hint,
    TextInputType? keyboardType,
    TextCapitalization capitalization = TextCapitalization.none,
    int maxLines = 1,
    String? Function(String?)? validator,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _fieldLabel(label),
        TextFormField(
          controller: _c[key],
          keyboardType: maxLines > 1 ? TextInputType.multiline : keyboardType,
          textCapitalization: capitalization,
          maxLines: maxLines,
          enabled: !_saving,
          validator: validator,
          style: const TextStyle(fontSize: 15, color: AppColors.kTextDark),
          decoration: _inputDecoration(hint),
        ),
      ],
    );
  }

  ButtonStyle _primaryStyle() => ElevatedButton.styleFrom(
        backgroundColor: AppColors.ink500,
        foregroundColor: AppColors.kSurface,
        disabledBackgroundColor: AppColors.ink300,
        disabledForegroundColor: AppColors.kSurface,
        elevation: 0,
        padding: const EdgeInsets.symmetric(horizontal: 22),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      );

  ButtonStyle _outlinedStyle(Color color) => OutlinedButton.styleFrom(
        foregroundColor: color,
        backgroundColor: AppColors.kSurface,
        side: const BorderSide(color: AppColors.kBorder),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      );

  // ---- UPI -----------------------------------------------------------------

  Widget _upiCard() {
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _sectionTitle(Icons.smartphone_outlined, 'UPI ID'),
          _field('upi_id',
              label: 'UPI ID',
              hint: 'yourname@okhdfcbank',
              keyboardType: TextInputType.emailAddress,
              validator: _validateUpi),
          const Padding(
            padding: EdgeInsets.only(top: 6, left: 4),
            child: Text('Also used to make a QR with the amount filled in',
                style: TextStyle(fontSize: 12, color: AppColors.kTextMuted)),
          ),
          _field('payee_name', label: 'Payee name', hint: 'Your business name'),
        ],
      ),
    );
  }

  // ---- QR ------------------------------------------------------------------

  Widget _qrImageWidget(double size) {
    final bytes = base64Decode(_qrImage.substring(_qrImage.indexOf(',') + 1));
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: Image.memory(bytes,
          width: size,
          height: size,
          fit: BoxFit.contain,
          gaplessPlayback: true),
    );
  }

  Widget _qrCard() {
    const size = 170.0;
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionTitle(Icons.qr_code_2_rounded, 'QR code'),
          const SizedBox(height: 16),
          _qrImage.isEmpty
              ? const CustomPaint(
                  painter: DashedBorderPainter(color: AppColors.kBorder),
                  child: SizedBox(
                    width: size,
                    height: size,
                    child: Center(
                      child: Text('No QR yet',
                          style: TextStyle(color: AppColors.kTextMuted)),
                    ),
                  ),
                )
              : Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: AppColors.kSurface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppColors.kBorder),
                  ),
                  child: _qrImageWidget(size - 20),
                ),
          const SizedBox(height: 14),
          const Text(
            'Upload your business QR from Google Pay, PhonePe, Paytm or your bank '
            '— or leave it empty and a QR is made from your UPI ID, with the '
            'amount already filled in.',
            style: TextStyle(
                fontSize: 14, color: AppColors.kTextDark, height: 1.45),
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              OutlinedButton.icon(
                onPressed: _saving ? null : _pickQr,
                icon: const Icon(Icons.upload_outlined, size: 20),
                label: Text(
                    _qrImage.isEmpty ? 'Upload QR image' : 'Replace QR image'),
                style: _outlinedStyle(AppColors.kTextDark),
              ),
              if (_qrImage.isNotEmpty)
                OutlinedButton.icon(
                  onPressed:
                      _saving ? null : () => setState(() => _qrImage = ''),
                  icon: const Icon(Icons.delete_outline, size: 20),
                  label: const Text('Remove'),
                  style: _outlinedStyle(AppColors.kDanger),
                ),
            ],
          ),
        ],
      ),
    );
  }

  // ---- bank ----------------------------------------------------------------

  Widget _bankCard() {
    // Two fields per row once the card is wide enough; stacked on phones.
    Widget pair(Widget a, Widget b) =>
        ResponsiveColumns(minChildWidth: 280, spacing: 16, children: [a, b]);

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _sectionTitle(Icons.account_balance_outlined, 'Bank account'),
          pair(
            _field('bank_account_name',
                label: 'Account holder name',
                hint: 'Your business name',
                validator: (_) => _requiredWithBank(
                    'bank_account_name', 'Account holder name')),
            _field('bank_account_number',
                label: 'Account number',
                hint: '50100123456789',
                keyboardType: TextInputType.number,
                validator: _validateAccountNumber),
          ),
          pair(
            _field('bank_ifsc',
                label: 'IFSC code',
                hint: 'HDFC0001234',
                capitalization: TextCapitalization.characters,
                validator: _validateIfsc),
            _field('bank_name', label: 'Bank name', hint: 'HDFC Bank'),
          ),
          pair(
            _field('bank_branch',
                label: 'Branch', hint: 'Coimbatore - RS Puram'),
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [_fieldLabel('Account type'), _accountTypeDropdown()],
            ),
          ),
        ],
      ),
    );
  }

  Widget _accountTypeDropdown() {
    // A value saved elsewhere that isn't in our list is kept, not dropped.
    final items = {
      '': '—',
      ..._accountTypes,
      if (!_accountTypes.containsKey(_accountType) && _accountType.isNotEmpty)
        _accountType: _accountType,
    };
    return DropdownButtonFormField<String>(
      initialValue: _accountType,
      isExpanded: true,
      decoration: _inputDecoration(''),
      dropdownColor: AppColors.kSurface,
      borderRadius: BorderRadius.circular(14),
      style: const TextStyle(fontSize: 15, color: AppColors.kTextDark),
      items: [
        for (final e in items.entries)
          DropdownMenuItem(value: e.key, child: Text(e.value)),
      ],
      onChanged: _saving ? null : (v) => setState(() => _accountType = v ?? ''),
    );
  }

  // ---- instructions + save -------------------------------------------------

  Widget _saveCard() {
    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _sectionTitle(Icons.notes_rounded, 'Instructions'),
          _field('instructions',
              label: 'Instructions (optional)',
              hint:
                  'e.g. Approved within 2 working hours. Call 98xxxxxx for help.',
              maxLines: 4),
          const SizedBox(height: 20),
          SizedBox(
            height: 50,
            child: ElevatedButton.icon(
              onPressed: _saving ? null : _save,
              icon: _saving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                          strokeWidth: 2.2, color: AppColors.kSurface))
                  : const Icon(Icons.save_outlined, size: 20),
              label: const Text('Save payment details'),
              style: _primaryStyle(),
            ),
          ),
        ],
      ),
    );
  }

  // ---- "what your customers see" ------------------------------------------

  Widget _previewCard() {
    final upi = _v('upi_id');
    final payee = _v('payee_name');
    final hasAny = upi.isNotEmpty || _qrImage.isNotEmpty || _bankFilled;

    return _card(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Row(
            children: [
              Icon(Icons.visibility_outlined,
                  size: 18, color: AppColors.kTextMuted),
              SizedBox(width: 8),
              Flexible(
                child: Text('WHAT YOUR CUSTOMERS SEE',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: AppColors.kTextMuted,
                        letterSpacing: 0.4)),
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (!hasAny)
            const Text('Add a UPI ID, QR or bank account to see the preview.',
                style: TextStyle(
                    fontSize: 15, color: AppColors.kTextDark, height: 1.4))
          else ...[
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
              decoration: BoxDecoration(
                color: AppColors.ink50,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: AppColors.ink200),
              ),
              child: const Row(
                children: [
                  Expanded(
                    child: Text('Amount to pay',
                        style:
                            TextStyle(fontSize: 15, color: AppColors.ink600)),
                  ),
                  Text('₹$_sampleAmount',
                      style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                          color: AppColors.ink600)),
                ],
              ),
            ),
            if (_qrImage.isNotEmpty || _upiValid) ...[
              const SizedBox(height: 14),
              Center(
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: AppColors.kSurface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: AppColors.kBorder),
                  ),
                  child: _qrImage.isNotEmpty
                      ? _qrImageWidget(150)
                      : QrImageView(
                          data: _previewUpiUri,
                          size: 150,
                          padding: EdgeInsets.zero,
                          backgroundColor: AppColors.kSurface,
                          eyeStyle: const QrEyeStyle(
                              eyeShape: QrEyeShape.square,
                              color: AppColors.ink950),
                          dataModuleStyle: const QrDataModuleStyle(
                              dataModuleShape: QrDataModuleShape.square,
                              color: AppColors.ink950),
                        ),
                ),
              ),
            ],
            if (payee.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text.rich(
                TextSpan(
                  text: 'Paying: ',
                  style: const TextStyle(
                      fontSize: 13, color: AppColors.kTextMuted),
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
            if (upi.isNotEmpty) _previewRow('UPI ID', upi),
            if (_bankFilled) ...[
              const SizedBox(height: 12),
              const Text('Bank transfer',
                  style: TextStyle(
                      fontWeight: FontWeight.w700, color: AppColors.kTextDark)),
              _previewRow('Name', _v('bank_account_name')),
              _previewRow('Account no.', _v('bank_account_number')),
              _previewRow('IFSC', _v('bank_ifsc').toUpperCase()),
              if (_v('bank_name').isNotEmpty)
                _previewRow(
                    'Bank',
                    [_v('bank_name'), _v('bank_branch')]
                        .where((s) => s.isNotEmpty)
                        .join(' · ')),
              if (_accountTypes[_accountType] != null)
                _previewRow('Type', _accountTypes[_accountType]!),
            ],
            if (_v('instructions').isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(_v('instructions'),
                  style: const TextStyle(
                      fontSize: 13, color: AppColors.kTextMuted, height: 1.4)),
            ],
          ],
          const SizedBox(height: 14),
          const Text('Preview uses ₹$_sampleAmount as a sample amount.',
              style: TextStyle(fontSize: 12, color: AppColors.kTextMuted)),
        ],
      ),
    );
  }

  Widget _previewRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 100,
            child: Text(label,
                style:
                    const TextStyle(fontSize: 13, color: AppColors.kTextMuted)),
          ),
          Expanded(
            child: SelectableText(value,
                style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: AppColors.kTextDark)),
          ),
        ],
      ),
    );
  }
}
