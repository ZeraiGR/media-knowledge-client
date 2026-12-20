part of 'library.dart';

class _DownloadsView extends StatelessWidget {
  const _DownloadsView(this.library);
  final _VideoLibraryState library;

  static String size(int bytes) {
    if (bytes < 1024) return '$bytes Б';
    if (bytes < 1 << 20) return '${(bytes / 1024).toStringAsFixed(1)} КиБ';
    if (bytes < 1 << 30) return '${(bytes / (1 << 20)).toStringAsFixed(1)} МиБ';
    return '${(bytes / (1 << 30)).toStringAsFixed(2)} ГиБ';
  }

  @override
  Widget build(BuildContext context) {
    final model = library.downloads;
    return ListenableBuilder(
      listenable: model,
      builder: (context, _) {
        final copies = model.copies.values;
        final total = copies.fold<int>(0, (sum, c) => sum + c.received);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (model.foregroundOnly)
              const Text(
                'Оставьте приложение открытым для завершения скачивания.',
              ),
            if (model.error != null)
              Text(model.error!)
            else if (copies.isEmpty)
              const Text(
                'В меню записи или поста выберите «Скачать на устройство».',
              )
            else ...[
              Text(
                'На устройстве · ${size(total)}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              for (final copy in copies) ...[
                const Divider(),
                Row(
                  children: [
                    Expanded(
                      child: ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          copy.entry.title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          copy.complete
                              ? size(copy.received)
                              : copy.entry.isPost
                              ? (copy.busy ? 'Скачивание…' : 'Приостановлено')
                              : '${size(copy.received)} из ${size(copy.entry.bytes)}',
                        ),
                        onTap: copy.complete
                            ? () => Navigator.pop(context, copy)
                            : null,
                      ),
                    ),
                    if (copy.busy)
                      IconButton(
                        tooltip: 'Приостановить',
                        icon: const Icon(LucideIcons.pause, size: 18),
                        onPressed: copy.pause,
                      )
                    else ...[
                      IconButton(
                        tooltip: copy.complete
                            ? 'Открыть'
                            : copy.error != null
                            ? 'Повторить скачивание'
                            : 'Продолжить скачивание',
                        icon: Icon(
                          copy.complete
                              ? (copy.entry.isPost
                                    ? LucideIcons.fileText
                                    : LucideIcons.play)
                              : LucideIcons.download,
                          size: 18,
                        ),
                        onPressed: copy.complete
                            ? () => Navigator.pop(context, copy)
                            : () => model.download(copy.entry),
                      ),
                      IconButton(
                        tooltip: 'Удалить с устройства',
                        icon: const Icon(LucideIcons.trash2, size: 17),
                        onPressed: () async {
                          if (await library.confirmRemoval(
                                'Удалить с устройства?',
                                '«${copy.entry.title}» исчезнет из скачанных. Оригинал в медиатеке и заметки сохранятся.',
                                'Удалить',
                              ) &&
                              context.mounted) {
                            await model.remove(copy);
                          }
                        },
                      ),
                    ],
                  ],
                ),
                if (!copy.complete && copy.busy)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(4),
                    child: LinearProgressIndicator(
                      value: copy.entry.bytes == 0
                          ? null
                          : (copy.received / copy.entry.bytes).clamp(0, 1),
                      color: const Color(0xffffbe60),
                      backgroundColor: Theme.of(context).dividerColor,
                    ),
                  ),
                if (copy.error != null)
                  Text(
                    copy.error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
              ],
            ],
          ],
        );
      },
    );
  }
}
