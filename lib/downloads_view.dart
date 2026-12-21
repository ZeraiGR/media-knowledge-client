part of 'library.dart';

class DownloadPrompt extends StatelessWidget {
  const DownloadPrompt(
    this.item,
    this.remaining,
    this.free, {
    required this.hasCopies,
    this.fromDownloads = false,
    super.key,
  });
  final VideoEntry item;
  final int remaining;
  final int? free;
  final bool hasCopies;
  final bool fromDownloads;

  @override
  Widget build(BuildContext context) {
    final after = free == null ? null : free! - remaining;
    final short = after != null && after < 0;
    final resume = remaining < item.bytes;
    final blockedAction = fromDownloads
        ? 'К скачанным'
        : hasCopies
        ? 'Открыть скачанные'
        : 'Понятно';
    final shortageHint = hasCopies
        ? 'Освободите место и повторите попытку. Если удалить скачанные копии, оригиналы останутся в медиатеке.'
        : 'Освободите место на устройстве и повторите попытку.';
    Widget row(String label, int bytes, {bool highlight = false}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        spacing: 10,
        runSpacing: 4,
        children: [
          Text(label),
          Text(
            _DownloadsView.size(bytes),
            style: TextStyle(
              fontWeight: FontWeight.w600,
              color: highlight ? Theme.of(context).colorScheme.error : null,
            ),
          ),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          item.title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 12),
        row('Размер записи', item.bytes),
        if (resume) row('Осталось скачать', remaining),
        if (after != null) ...[
          row('Свободно сейчас', free!),
          const Divider(height: 18),
          if (short)
            row('Не хватает', -after, highlight: true)
          else
            row('Останется примерно', after),
        ],
        if (after == null || short)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(
              short
                  ? shortageHint
                  : 'Не удалось узнать, сколько места свободно. Проверьте память устройства перед скачиванием.',
            ),
          ),
        const SizedBox(height: 20),
        FilledButton(
          onPressed: () => Navigator.pop(context, !short),
          child: Text(
            short
                ? blockedAction
                : resume
                ? 'Продолжить'
                : 'Скачать',
          ),
        ),
      ],
    );
  }
}

class _DownloadsView extends StatelessWidget {
  const _DownloadsView(this.library);
  final _VideoLibraryState library;

  static String size(int bytes) {
    if (bytes < 1024) return '$bytes Б';
    if (bytes < 1 << 20) return '${(bytes / 1024).toStringAsFixed(1)} КиБ';
    if (bytes < 1 << 30) return '${(bytes / (1 << 20)).toStringAsFixed(1)} МиБ';
    return '${(bytes / (1 << 30)).toStringAsFixed(2)} ГиБ';
  }

  String removalDetails(OfflineCopy copy) {
    final item = copy.entry;
    final plan = library.learning;
    final affected = [
      if (copy.complete && !item.isPost)
        for (final group in plan.collections.values)
          if (group.ids.any(
            (key) =>
                key.startsWith('${item.id}:') && plan.clips.containsKey(key),
          ))
            '• ${group.name}',
    ];
    return [
      '«${item.title}» · ${size(copy.received)}',
      if (!copy.complete && !item.isPost)
        'Скачанная часть будет удалена. В следующий раз запись придётся скачать заново.',
      if (affected.isNotEmpty)
        'В этих подборках для воспроизведения фрагментов записи понадобится сеть.\n${affected.join('\n')}',
      if (item.isPost)
        'Оригинал останется в медиатеке.'
      else
        'Оригинал, разметка и место в занятии сохранятся.',
    ].join('\n\n');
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
                            : () => library.downloadEntry(
                                copy.entry,
                                fromDownloads: true,
                              ),
                      ),
                      IconButton(
                        tooltip: 'Удалить с устройства',
                        icon: const Icon(LucideIcons.trash2, size: 17),
                        onPressed: () async {
                          if (await library.confirmRemoval(
                                'Удалить с устройства?',
                                removalDetails(copy),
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
