import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app/l10n/app_locale.dart';
import '../app/l10n/app_strings.dart';
import '../app/modes/ui_mode.dart';

class LanguageNotifier extends Notifier<AppLanguage> {
  @override
  AppLanguage build() => AppLanguage.uk;

  void setLanguage(AppLanguage language) => state = language;
}

class CurrencyNotifier extends Notifier<AppCurrency> {
  @override
  AppCurrency build() => AppCurrency.uah;

  void setCurrency(AppCurrency currency) => state = currency;
}

class UiModeNotifier extends Notifier<UiMode> {
  @override
  UiMode build() => UiMode.home;

  void setMode(UiMode mode) => state = mode;
}

class ThemeModeNotifier extends Notifier<ThemeMode> {
  @override
  ThemeMode build() => ThemeMode.light;

  void setThemeMode(ThemeMode mode) => state = mode;
}

final languageProvider = NotifierProvider<LanguageNotifier, AppLanguage>(
  LanguageNotifier.new,
);

final currencyProvider = NotifierProvider<CurrencyNotifier, AppCurrency>(
  CurrencyNotifier.new,
);

final uiModeProvider = NotifierProvider<UiModeNotifier, UiMode>(
  UiModeNotifier.new,
);

final themeModeProvider = NotifierProvider<ThemeModeNotifier, ThemeMode>(
  ThemeModeNotifier.new,
);

final stringsProvider = Provider<AppStrings>(
  (ref) => AppStrings(ref.watch(languageProvider)),
);