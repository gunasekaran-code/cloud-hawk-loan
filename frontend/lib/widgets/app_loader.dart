import 'dart:math' as math;
import 'package:flutter/material.dart';
import '../theme/app_theme.dart';

/// The app-wide loading indicator: the Cloud Hawk logo held in a white disc,
/// circled by a sweeping blue ring and a slower counter-rotating inner ring.
///
/// It centres itself, so it drops in wherever a page used
/// `Center(child: CircularProgressIndicator())`. It sizes itself to the
/// device — larger on a tablet than a phone — unless [size] is given.
/// Small spinners inside buttons are a different job; keep those as
/// `CircularProgressIndicator`.
class AppLoader extends StatefulWidget {
  /// Diameter of the outer ring. Null picks one for the screen size.
  final double? size;

  /// Optional line shown under the loader, e.g. "Loading customers…".
  final String? message;

  const AppLoader({super.key, this.size, this.message});

  static const String logoAsset = 'assets/images/logo_app_icon.png';

  /// 84 on a phone, 112 on a tablet (shortest side ≥ 600).
  static double sizeFor(BuildContext context) {
    final shortest = MediaQuery.sizeOf(context).shortestSide;
    return shortest >= 600 ? 112 : 84;
  }

  /// Shows the loader over the current screen and blocks taps until the
  /// returned route is popped (`Navigator.of(context, rootNavigator: true).pop()`).
  static Future<void> showBlocking(BuildContext context, {String? message}) {
    return showDialog<void>(
      context: context,
      barrierDismissible: false,
      barrierColor: AppColors.ink900.withValues(alpha: 0.25),
      builder: (_) => PopScope(
        canPop: false,
        child: AppLoader(message: message),
      ),
    );
  }

  @override
  State<AppLoader> createState() => _AppLoaderState();
}

class _AppLoaderState extends State<AppLoader>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2400),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = widget.size ?? AppLoader.sizeFor(context);
    final stroke = math.max(3.0, size * 0.055);
    final discSize = size - stroke * 4.2;
    final dpr = MediaQuery.devicePixelRatioOf(context);

    final loader = SizedBox(
      width: size,
      height: size,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, child) {
          final t = _controller.value;
          // The disc breathes twice per turn of the outer ring.
          final pulse = 0.96 + 0.04 * math.sin(t * 4 * math.pi);
          return Stack(
            alignment: Alignment.center,
            children: [
              // Soft blue halo.
              Container(
                width: size,
                height: size,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(colors: [
                    AppColors.ink400.withValues(alpha: 0.22),
                    AppColors.ink400.withValues(alpha: 0),
                  ]),
                ),
              ),
              // Outer ring: a full turn per cycle.
              Transform.rotate(
                angle: t * 2 * math.pi * 2,
                child: CustomPaint(
                  size: Size.square(size),
                  painter: _RingPainter(
                    stroke: stroke,
                    sweep: math.pi * 1.35,
                    colors: const [AppColors.ink300, AppColors.ink600],
                    inset: 0,
                  ),
                ),
              ),
              // Inner ring: slower, the other way.
              Transform.rotate(
                angle: -t * 2 * math.pi,
                child: CustomPaint(
                  size: Size.square(size),
                  painter: _RingPainter(
                    stroke: stroke * 0.55,
                    sweep: math.pi * 0.8,
                    colors: const [AppColors.ink200, AppColors.kInfo],
                    inset: stroke * 1.6,
                  ),
                ),
              ),
              Transform.scale(scale: pulse, child: child),
            ],
          );
        },
        child: Container(
          width: discSize,
          height: discSize,
          padding: EdgeInsets.all(discSize * 0.06),
          decoration: BoxDecoration(
            color: Colors.white,
            shape: BoxShape.circle,
            border: Border.all(color: AppColors.ink100, width: 1),
            boxShadow: [
              BoxShadow(
                color: AppColors.ink600.withValues(alpha: 0.18),
                blurRadius: size * 0.18,
                offset: Offset(0, size * 0.04),
              ),
            ],
          ),
          // The logo asset is a white square; clip it to the disc so its
          // corners don't show over the shadow.
          child: ClipOval(
            child: Image.asset(
              AppLoader.logoAsset,
              fit: BoxFit.contain,
              // The asset is 1024px; decode it at the size it is drawn.
              cacheWidth: (discSize * dpr).round(),
              filterQuality: FilterQuality.medium,
              errorBuilder: (_, __, ___) => const Icon(
                Icons.account_balance_rounded,
                color: AppColors.ink600,
              ),
            ),
          ),
        ),
      ),
    );

    return Center(
      child: Semantics(
        label: widget.message ?? 'Loading',
        liveRegion: true,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            loader,
            if (widget.message != null) ...[
              SizedBox(height: size * 0.2),
              Text(
                widget.message!,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: size >= 100 ? 15 : 13,
                  fontWeight: FontWeight.w600,
                  color: AppColors.kTextMuted,
                  decoration: TextDecoration.none,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// One arc of the loader: fades in from its tail to a solid, round-capped
/// head.
class _RingPainter extends CustomPainter {
  final double stroke;
  final double sweep;
  final List<Color> colors;
  final double inset;

  const _RingPainter({
    required this.stroke,
    required this.sweep,
    required this.colors,
    required this.inset,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final arcRect = rect.deflate(stroke / 2 + inset);

    // Faint full track under the arc.
    canvas.drawOval(
      arcRect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = stroke
        ..color = colors.first.withValues(alpha: 0.18),
    );

    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke
      ..strokeCap = StrokeCap.round
      ..shader = SweepGradient(
        startAngle: 0,
        endAngle: sweep,
        colors: [colors.first.withValues(alpha: 0), ...colors],
        stops: const [0, 0.35, 1],
      ).createShader(arcRect);
    // Start just past 0 so the tail's round cap stays inside the gradient's
    // transparent end; below 0 the sweep clamps to its solid colour and the
    // cap would show as a dot.
    final capAngle = (stroke / 2) / (arcRect.width / 2);
    canvas.drawArc(arcRect, capAngle, sweep - capAngle, false, paint);
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.stroke != stroke ||
      old.sweep != sweep ||
      old.inset != inset ||
      old.colors != colors;
}
