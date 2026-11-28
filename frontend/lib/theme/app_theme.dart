import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

/// FinCollect design tokens — Cloud Hawk palette.
/// Gold-on-blue fintech identity: metallic gold accent, rich blue ink.
class AppColors {
  AppColors._();

  // ---------------------------------------------------------------------
  // BRAND — GOLD RAMP (buttons, active nav, accents, highlights)
  // ---------------------------------------------------------------------
static const Color gold50 = Color(0xFFFEF8F0);
  static const Color gold100 = Color(0xFFFDF0DB);
  static const Color gold200 = Color(0xFFF9DCA8);
  static const Color gold300 = Color(0xFFF5C470);
  static const Color gold400 = Color(0xFFF1A83E);
  static const Color gold500 = Color(0xFFEF9630);
  static const Color gold600 = Color(0xFFDE7D24);
  static const Color gold700 = Color(0xFFBA5F1E);
  static const Color gold800 = Color(0xFF964B1D);
  static const Color gold900 = Color(0xFF783D1B);
  static const Color gold950 = Color(0xFF431F0A);

  // ---------------------------------------------------------------------
  // INK — BLUE RAMP (text, surfaces, borders, dark panels) - Updated to Image Blue
  // ---------------------------------------------------------------------
  static const Color ink50 = Color(0xFFF4F7FD);
  static const Color ink100 = Color(0xFFE3EAFB);
  static const Color ink200 = Color(0xFFC8D4F8);
  static const Color ink300 = Color(0xFFA4B6F0);
  static const Color ink400 = Color(0xFF738AE0);
  static const Color ink500 = Color(0xFF4663C2);
  static const Color ink600 = Color(0xFF2C4596);
  static const Color ink700 = Color(0xFF213470);
  static const Color ink800 = Color(0xFF1D2E68);
  static const Color ink900 = Color(0xFF152250);
  static const Color ink950 = Color(0xFF0C1433);

  // ---------------------------------------------------------------------
  // SEMANTIC / STATUS — kept separate from the gold accent
  // ---------------------------------------------------------------------
  static const Color emerald = Color(0xFF10B981); // Paid · success
  static const Color rose = Color(0xFFF43F5E); // Overdue · error
  static const Color amber = Color(0xFFF59E0B); // Partial · pending
  static const Color violet = Color(0xFF8B5CF6); // Chit · feature
  static const Color cyan = Color(0xFF06B6D4); // Info · feature

  // ---------------------------------------------------------------------
  // SEMANTIC ALIASES — how it maps onto the app's existing token names
  // ---------------------------------------------------------------------
  static const Color kGold = gold600;
  static const Color kGoldDark = gold700;
  static const Color kGoldLight = gold300;

  static const Color kBackground = ink50;
  static const Color kSurface = Color(0xFFFFFFFF);
  static const Color kBorder = ink200;

  // Frosted-glass card surface, as on the admin dashboard: translucent white
  // over the coloured background orbs every AppShell page draws.
  static const Color kGlass = Color(0x8CFFFFFF); // white, 55%
  static const Color kGlassBorder = Color(0xA6FFFFFF); // white, 65%

  // Swapped kTextDark to use the strong blue (ink700) matching the headers in the image
  static const Color kTextDark = ink700; 
  static const Color kTextMuted = ink500;

  static const Color kSuccess = Color(0xFF16A34A);
  static const Color kWarning = Color(0xFFD97706);
  static const Color kDanger = Color(0xFFDC2626);
  static const Color kInfo = Color(0xFF2563EB);

  // Dark-panel tokens (sidebars, headers, chart cards, etc.)
  static const Color kPanelDark = ink900;
  static const Color kPanelDarkAlt = ink800;
  static const Color kPanelDarkBorder = ink700;
  static const Color kTextOnDark = ink50;
  static const Color kTextOnDarkMuted = ink300;
}

class AppTheme {
  AppTheme._();

  static const String fontFamily = 'PlusJakartaSans';
  static const List<String> fontFamilyFallback = ['Inter', 'system-ui'];

