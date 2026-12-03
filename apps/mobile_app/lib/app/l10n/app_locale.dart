import 'package:flutter/material.dart';

enum AppLanguage {
  uk(Locale('uk'), 'UK', 'Українська'),
  en(Locale('en'), 'EN', 'English'),
  ru(Locale('ru'), 'RU', 'Русский');

  const AppLanguage(this.locale, this.shortCode, this.nativeName);

  final Locale locale;
  final String shortCode;
  final String nativeName;
}

enum AppCurrency {
  uah('UAH', '₴', 1.0),
  usd('USD', '\$', 0.024),
  eur('EUR', '€', 0.022);

  const AppCurrency(this.code, this.symbol, this.rateFromUah);

  final String code;
  final String symbol;
  final double rateFromUah;

  /// Formats an amount in minor units (e.g. kopecks/cents) stored in UAH base
  /// or directly in the selected display currency when [alreadyInCurrency] is true.
  String formatMinor(int minorUnits, {bool alreadyInCurrency = false}) {
    final baseMajor = minorUnits / 100.0;
    final converted = alreadyInCurrency ? baseMajor : baseMajor * rateFromUah;
    return formatMajor(converted);
  }

  String formatMajor(double amount) {
    final fixed = amount.toStringAsFixed(2);
    return switch (this) {
      AppCurrency.uah => '$fixed $symbol',
      AppCurrency.usd => '$symbol$fixed',
      AppCurrency.eur => '$symbol$fixed',
    };
  }
}