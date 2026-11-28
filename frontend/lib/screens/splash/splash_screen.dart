import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../routes/app_routes.dart';
import '../../theme/app_theme.dart';
import '../../services/session_service.dart';
import '../../widgets/app_update_dialog.dart';

class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> with TickerProviderStateMixin {
  // Phase 1: Entrance animation (fade and gentle slide up)
  late final AnimationController _entranceController;
  late final Animation<double> _fadeAnimation;
  late final Animation<Offset> _slideAnimation;

  // Phase 2: Continuous ambient breathing (subtle scale up/down)
  late final AnimationController _breatheController;
  late final Animation<double> _scaleAnimation;

  // Phase 3: Continuous slow-moving background orbs & frame rotation
  late final AnimationController _ambientController;

  bool _exiting = false;
  bool _started = false;

  // Pre-load the logo to prevent pop-in
  static const ImageProvider _logoImage = ResizeImage(
    AssetImage('assets/images/logo.png'),
    width: 512,
  );

  // Store version check
  late final Future<bool> _updateCheck = AppUpdateChecker.isUpdateAvailable();

  @override
  void initState() {
    super.initState();

    // Entrance Setup
    _entranceController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    );

    _fadeAnimation = CurvedAnimation(
      parent: _entranceController,
      curve: const Interval(0.0, 1.0, curve: Curves.easeOut),
    );

    _slideAnimation = Tween<Offset>(
      begin: const Offset(0, 0.15),
      end: Offset.zero,
    ).animate(
      CurvedAnimation(
        parent: _entranceController,
        curve: const Interval(0.0, 1.0, curve: Curves.easeOutCubic),
      ),
    );

