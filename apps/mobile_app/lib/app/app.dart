import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/preferences_provider.dart';
import 'l10n/app_locale.dart';
import 'modes/app_shell.dart';
import 'theme/app_theme.dart';

class InventoryOsApp extends ConsumerWidget {
  const InventoryOsApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final language = ref.watch(languageProvider);
    final mode = ref.watch(uiModeProvider);
    final themeMode = ref.watch(themeModeProvider);
    final strings = ref.watch(stringsProvider);

    return MaterialApp(
      title: strings.appTitle,
      debugShowCheckedModeBanner: false,
      locale: language.locale,
      supportedLocales: [
        for (final lang in AppLanguage.values) lang.locale,
      ],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: AppTheme.buildLight(mode),
      darkTheme: AppTheme.buildDark(mode),
      themeMode: themeMode,
      home: const AppShell(),
    );
  }
}