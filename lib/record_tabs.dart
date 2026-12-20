import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'design.dart';

const tabNames = ['Заметки', 'Метки', 'Фрагменты', 'Транскрипция'];
const _key = 'record.tabs.v1';

class RecordTabs {
  RecordTabs(this.order, this.hidden);
  static final _changes = Expando<ValueNotifier<int>>();
  static ValueNotifier<int> changes(SharedPreferences prefs) =>
      _changes[prefs] ??= ValueNotifier(0);
  final List<int> order;
  final Set<int> hidden;
  Iterable<int> get visible => order.where((id) => !hidden.contains(id));

  factory RecordTabs.load(SharedPreferences prefs) {
    final order = <int>{};
    final hidden = <int>{};
    for (final value in prefs.getStringList(_key) ?? const <String>[]) {
      final id = int.tryParse(value.replaceFirst(RegExp('^!'), ''));
      if (id == null || id < 0 || id >= tabNames.length || !order.add(id)) {
        continue;
      }
      if (value.startsWith('!')) hidden.add(id);
    }
    order.addAll(Iterable.generate(tabNames.length));
    if (hidden.length == order.length) hidden.clear();
    return RecordTabs(order.toList(), hidden);
  }

  Future<bool> save(SharedPreferences prefs) => prefs.setStringList(_key, [
    for (final id in order) hidden.contains(id) ? '!$id' : '$id',
  ]);
}

Future<RecordTabs?> chooseTabs(BuildContext context, SharedPreferences prefs) {
  final draft = RecordTabs.load(prefs);
  bool saving = false, failed = false;
  return panel<RecordTabs>(
    context,
    'Вкладки записи',
    StatefulBuilder(
      builder: (ctx, update) {
        void move(int from, int to) => update(() {
          draft.order.insert(to, draft.order.removeAt(from));
        });
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Перетащите вкладки за точки. Оставьте видимой хотя бы одну.',
            ),
            const SizedBox(height: 12),
            ReorderableListView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              buildDefaultDragHandles: false,
              itemCount: draft.order.length,
              onReorderItem: move,
              itemBuilder: (_, index) {
                final id = draft.order[index];
                final visible = !draft.hidden.contains(id);
                final canHide = !visible || draft.visible.length > 1;
                return Row(
                  key: ValueKey('record-tab-$id'),
                  children: [
                    ReorderableDragStartListener(
                      index: index,
                      enabled: !saving,
                      child: const MouseRegion(
                        cursor: SystemMouseCursors.grab,
                        child: SizedBox(
                          width: 32,
                          height: 54,
                          child: Icon(LucideIcons.gripVertical, size: 18),
                        ),
                      ),
                    ),
                    Expanded(
                      child: Text(
                        tabNames[id],
                        style: const TextStyle(fontSize: 14),
                      ),
                    ),
                    for (final delta in [-1, 1])
                      IconButton(
                        tooltip:
                            (delta < 0 ? 'Выше · ' : 'Ниже · ') + tabNames[id],
                        constraints: const BoxConstraints.tightFor(
                          width: 34,
                          height: 44,
                        ),
                        padding: EdgeInsets.zero,
                        onPressed:
                            saving ||
                                index + delta < 0 ||
                                index + delta >= draft.order.length
                            ? null
                            : () => move(index, index + delta),
                        icon: Icon(
                          delta < 0
                              ? LucideIcons.chevronUp
                              : LucideIcons.chevronDown,
                          size: 17,
                        ),
                      ),
                    IconButton(
                      tooltip:
                          (visible ? 'Скрыть · ' : 'Показать · ') +
                          tabNames[id],
                      onPressed: !canHide || saving
                          ? null
                          : () => update(() {
                              if (visible) {
                                draft.hidden.add(id);
                              } else {
                                draft.hidden.remove(id);
                              }
                            }),
                      icon: Icon(
                        visible ? LucideIcons.eye : LucideIcons.eyeOff,
                        size: 18,
                      ),
                    ),
                  ],
                );
              },
            ),
            if (failed)
              Text(
                'Не удалось сохранить порядок.',
                style: TextStyle(color: Theme.of(ctx).colorScheme.error),
              ),
            const SizedBox(height: 18),
            Row(
              children: [
                Expanded(
                  child: TextButton(
                    onPressed: saving ? null : () => Navigator.pop(ctx),
                    child: const Text('Отмена'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    onPressed: saving
                        ? null
                        : () async {
                            update(() => saving = true);
                            try {
                              if (await draft.save(prefs)) {
                                if (ctx.mounted) Navigator.pop(ctx, draft);
                                return;
                              }
                            } catch (_) {}
                            if (ctx.mounted) {
                              update(() {
                                saving = false;
                                failed = true;
                              });
                            }
                          },
                    child: const Text('Сохранить'),
                  ),
                ),
              ],
            ),
          ],
        );
      },
    ),
    bottom: true,
  );
}
