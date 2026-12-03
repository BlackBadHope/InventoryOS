import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/l10n/app_locale.dart';
import '../../app/modes/ui_mode.dart';
import '../../state/preferences_provider.dart';

class SettingsSheet extends ConsumerWidget {
  const SettingsSheet({
    super.key,
    this.actorOptions = const [],
    this.activeActorId,
    this.onActorChanged,
  });

  final List<({String id, String label})> actorOptions;
  final String? activeActorId;
  final ValueChanged<String>? onActorChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(stringsProvider);
    final language = ref.watch(languageProvider);
    final currency = ref.watch(currencyProvider);
    final mode = ref.watch(uiModeProvider);
    final themeMode = ref.watch(themeModeProvider);

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Text(s.settings, style: Theme.of(context).textTheme.titleLarge),
                const Spacer(),
                IconButton(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text(s.languageLabel, style: Theme.of(context).textTheme.labelLarge),
            const SizedBox(height: 8),
            SegmentedButton<AppLanguage>(
              key: const Key('settings_language_selector'),
              segments: [
                for (final lang in AppLanguage.values)
                  ButtonSegment(
                    value: lang,
                    label: Text('${lang.shortCode} · ${lang.nativeName}'),
                  ),
              ],
              selected: {language},
              onSelectionChanged: (sel) =>
                  ref.read(languageProvider.notifier).setLanguage(sel.first),
            ),
            const SizedBox(height: 16),
            Text(s.currencyLabel, style: Theme.of(context).textTheme.labelLarge),
            const SizedBox(height: 8),
            SegmentedButton<AppCurrency>(
              key: const Key('settings_currency_selector'),
              segments: [
                for (final cur in AppCurrency.values)
                  ButtonSegment(
                    value: cur,
                    label: Text('${cur.code} (${cur.symbol})'),
                  ),
              ],
              selected: {currency},
              onSelectionChanged: (sel) =>
                  ref.read(currencyProvider.notifier).setCurrency(sel.first),
            ),
            const SizedBox(height: 16),
            Text(s.uiModeLabel, style: Theme.of(context).textTheme.labelLarge),
            const SizedBox(height: 8),
            for (final candidate in UiMode.values)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  key: Key('settings_mode_${candidate.id}'),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(
                      color: mode == candidate
                          ? Theme.of(context).colorScheme.primary
                          : Theme.of(context).colorScheme.outlineVariant,
                      width: mode == candidate ? 2 : 1,
                    ),
                  ),
                  leading: Icon(candidate.icon),
                  title: Text(s.modeName(candidate)),
                  subtitle: Text(s.modeSubtitle(candidate)),
                  trailing: mode == candidate
                      ? const Icon(Icons.check_circle_rounded)
                      : null,
                  onTap: () {
                    ref.read(uiModeProvider.notifier).setMode(candidate);
                    Navigator.of(context).pop();
                  },
                ),
              ),
            if (actorOptions.isNotEmpty && onActorChanged != null) ...[
              const SizedBox(height: 8),
              Text(s.actorLabel, style: Theme.of(context).textTheme.labelLarge),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                key: const Key('settings_actor_dropdown'),
                initialValue: activeActorId,
                items: [
                  for (final actor in actorOptions)
                    DropdownMenuItem(value: actor.id, child: Text(actor.label)),
                ],
                onChanged: (val) {
                  if (val != null) onActorChanged!(val);
                },
              ),
            ],
            const SizedBox(height: 12),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(s.themeLabel),
              value: themeMode == ThemeMode.dark,
              onChanged: (dark) => ref
                  .read(themeModeProvider.notifier)
                  .setThemeMode(dark ? ThemeMode.dark : ThemeMode.light),
            ),
          ],
        ),
      ),
    );
  }
}