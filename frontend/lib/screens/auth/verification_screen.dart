import 'dart:async';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../services/auth_api_service.dart';
import '../../theme/app_theme.dart';
import 'login_screen.dart';

class VerificationScreen extends StatefulWidget {
  final String email;

  /// Used to sign the new admin in right after the account is created.
  final String password;

  /// Seconds before the backend accepts a resend.
  final int resendIn;

  /// Only returned by a local backend without SMTP (app_debug).
  final String? devCode;

  const VerificationScreen({
    super.key,
    required this.email,
    required this.password,
    this.resendIn = 60,
    this.devCode,
  });

  @override
  State<VerificationScreen> createState() => _VerificationScreenState();
}

class _VerificationScreenState extends State<VerificationScreen> {
  final _formKey = GlobalKey<FormState>();
  final _codeController = TextEditingController();
  
  bool _loading = false;
  String? _error;
  
  // Timer State
  Timer? _timer;
  int _resendSeconds = 0;

  @override
  void initState() {
    super.initState();
    _startTimer(widget.resendIn);
    if (widget.devCode != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _showDevCode(widget.devCode!));
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _codeController.dispose();
    super.dispose();
  }

  void _startTimer(int seconds) {
    setState(() => _resendSeconds = seconds);
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
      } else if (_resendSeconds > 0) {
        setState(() => _resendSeconds--);
      } else {
        timer.cancel();
      }
    });
  }

  void _showDevCode(String code) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Email not configured on server. Dev code: $code'),
        backgroundColor: AppColors.ink600,
        duration: const Duration(seconds: 10),
      ),
    );
  }

  Future<void> _resendCode() async {
    if (_resendSeconds > 0) return;

    try {
      final data = await AuthApiService.instance
          .resendRegistrationCode(email: widget.email);
      if (!mounted) return;
      _startTimer((data['resend_in'] as num?)?.toInt() ?? widget.resendIn);
      setState(() => _error = null);
      final devCode = data['dev_code']?.toString();
      if (devCode != null) {
        _showDevCode(devCode);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Verification code resent successfully.'),
            backgroundColor: AppColors.ink600,
          ),
        );
      }
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not resend the code. Please try again.');
    }
  }

  Future<void> _submit() async {
    if (_loading) return;
    if (!_formKey.currentState!.validate()) return;

    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      // Creates the company with this person as its admin (7-day trial).
      await AuthApiService.instance.verifyRegistration(
        email: widget.email,
        code: _codeController.text.trim(),
      );
    } on ApiException catch (e) {
      if (mounted) setState(() { _error = e.message; _loading = false; });
      return;
    } catch (_) {
      if (mounted) setState(() { _error = 'Invalid code. Please try again.'; _loading = false; });
      return;
    }

    // Account exists now — sign straight in with the same credentials.
    try {
      final home = await signInAndStartSession(
        identifier: widget.email,
        password: widget.password,
      );
      if (!mounted) return;
      Navigator.of(context).pushNamedAndRemoveUntil(home, (route) => false);
    } catch (_) {
      if (!mounted) return;
      // Sign-up succeeded; only the automatic sign-in failed.
      final messenger = ScaffoldMessenger.of(context);
      Navigator.of(context).popUntil((route) => route.isFirst);
      messenger.showSnackBar(
        const SnackBar(
          content: Text('Account created! Please sign in with your email and password.'),
          backgroundColor: AppColors.ink600,
        ),
      );
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppTheme.withAppleFont(context, _buildScaffold(context));
  }

  Widget _buildScaffold(BuildContext context) {
    return Scaffold(
      body: Container(
        width: double.infinity,
        height: double.infinity,
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              AppColors.ink300,
              Color(0xFFFCFCFC),
              Colors.white,
              AppColors.ink50,
              AppColors.ink300,
            ],
            stops: [0.0, 0.3, 0.5, 0.8, 1.0],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 390),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(36),
                  child: BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 36),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.75),
                        borderRadius: BorderRadius.circular(36),
                        border: Border.all(
                          color: Colors.white.withValues(alpha: 0.9),
                          width: 1.5,
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.05),
                            blurRadius: 30,
                            offset: const Offset(0, 10),
                          ),
                        ],
                      ),
                      child: Form(
                        key: _formKey,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // "Change details" Back Button
                            Align(
                              alignment: Alignment.centerLeft,
                              child: TextButton.icon(
                                onPressed: () => Navigator.pop(context),
                                icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 14),
                                label: const Text('Change details'),
                                style: TextButton.styleFrom(
                                  foregroundColor: AppColors.ink600,
                                  padding: EdgeInsets.zero,
                                  minimumSize: Size.zero,
                                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                  textStyle: const TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 24),

                            // Header
                            const Text(
                              'Verify your email',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 26,
                                fontWeight: FontWeight.w700,
                                color: AppColors.kTextDark,
                                letterSpacing: -0.5,
                              ),
                            ),
                            const SizedBox(height: 12),
                            
                            // Subtitle
                            Text(
                              'Enter the 6-digit code sent to ${widget.email}. It expires in 10 minutes.',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w400,
                                color: AppColors.kTextMuted,
                                height: 1.4,
                              ),
                            ),
                            const SizedBox(height: 32),

                            // Error Banner
                            if (_error != null) ...[
                              Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: AppColors.kDanger.withValues(alpha: 0.08),
                                  borderRadius: BorderRadius.circular(16),
                                  border: Border.all(
                                    color: AppColors.kDanger.withValues(alpha: 0.2),
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    const Icon(
                                      Icons.error_outline_rounded,
                                      color: AppColors.kDanger,
                                      size: 18,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        _error!,
                                        style: const TextStyle(
                                          color: AppColors.kDanger,
                                          fontSize: 13,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 20),
                            ],

                            // Verification Code Input Field
                            TextFormField(
                              controller: _codeController,
                              keyboardType: TextInputType.number,
                              textAlign: TextAlign.center,
                              maxLength: 6,
                              inputFormatters: [
                                FilteringTextInputFormatter.digitsOnly,
                              ],
                              style: const TextStyle(
                                fontSize: 24, // Larger font for OTP
                                color: AppColors.kTextDark,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 8.0, // Spaces out the digits
                              ),
                              decoration: InputDecoration(
                                counterText: '', // Hides the max length counter
                                hintText: '------',
                                hintStyle: TextStyle(
                                  color: AppColors.kTextMuted.withValues(alpha: 0.4),
                                  letterSpacing: 8.0,
                                ),
                                filled: true,
                                fillColor: Colors.white.withValues(alpha: 0.85),
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 20,
                                  vertical: 20,
                                ),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(20),
                                  borderSide: BorderSide.none,
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(20),
                                  borderSide: BorderSide(
                                    color: Colors.black.withValues(alpha: 0.04),
                                    width: 1,
                                  ),
                                ),
                                focusedBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(20),
                                  borderSide: const BorderSide(
                                    color: AppColors.ink500,
                                    width: 1.5,
                                  ),
                                ),
                                errorBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(20),
                                  borderSide: const BorderSide(
                                    color: AppColors.kDanger,
                                    width: 1,
                                  ),
                                ),
                                focusedErrorBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(20),
                                  borderSide: const BorderSide(
                                    color: AppColors.kDanger,
                                    width: 1.5,
                                  ),
                                ),
                              ),
                              validator: (v) {
                                if (v == null || v.length < 6) {
                                  return 'Please enter the 6-digit code';
                                }
                                return null;
                              },
                              onChanged: (v) {
                                // Auto-submit when 6 digits are typed
                                if (v.length == 6) {
                                  FocusScope.of(context).unfocus();
                                  _submit();
                                }
                              },
                            ),
                            const SizedBox(height: 32),

                            // Verify & Create Account Button
                            SizedBox(
                              height: 54,
                              child: ElevatedButton(
                                onPressed: _loading ? null : _submit,
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: AppColors.ink600,
                                  foregroundColor: Colors.white,
                                  elevation: 0,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(20),
                                  ),
                                ),
                                child: _loading
                                    ? const SizedBox(
                                        height: 22,
                                        width: 22,
                                        child: CircularProgressIndicator(
                                          color: Colors.white,
                                          strokeWidth: 2.5,
                                        ),
                                      )
                                    : const Text(
                                        'Verify & create account',
                                        style: TextStyle(
                                          fontSize: 15,
                                          fontWeight: FontWeight.bold,
                                          letterSpacing: 0.5,
                                        ),
                                      ),
                              ),
                            ),
                            const SizedBox(height: 24),

                            // Resend Code Link
                            Center(
                              child: GestureDetector(
                                onTap: _resendSeconds == 0 && !_loading ? _resendCode : null,
                                child: Text(
                                  _resendSeconds > 0 
                                      ? 'Resend code in ${_resendSeconds}s' 
                                      : 'Resend code',
                                  style: TextStyle(
                                    color: _resendSeconds > 0 
                                        ? AppColors.kTextMuted 
                                        : AppColors.ink700,
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}