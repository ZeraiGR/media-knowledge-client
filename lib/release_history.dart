import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'design.dart';
import 'releases.dart';

class ReleaseHistoryPreference extends StatelessWidget {
  const ReleaseHistoryPreference({super.key});

  @override
  Widget build(BuildContext context) => Preference(
    LucideIcons.history,
    'История изменений',
    () => Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const ReleaseHistory()),
    ),
  );
}

class ReleaseHistory extends StatelessWidget {
  const ReleaseHistory({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('История изменений')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: ListView.separated(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 24),
              itemCount: releases.length,
              separatorBuilder: (_, _) =>
                  const Divider(height: 1, indent: 12, endIndent: 12),
              itemBuilder: (_, index) {
                final release = releases[index];
                return ExpansionTile(
                  key: PageStorageKey(release.version),
                  initiallyExpanded: index == 0,
                  shape: const Border(),
                  tilePadding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  title: Text(
                    index == 0
                        ? '${release.version} · Установлена'
                        : release.version,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: index == 0
                          ? theme.colorScheme.primary
                          : theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  subtitle: Text(
                    release.title,
                    style: theme.textTheme.titleMedium,
                  ),
                  expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                  childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                  children: [
                    if (release.changes.isNotEmpty)
                      _Section('Новое', release.changes),
                    if (release.fixes.isNotEmpty)
                      _Section('Исправлено', release.fixes),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _Section extends StatelessWidget {
  const _Section(this.label, this.items);
  final String label;
  final List<String> items;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const SizedBox(height: 8),
      Text(label, style: Theme.of(context).textTheme.labelLarge),
      for (final item in items)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('•  '),
              Expanded(child: Text(item, style: const TextStyle(height: 1.45))),
            ],
          ),
        ),
    ],
  );
}