  static const String monoFontFamily = 'RobotoMono';
  static const List<String> monoFontFamilyFallback = ['SFMono-Regular', 'monospace'];

  static const String appleTextFontFamily = '.SF Pro Text';
  static const String appleDisplayFontFamily = '.SF Pro Display';

  static bool get isApplePlatform =>
      !kIsWeb && (Platform.isIOS || Platform.isMacOS);

  static Widget withAppleFont(BuildContext context, Widget child) {
    if (!isApplePlatform) return child;
    final theme = Theme.of(context);
    return Theme(
      data: theme.copyWith(
        textTheme: theme.textTheme.apply(fontFamily: appleTextFontFamily),
        primaryTextTheme:
            theme.primaryTextTheme.apply(fontFamily: appleTextFontFamily),
      ),
      child: child,
    );
  }

  static ThemeData get light {
    return ThemeData(
      useMaterial3: true,
      scaffoldBackgroundColor: AppColors.kBackground,
      fontFamily: fontFamily,
      colorScheme: ColorScheme.fromSeed(
        seedColor: AppColors.kGold,
        primary: AppColors.kGold,
        secondary: AppColors.kGoldDark,
        surface: AppColors.kSurface,
        error: AppColors.kDanger,
        brightness: Brightness.light,
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: AppColors.kSurface,
        foregroundColor: AppColors.kTextDark,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        iconTheme: IconThemeData(color: AppColors.kTextDark),
      ),
      textTheme: const TextTheme(
        bodyLarge: TextStyle(color: AppColors.kTextDark),
        bodyMedium: TextStyle(color: AppColors.kTextDark),
        bodySmall: TextStyle(color: AppColors.kTextMuted),
      ).apply(fontFamily: fontFamily),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: AppColors.kGold,
          foregroundColor: Colors.white,
          elevation: 0,
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: AppColors.kTextDark,
          side: const BorderSide(color: AppColors.kBorder),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AppColors.kSurface,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppColors.kBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppColors.kBorder),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppColors.kGold, width: 1.5),
        ),
      ),
      dividerTheme: const DividerThemeData(color: AppColors.kBorder, thickness: 1),
      // Spinners not drawn by AppLoader (the small ones inside buttons and
      // fields) match its blue ring unless they set their own colour.
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: AppColors.ink500,
        circularTrackColor: Colors.transparent,
      ),
      cardTheme: CardThemeData(
        color: AppColors.kGlass,
        surfaceTintColor: Colors.transparent,
        shadowColor: Colors.transparent,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: AppColors.kGlassBorder, width: 1.2),
        ),
      ),
    );
  }

  static ThemeData get dark {
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      scaffoldBackgroundColor: AppColors.ink950,
      fontFamily: fontFamily,
      colorScheme: ColorScheme.fromSeed(
        seedColor: AppColors.kGold,
        primary: AppColors.kGold,
        secondary: AppColors.kGoldLight,
        surface: AppColors.ink900,
        onSurface: AppColors.kTextOnDark,
        onPrimary: Colors.white,
        onSecondary: Colors.white,
        outline: AppColors.kPanelDarkBorder,
        error: AppColors.kDanger,
        brightness: Brightness.dark,
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: AppColors.ink900,
        foregroundColor: AppColors.kTextOnDark,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        iconTheme: IconThemeData(color: AppColors.kTextOnDark),
      ),
      textTheme: const TextTheme(
        bodyLarge: TextStyle(color: AppColors.kTextOnDark),
        bodyMedium: TextStyle(color: AppColors.kTextOnDark),
        bodySmall: TextStyle(color: AppColors.kTextOnDarkMuted),
      ).apply(fontFamily: fontFamily),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: AppColors.kGold,
          foregroundColor: Colors.white,
          elevation: 0,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: AppColors.ink900,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppColors.kPanelDarkBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: AppColors.kPanelDarkBorder),
        ),
      ),
      dividerTheme: const DividerThemeData(color: AppColors.kPanelDarkBorder, thickness: 1),
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: AppColors.ink300,
        circularTrackColor: Colors.transparent,
      ),
    );
  }
}