    // Breathing Setup (Subtle pulse on the logo)
    _breatheController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2500),
    )..repeat(reverse: true);

    _scaleAnimation = Tween<double>(begin: 1.0, end: 1.04).animate(
      CurvedAnimation(
        parent: _breatheController,
        curve: Curves.easeInOutSine,
      ),
    );

    // Background Ambient & Frame Rotation Setup
    _ambientController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 12),
    )..repeat();

    // Start store check immediately
    _updateCheck;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;

    precacheImage(_logoImage, context).whenComplete(() {
      if (!mounted) return;
      _entranceController.forward();
      _scheduleSequence();
    });
  }

  Future<void> _scheduleSequence() async {
    // Wait for intro to finish and let it breathe for a moment
    await Future.delayed(const Duration(milliseconds: 2500));
    if (!mounted) return;

    // A newer version on the store blocks the app until the user updates.
    if (await _updateCheck) {
      if (!mounted) return;
      await AppUpdateChecker.showUpdateDialog(context);
      return;
    }
    if (!mounted) return;

    // Trigger smooth exit transition
    setState(() => _exiting = true);
    await Future.delayed(const Duration(milliseconds: 500));
    if (!mounted) return;

    final user = SessionService.instance.currentUser;
    final nextRoute = user == null ? AppRoutes.login : AppRoutes.dashboard;
    Navigator.of(context).pushReplacementNamed(nextRoute);
  }

  @override
  void dispose() {
    _entranceController.dispose();
    _breatheController.dispose();
    _ambientController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: AnimatedOpacity(
        opacity: _exiting ? 0.0 : 1.0,
        duration: const Duration(milliseconds: 500),
        curve: Curves.easeInOut,
        child: Scaffold(
          // Deep ink backdrop from your AppColors theme
          backgroundColor: AppColors.ink950, 
          body: LayoutBuilder(
            builder: (context, constraints) {
              final w = constraints.maxWidth;
              final h = constraints.maxHeight;
              final scale = (math.min(w, h) / 390).clamp(0.8, 1.5).toDouble();

              return Stack(
                fit: StackFit.expand,
                children: [
                  // --- Layer 1: Ambient Floating Orbs ---
                  AnimatedBuilder(
                    animation: _ambientController,
                    builder: (context, _) {
                      return CustomPaint(
                        painter: _AmbientGlowPainter(
                          progress: _ambientController.value,
                        ),
                      );
                    },
                  ),

                  // --- Layer 2: Main Content ---
                  SafeArea(
                    child: Center(
                      child: SlideTransition(
                        position: _slideAnimation,
                        child: FadeTransition(
                          opacity: _fadeAnimation,
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const Spacer(flex: 5),
                              _buildLogoBlock(scale),
                              const Spacer(flex: 4),
                              _buildSleekLoader(scale),
                              SizedBox(height: 40 * scale),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildLogoBlock(double scale) {
    final frameSize = 130 * scale; 
    final logoSize = 120 * scale; 

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Breathing Logo with Rotating Frame
        AnimatedBuilder(
          animation: Listenable.merge([_scaleAnimation, _ambientController]),
          builder: (context, child) {
            return Transform.scale(
              scale: _scaleAnimation.value,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  // Rotating Stylish Frame
                  Transform.rotate(
                    angle: _ambientController.value * 2 * math.pi,
                    child: Container(
                      width: frameSize,
                      height: frameSize,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: SweepGradient(
                          colors: [
                            AppColors.kGoldLight,
                            AppColors.kGold.withValues(alpha: 0.1),
                            AppColors.kGoldDark,
                            AppColors.kGoldLight,
                          ],
                          stops: const [0.0, 0.4, 0.8, 1.0],
                        ),
                        boxShadow: [
                          BoxShadow(
                            color: AppColors.kGold.withValues(alpha: 0.3),
                            blurRadius: 20,
                            spreadRadius: 2,
                          ),
                        ],
                      ),
                    ),
                  ),
                  
                  // Inner White Logo Container
                  Container(
                    width: logoSize,
                    height: logoSize,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Colors.white,
                      border: Border.all(
                        color: AppColors.ink950.withValues(alpha: 0.1),
                        width: 2,
                      ),
                    ),
                    child: ClipOval(
                      child: Padding(
                        padding: EdgeInsets.all(logoSize * 0.18),
                        child: const Image(
                          image: _logoImage,
                          fit: BoxFit.contain,
                          filterQuality: FilterQuality.high,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        ),
        
        SizedBox(height: 32 * scale),
        
        // App Title using brand colors
        Text(
          'CLOUD HAWK',
          style: TextStyle(
            fontSize: 26 * scale,
            fontWeight: FontWeight.w800,
            letterSpacing: 6.0 * scale,
            color: AppColors.kTextOnDark,
          ),
        ),
        
        SizedBox(height: 12 * scale),
        
        // Subtitle / Tagline
        Text(
          'LOAN & CHIT MANAGEMENT',
          style: TextStyle(
            fontSize: 10 * scale,
            fontWeight: FontWeight.w600,
            letterSpacing: 3.0 * scale,
            color: AppColors.kTextOnDarkMuted,
          ),
        ),
      ],
    );
  }

  Widget _buildSleekLoader(double scale) {
    return Column(
      children: [
        // A modern, expanding gradient line using your gold accent
        SizedBox(
          width: 140 * scale,
          height: 2,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: const LinearProgressIndicator(
              backgroundColor: Colors.transparent,
              valueColor: AlwaysStoppedAnimation<Color>(AppColors.kGold), 
            ),
          ),
        ),
        SizedBox(height: 16 * scale),
        Text(
          'Initializing Secure Workspace...',
          style: TextStyle(
            fontSize: 11 * scale,
            color: AppColors.kTextOnDarkMuted,
            letterSpacing: 0.5,
          ),
        ),
      ],
    );
  }
}

/// Paints softly moving, highly blurred shapes in the background to create 
/// a modern, premium "glass/aurora" effect using the Cloud Hawk palette.
class _AmbientGlowPainter extends CustomPainter {
  _AmbientGlowPainter({required this.progress});

  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    
    // Orbital path math
    final angle1 = progress * 2 * math.pi;
    final angle2 = (progress + 0.33) * 2 * math.pi;
    
    // Smoothly orbit around the center
    final pos1 = center + Offset(math.cos(angle1) * 80, math.sin(angle1) * 60);
    final pos2 = center + Offset(math.sin(angle2) * -70, math.cos(angle2) * 90);

    // Highly blurred, large glowing orbs
    final blur = MaskFilter.blur(BlurStyle.normal, size.width * 0.3);

    // First Glow: Deep rich blue from the logo/theme
    canvas.drawCircle(
      pos1,
      size.width * 0.4,
      Paint()
        ..color = AppColors.ink600.withValues(alpha: 0.25)
        ..maskFilter = blur,
    );

    // Second Glow: Lighter blue accent from the theme
    canvas.drawCircle(
      pos2,
      size.width * 0.35,
      Paint()
        ..color = AppColors.ink400.withValues(alpha: 0.20)
        ..maskFilter = blur,
    );
  }

  @override
  bool shouldRepaint(covariant _AmbientGlowPainter old) => old.progress != progress;
}