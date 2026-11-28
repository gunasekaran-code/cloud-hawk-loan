import 'dart:ui';
import 'package:flutter/material.dart';
import '../theme/app_theme.dart';

/// The soft coloured orbs behind every AppShell page — the background first
/// drawn on the admin dashboard, now shared so each screen sits on it.
///
/// Cards placed over it use [AppColors.kGlass], a translucent white, so the
/// colour of the orbs shows faintly through them.
class GlassBackground extends StatelessWidget {
  final Widget child;
  const GlassBackground({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned.fill(
          child: ColoredBox(color: Theme.of(context).scaffoldBackgroundColor),
        ),
        Positioned(
            top: -60,
            left: -40,
            child: _orb(220, AppColors.gold200.withValues(alpha: 0.35))),
        Positioned(
            top: 220,
            right: -60,
            child: _orb(200, AppColors.gold200.withValues(alpha: 0.28))),
        Positioned(
            bottom: 100,
            left: -50,
            child: _orb(240, AppColors.gold200.withValues(alpha: 0.22))),
        Positioned(
            bottom: -40,
            right: -30,
            child: _orb(180, AppColors.kInfo.withValues(alpha: 0.22))),
        Positioned.fill(child: child),
      ],
    );
  }

  static Widget _orb(double size, Color color) {
    return IgnorePointer(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: RadialGradient(colors: [color, color.withValues(alpha: 0)]),
        ),
      ),
    );
  }
}

/// A frosted-glass card: blurs what is behind it and lays translucent white
/// over the top, with a light white edge.
class GlassCard extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;
  final double radius;
  final double blur;
  final double opacity;

  const GlassCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(16),
    this.radius = 24,
    this.blur = 18,
    this.opacity = 0.55,
  });

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur),
        child: Container(
          width: double.infinity,
          padding: padding,
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: opacity),
            borderRadius: BorderRadius.circular(radius),
            border: Border.all(color: AppColors.kGlassBorder, width: 1.2),
          ),
          child: child,
        ),
      ),
    );
  }
}
