import 'package:flutter/material.dart';

import '../modes/ui_mode.dart';

/// Flagship design system for InventoryOS.
///
/// Engineered for high-frequency operational ergonomics ("Operate" mode):
/// - Crisp surface hierarchy with zero muddy Material grays
/// - Hairline structural borders (single elevation declaration, zero ghost cards)
/// - Concentric corner radii (14px outer cards, 10px nested inputs/buttons, 8px pills)
/// - Tabular numerals across financial, inventory, and cryptographic readouts
/// - WCAG AA contrast across Dark and Light themes in every UI mode
class AppTheme {
  static Color seedForMode(UiMode mode) {
    return switch (mode) {
      UiMode.home => const Color(0xFF0D9488), // Precision teal
      UiMode.warehouse => const Color(0xFFD97706), // Industrial amber
      UiMode.pos => const Color(0xFF059669), // Retail emerald
      UiMode.manager => const Color(0xFF4338CA), // Executive indigo
    };
  }

  static Color _darkPrimaryForMode(UiMode mode) {
    return switch (mode) {
      UiMode.home => const Color(0xFF2DD4BF),
      UiMode.warehouse => const Color(0xFFFBBF24),
      UiMode.pos => const Color(0xFF34D399),
      UiMode.manager => const Color(0xFF818CF8),
    };
  }

  static Color _darkPrimaryContainerForMode(UiMode mode) {
    return switch (mode) {
      UiMode.home => const Color(0xFF113E3B),
      UiMode.warehouse => const Color(0xFF42290A),
      UiMode.pos => const Color(0xFF0B3B2B),
      UiMode.manager => const Color(0xFF232559),
    };
  }

  static Color _darkOnPrimaryContainerForMode(UiMode mode) {
    return switch (mode) {
      UiMode.home => const Color(0xFF99F6E4),
      UiMode.warehouse => const Color(0xFFFDE68A),
      UiMode.pos => const Color(0xFFA7F3D0),
      UiMode.manager => const Color(0xFFC7D2FE),
    };
  }

  static Color _lightPrimaryContainerForMode(UiMode mode) {
    return switch (mode) {
      UiMode.home => const Color(0xFFCCFBF1),
      UiMode.warehouse => const Color(0xFFFEF3C7),
      UiMode.pos => const Color(0xFFD1FAE5),
      UiMode.manager => const Color(0xFFE0E7FF),
    };
  }

  static Color _lightOnPrimaryContainerForMode(UiMode mode) {
    return switch (mode) {
      UiMode.home => const Color(0xFF115E59),
      UiMode.warehouse => const Color(0xFF78350F),
      UiMode.pos => const Color(0xFF065F46),
      UiMode.manager => const Color(0xFF312E81),
    };
  }

  static ThemeData buildLight(UiMode mode) {
    final primary = seedForMode(mode);
    final base = ColorScheme.fromSeed(
      seedColor: primary,
      brightness: Brightness.light,
    );
    final scheme = base.copyWith(
      primary: primary,
      onPrimary: Colors.white,
      primaryContainer: _lightPrimaryContainerForMode(mode),
      onPrimaryContainer: _lightOnPrimaryContainerForMode(mode),
      secondary: const Color(0xFF334155),
      onSecondary: Colors.white,
      secondaryContainer: const Color(0xFFE8EEF5),
      onSecondaryContainer: const Color(0xFF1E293B),
      surface: const Color(0xFFF5F7FA),
      surfaceContainerLowest: const Color(0xFFFFFFFF),
      surfaceContainerLow: const Color(0xFFFFFFFF),
      surfaceContainer: const Color(0xFFF1F5F9),
      surfaceContainerHigh: const Color(0xFFE9EEF5),
      surfaceContainerHighest: const Color(0xFFE2E8F0),
      onSurface: const Color(0xFF0F172A),
      onSurfaceVariant: const Color(0xFF475569),
      outline: const Color(0xFFCBD5E1),
      outlineVariant: const Color(0xFFE2E8F0),
      error: const Color(0xFFDC2626),
      onError: Colors.white,
      errorContainer: const Color(0xFFFEE2E2),
      onErrorContainer: const Color(0xFF991B1B),
    );
    return _buildTheme(scheme, mode);
  }

  static ThemeData buildDark(UiMode mode) {
    final primary = _darkPrimaryForMode(mode);
    final base = ColorScheme.fromSeed(
      seedColor: seedForMode(mode),
      brightness: Brightness.dark,
    );
    final scheme = base.copyWith(
      primary: primary,
      onPrimary: const Color(0xFF051314),
      primaryContainer: _darkPrimaryContainerForMode(mode),
      onPrimaryContainer: _darkOnPrimaryContainerForMode(mode),
      secondary: const Color(0xFF94A3B8),
      onSecondary: const Color(0xFF0B1120),
      secondaryContainer: const Color(0xFF192334),
      onSecondaryContainer: const Color(0xFFCBD5E1),
      surface: const Color(0xFF0B0F14),
      surfaceContainerLowest: const Color(0xFF080C10),
      surfaceContainerLow: const Color(0xFF121821),
      surfaceContainer: const Color(0xFF161E2A),
      surfaceContainerHigh: const Color(0xFF1C2636),
      surfaceContainerHighest: const Color(0xFF233044),
      onSurface: const Color(0xFFF1F5F9),
      onSurfaceVariant: const Color(0xFF94A3B8),
      outline: const Color(0xFF334155),
      outlineVariant: const Color(0xFF222E3F),
      error: const Color(0xFFF87171),
      onError: const Color(0xFF450A0A),
      errorContainer: const Color(0xFF3F1519),
      onErrorContainer: const Color(0xFFFECACA),
    );
    return _buildTheme(scheme, mode);
  }

