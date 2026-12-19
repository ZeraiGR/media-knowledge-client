part of 'library.dart';

class _FolderRow extends StatelessWidget {
  const _FolderRow(
    this.name,
    this.index,
    this.rename,
    this.remove, {
    super.key,
  });
  final String name;
  final int index;
  final VoidCallback rename, remove;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    Widget action(
      IconData icon,
      String label,
      VoidCallback run, {
      bool danger = false,
    }) {
      return Expanded(
        child: Center(
          child: IconButton(
            tooltip: label,
            onPressed: run,
            style: IconButton.styleFrom(
              fixedSize: const Size.square(44),
              backgroundColor: danger
                  ? colors.surface
                  : colors.surfaceContainerHighest,
              foregroundColor: danger ? colors.error : colors.onSurface,
              side: danger ? BorderSide(color: colors.error) : null,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            icon: Icon(icon, size: 17),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              ReorderableDragStartListener(
                index: index,
                child: SizedBox.square(
                  dimension: 48,
                  child: Icon(
                    LucideIcons.gripVertical,
                    size: 19,
                    color: colors.onSurfaceVariant,
                    semanticLabel: 'Переместить: $name',
                  ),
                ),
              ),
              Expanded(
                child: ClipRect(
                  child: LayoutBuilder(
                    builder: (context, constraints) => Slidable(
                      groupTag: 'folders',
                      endActionPane: ActionPane(
                        motion: const DrawerMotion(),
                        extentRatio: (104 / constraints.maxWidth).clamp(
                          .15,
                          1.0,
                        ),
                        children: [
                          action(LucideIcons.pencil, 'Редактировать', rename),
                          action(
                            LucideIcons.trash2,
                            'Удалить',
                            remove,
                            danger: true,
                          ),
                        ],
                      ),
                      child: Builder(
                        builder: (ctx) {
                          final slider = Slidable.of(ctx)!;
                          return AnimatedBuilder(
                            animation: slider.animation,
                            child: Text(
                              name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 14),
                            ),
                            builder: (context, title) {
                              final offset =
                                  slider.animation.value * constraints.maxWidth;
                              // Keep the title next to the drag handle while the actions slide in.
                              return Material(
                                color: colors.surface,
                                child: SizedBox(
                                  height: 58,
                                  child: offset > 0
                                      ? InkWell(
                                          onTap: () => slider.close(),
                                          child: Padding(
                                            padding: EdgeInsets.only(
                                              left: offset,
                                              right: 6,
                                            ),
                                            child: Align(
                                              alignment: Alignment.centerLeft,
                                              child: title,
                                            ),
                                          ),
                                        )
                                      : ActionDots(
                                          'Действия с папкой: $name',
                                          [
                                            (
                                              LucideIcons.pencil,
                                              'Редактировать',
                                              rename,
                                            ),
                                            (
                                              LucideIcons.trash2,
                                              'Удалить',
                                              remove,
                                            ),
                                          ],
                                          child: Row(
                                            children: [
                                              Expanded(child: title!),
                                              const SizedBox(
                                                width: 48,
                                                child: Icon(
                                                  LucideIcons.ellipsis,
                                                  size: 18,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                ),
                              );
                            },
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const Divider(),
        ],
      ),
    );
  }
}

Future<String?> _confirmFolderRemoval(
  BuildContext context,
  String name,
  int count,
  List<String> others,
) {
  String? destination;
  final empty = count == 0;
  final unit = switch (count % 100) {
    11 || 12 || 13 || 14 => 'чатов',
    _ => switch (count % 10) {
      1 => 'чат',
      2 || 3 || 4 => 'чата',
      _ => 'чатов',
    },
  };
  final colors = Theme.of(context).colorScheme;
  return panel<String>(
    context,
    'Удалить папку?',
    StatefulBuilder(
      builder: (ctx, update) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                LucideIcons.folder,
                size: 19,
                color: colors.onSurfaceVariant,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '«$name»',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                empty ? 'Пустая' : '$count $unit',
                style: TextStyle(fontSize: 13, color: colors.onSurfaceVariant),
              ),
            ],
          ),
          if (!empty) ...[
            const SizedBox(height: 12),
            if (others.isEmpty)
              const Text(
                'Сначала создайте ещё одну папку, чтобы перенести в неё чаты.',
              )
            else ...[
              const Text('Все чаты и материалы сохранятся.'),
              const SizedBox(height: 18),
              const FieldLabel('Куда перенести чаты?'),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(ctx).height * .34,
                ),
                child: SingleChildScrollView(
                  child: RadioGroup<String>(
                    groupValue: destination,
                    onChanged: (value) => update(() => destination = value),
                    child: Column(
                      children: [
                        for (final other in others) ...[
                          RadioListTile<String>(
                            value: other,
                            title: Text(
                              other,
                              style: const TextStyle(fontSize: 14),
                            ),
                            activeColor: const Color(0xffef9c23),
                            contentPadding: EdgeInsets.zero,
                            dense: true,
                          ),
                          const Divider(),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ],
          const SizedBox(height: 20),
          Row(
            children: [
              OutlinedButton(
                autofocus: true,
                onPressed: () => Navigator.pop(ctx),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 44),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                child: const Text('Отмена'),
              ),
              if (empty || others.isNotEmpty) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton(
                    onPressed: empty || destination != null
                        ? () => Navigator.pop(ctx, destination ?? '')
                        : null,
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 44),
                      foregroundColor: colors.error,
                      side: BorderSide(
                        color: empty || destination != null
                            ? colors.error
                            : colors.outlineVariant,
                      ),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 10,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    child: Text(
                      empty ? 'Удалить папку' : 'Перенести и удалить папку',
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    ),
    bottom: true,
  );
}
