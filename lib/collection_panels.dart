import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'design.dart';
import 'learning_plan.dart';

Future<bool> confirmCollectionAction(
  BuildContext context,
  String title,
  String message,
  String action,
) async =>
    await panel<bool>(
      context,
      title,
      Builder(
        builder: (ctx) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(message),
            const SizedBox(height: 20),
            OutlinedButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Отмена'),
            ),
            const SizedBox(height: 8),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(ctx).colorScheme.error,
              ),
              child: Text(action),
            ),
          ],
        ),
      ),
    ) ==
    true;

Future<void> collectClip(
  BuildContext context,
  LearningPlan model,
  String key,
  Map<String, dynamic> clip,
) async {
  if (model.collections.isNotEmpty) {
    final id = await panel<String>(
      context,
      'В подборку',
      Builder(
        builder: (ctx) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(clip['name']),
            const Divider(height: 24),
            for (final c in model.collections.values)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(c.name),
                enabled: !c.ids.contains(key),
                trailing: Icon(
                  c.ids.contains(key) ? LucideIcons.check : LucideIcons.plus,
                  size: 18,
                ),
                onTap: () => Navigator.pop(ctx, c.id),
              ),
            const SizedBox(height: 12),
            OutlinedButton(
              onPressed: () => Navigator.pop(ctx, ''),
              child: const Text('Новая подборка'),
            ),
          ],
        ),
      ),
    );
    if (id == null || !context.mounted) return;
    if (id.isNotEmpty) {
      if (!model.addClip(id, key, clip)) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Фрагмент добавлен в подборку')),
      );
      return;
    }
  }
  await collectionName(
    context,
    model,
    description: clip['name'],
    onSave: (name) => model.createCollection(name, key, clip),
  );
}

Future<void> collectionName(
  BuildContext context,
  LearningPlan model, {
  required String description,
  required ValueChanged<String> onSave,
}) async {
  var name = '';
  String? error;
  await panel<void>(
    context,
    'Новая подборка',
    StatefulBuilder(
      builder: (ctx, update) {
        return PopScope(
          canPop: name.trim().isEmpty,
          onPopInvokedWithResult: (done, _) async {
            if (!done && await confirmDiscard(ctx) && ctx.mounted) {
              Navigator.pop(ctx);
            }
          },
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(description),
              const SizedBox(height: 16),
              TextField(
                autofocus: true,
                decoration: InputDecoration(
                  labelText: 'Название',
                  errorText: error,
                ),
                onChanged: (value) => update(() {
                  name = value;
                  error = null;
                }),
              ),
              const SizedBox(height: 20),
              FilledButton(
                onPressed: () {
                  final issue = model.checkName(name);
                  if (issue != null) {
                    update(() => error = issue);
                    return;
                  }
                  onSave(name.trim());
                  Navigator.pop(ctx);
                },
                child: const Text('Создать и добавить'),
              ),
            ],
          ),
        );
      },
    ),
    enableDrag: false,
  );
}