  static ThemeData _buildTheme(ColorScheme scheme, UiMode mode) {
    final isWarehouse = mode == UiMode.warehouse;
    final isDark = scheme.brightness == Brightness.dark;
    final baseText = isDark
        ? Typography.material2021().white
        : Typography.material2021().black;

    final textTheme = baseText.copyWith(
      headlineMedium: baseText.headlineMedium?.copyWith(
        fontWeight: FontWeight.w700,
        letterSpacing: -0.5,
        color: scheme.onSurface,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
      headlineSmall: baseText.headlineSmall?.copyWith(
        fontWeight: FontWeight.w700,
        letterSpacing: -0.4,
        color: scheme.onSurface,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
      titleLarge: baseText.titleLarge?.copyWith(
        fontWeight: FontWeight.w700,
        letterSpacing: -0.3,
        color: scheme.onSurface,
      ),
      titleMedium: baseText.titleMedium?.copyWith(
        fontWeight: FontWeight.w600,
        letterSpacing: -0.15,
        color: scheme.onSurface,
      ),
      titleSmall: baseText.titleSmall?.copyWith(
        fontWeight: FontWeight.w600,
        color: scheme.onSurface,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
      bodyLarge: baseText.bodyLarge?.copyWith(
        color: scheme.onSurface,
        height: 1.4,
      ),
      bodyMedium: baseText.bodyMedium?.copyWith(
        color: scheme.onSurface,
        height: 1.4,
      ),
      bodySmall: baseText.bodySmall?.copyWith(
        color: scheme.onSurfaceVariant,
        height: 1.35,
      ),
      labelLarge: baseText.labelLarge?.copyWith(
        fontWeight: FontWeight.w600,
        letterSpacing: 0.1,
      ),
      labelMedium: baseText.labelMedium?.copyWith(
        fontWeight: FontWeight.w600,
        letterSpacing: 0.15,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
      labelSmall: baseText.labelSmall?.copyWith(
        fontWeight: FontWeight.w600,
        letterSpacing: 0.2,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );

    return ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: scheme.surface,
      textTheme: textTheme,
      visualDensity:
          isWarehouse ? VisualDensity.comfortable : VisualDensity.standard,
      appBarTheme: AppBarTheme(
        centerTitle: false,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        backgroundColor: scheme.surface,
        foregroundColor: scheme.onSurface,
        titleTextStyle: textTheme.titleMedium?.copyWith(
          fontSize: 17,
          fontWeight: FontWeight.w700,
          letterSpacing: -0.25,
        ),
        shape: Border(
          bottom: BorderSide(color: scheme.outlineVariant, width: 1),
        ),
      ),
      cardTheme: CardThemeData(
        elevation: 0,
        color: scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: scheme.outlineVariant, width: 1),
        ),
        margin: EdgeInsets.zero,
      ),
      dividerTheme: DividerThemeData(
        color: scheme.outlineVariant,
        thickness: 1,
        space: 1,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor:
            isDark ? scheme.surfaceContainerHigh : scheme.surfaceContainer,
        hintStyle: textTheme.bodyMedium?.copyWith(
          color: scheme.onSurfaceVariant.withValues(alpha: 0.8),
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: scheme.outlineVariant, width: 1),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: scheme.outlineVariant, width: 1),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: scheme.primary, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: scheme.error, width: 1.2),
        ),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: Size(isWarehouse ? 52 : 44, isWarehouse ? 52 : 44),
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          textStyle: textTheme.labelLarge,
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: Size(isWarehouse ? 48 : 42, isWarehouse ? 48 : 42),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          side: BorderSide(color: scheme.outline, width: 1),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          textStyle: textTheme.labelLarge,
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          minimumSize: const Size(40, 40),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
          textStyle: textTheme.labelLarge,
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
          side: WidgetStatePropertyAll(
            BorderSide(color: scheme.outlineVariant, width: 1),
          ),
          visualDensity: VisualDensity.comfortable,
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: scheme.surfaceContainer,
        selectedColor: scheme.primaryContainer,
        side: BorderSide(color: scheme.outlineVariant, width: 1),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        labelStyle: textTheme.labelMedium?.copyWith(color: scheme.onSurface),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      ),
      navigationBarTheme: NavigationBarThemeData(
        height: 68,
        elevation: 0,
        surfaceTintColor: Colors.transparent,
        backgroundColor: scheme.surfaceContainerLow,
        indicatorColor: scheme.primaryContainer,
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        iconTheme: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return IconThemeData(
            size: 22,
            color: selected
                ? scheme.onPrimaryContainer
                : scheme.onSurfaceVariant,
          );
        }),
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return textTheme.labelSmall?.copyWith(
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? scheme.onSurface : scheme.onSurfaceVariant,
          );
        }),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        indicatorColor: scheme.primaryContainer,
        selectedIconTheme: IconThemeData(color: scheme.onPrimaryContainer),
        unselectedIconTheme: IconThemeData(color: scheme.onSurfaceVariant),
        selectedLabelTextStyle: textTheme.labelSmall?.copyWith(
          fontWeight: FontWeight.w700,
          color: scheme.onSurface,
        ),
        unselectedLabelTextStyle: textTheme.labelSmall?.copyWith(
          color: scheme.onSurfaceVariant,
        ),
      ),
      listTileTheme: ListTileThemeData(
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        iconColor: scheme.onSurfaceVariant,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        showDragHandle: true,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: scheme.surfaceContainerLow,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: scheme.outlineVariant, width: 1),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        elevation: 2,
      ),
      badgeTheme: BadgeThemeData(
        backgroundColor: scheme.error,
        textColor: scheme.onError,
        textStyle: textTheme.labelSmall?.copyWith(
          fontSize: 10,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}