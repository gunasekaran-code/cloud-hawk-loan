import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Shared breakpoints for phone, tablet and web layouts.
///
/// Widths are logical pixels of the space a widget actually gets (use
/// [LayoutBuilder] constraints where possible), not the physical screen.
class Breakpoints {
  Breakpoints._();

  /// Below this: phones.
  static const double tablet = 600;

  /// At or above this: laptops and desktop browsers. The app shell switches
  /// from drawer + bottom bar to a permanent sidebar here.
  static const double desktop = 1024;

  /// Page content never grows wider than this; extra space becomes margin.
  static const double maxContentWidth = 1400;
}

enum ScreenSize { mobile, tablet, desktop }

extension ResponsiveWidth on double {
  ScreenSize get screenSize {
    if (this >= Breakpoints.desktop) return ScreenSize.desktop;
    if (this >= Breakpoints.tablet) return ScreenSize.tablet;
    return ScreenSize.mobile;
  }
}

extension ResponsiveContext on BuildContext {
  double get screenWidth => MediaQuery.sizeOf(this).width;
  ScreenSize get screenSize => screenWidth.screenSize;
  bool get isMobile => screenSize == ScreenSize.mobile;
  bool get isTablet => screenSize == ScreenSize.tablet;
  bool get isDesktop => screenSize == ScreenSize.desktop;
}

/// Picks a value for the current [ScreenSize]; [tablet] falls back to
/// [mobile] and [desktop] falls back to [tablet].
T responsiveValue<T>(
  BuildContext context, {
  required T mobile,
  T? tablet,
  T? desktop,
}) {
  switch (context.screenSize) {
    case ScreenSize.desktop:
      return desktop ?? tablet ?? mobile;
    case ScreenSize.tablet:
      return tablet ?? mobile;
    case ScreenSize.mobile:
      return mobile;
  }
}

/// Keeps [child] at most [maxWidth] wide and centred, while still handing
/// it tight width constraints — unlike [Center]/[ConstrainedBox], a child
/// that would rather be narrow still fills the available width.
class MaxWidthBox extends StatelessWidget {
  const MaxWidthBox({
    super.key,
    required this.child,
    this.maxWidth = Breakpoints.maxContentWidth,
  });

  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final gutter = constraints.hasBoundedWidth
          ? math.max(0.0, (constraints.maxWidth - maxWidth) / 2)
          : 0.0;
      if (gutter == 0) return child;
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: gutter),
        child: child,
      );
    });
  }
}

/// Places [children] side by side when every one of them can be at least
/// [minChildWidth] wide, and stacks them vertically otherwise — e.g. two
/// dashboard cards next to each other on web, one under the other on phones.
class ResponsiveColumns extends StatelessWidget {
  const ResponsiveColumns({
    super.key,
    required this.children,
    this.minChildWidth = 420,
    this.spacing = 16,
  });

  final List<Widget> children;
  final double minChildWidth;
  final double spacing;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final needed =
          children.length * minChildWidth + (children.length - 1) * spacing;
      if (constraints.maxWidth < needed) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0) SizedBox(height: spacing),
              children[i],
            ],
          ],
        );
      }
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) SizedBox(width: spacing),
            Expanded(child: children[i]),
          ],
        ],
      );
    });
  }
}
