part of 'library.dart';

enum _PlanPage { current, next, history, catalog, edit, collections }

class _PlanAction extends StatelessWidget {
  const _PlanAction(this.plan, this.id);
  final LearningPlan plan;
  final String id;

  @override
  Widget build(BuildContext context) {
    final done = plan.history.containsKey(id);
    final queued = plan.queue.contains(id);
    return Wrap(
      alignment: WrapAlignment.end,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (done && !queued)
          Text(
            'Пройдено',
            style: TextStyle(
              fontSize: 12,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        TextButton.icon(
          onPressed: () => plan.toggle(id),
          icon: Icon(
            queued ? LucideIcons.check : LucideIcons.listPlus,
            size: 16,
          ),
          label: Text(
            queued
                ? (done ? 'В очереди на повторение' : 'В плане')
                : done
                ? 'На повторение'
                : 'В план',
          ),
        ),
      ],
    );
  }
}

class _PlanSyncNotice extends StatefulWidget {
  const _PlanSyncNotice(this.model);
  final LearningPlan model;

  @override
  State<_PlanSyncNotice> createState() => _PlanSyncNoticeState();
}

class _PlanSyncNoticeState extends State<_PlanSyncNotice> {
  Timer? delay;
  @override
  void initState() {
    super.initState();
    // Fast online edits should not shift the plan under the user's finger.
    if (widget.model.syncing && !widget.model.failed) {
      delay = Timer(
        const Duration(milliseconds: 450),
        () => setState(() => delay = null),
      );
    }
  }

  @override
  void dispose() {
    delay?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final model = widget.model;
    if (delay != null && model.syncing && !model.failed) {
      return const SizedBox.shrink();
    }
    final busy = model.syncing && !model.waitingForNotes;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        borderRadius: BorderRadius.circular(12),
        color: Theme.of(
          context,
        ).colorScheme.surfaceContainerHighest.withValues(alpha: .5),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => panel<void>(
            context,
            'Синхронизация плана',
            _PlanSyncDetails(model),
            bottom: true,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            child: Row(
              children: [
                Icon(
                  busy ? LucideIcons.refreshCw : LucideIcons.cloudUpload,
                  size: 18,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    busy ? 'Синхронизация плана…' : 'Изменения ждут отправки',
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                    ),
                  ),
                ),
                const Icon(LucideIcons.chevronRight, size: 18),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PlanSyncDetails extends StatefulWidget {
  const _PlanSyncDetails(this.model);
  final LearningPlan model;
  @override
  State<_PlanSyncDetails> createState() => _PlanSyncDetailsState();
}

class _PlanSyncDetailsState extends State<_PlanSyncDetails> {
  LearningPlan get model => widget.model;
  bool retried = false;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: model,
    builder: (ctx, _) {
      final edits = model.edits;
      final busy = model.syncing;
      final done = !model.awaitingConfirmation;
      final colors = Theme.of(ctx).colorScheme;
      return Align(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Semantics(
                liveRegion: true,
                child: Text(
                  done
                      ? 'План синхронизирован.'
                      : model.waitingForNotes
                      ? 'Сначала нужно синхронизировать разметку записи. Отправим план после неё.'
                      : busy
                      ? 'Ждём подтверждения сервера.'
                      : retried
                      ? 'Сервер не подтвердил изменения. Они остались на устройстве. Проверьте подключение.'
                      : 'Пока эти изменения есть только на устройстве. После подключения отправим их автоматически.',
                  style: TextStyle(color: colors.onSurfaceVariant),
                ),
              ),
              if (edits.isNotEmpty) ...[
                const SizedBox(height: 12),
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(ctx).height * .42,
                  ),
                  child: ListView.separated(
                    shrinkWrap: true,
                    primary: false,
                    padding: EdgeInsets.zero,
                    itemCount: edits.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (_, index) {
                      final edit = edits[index];
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              edit.title,
                              style: const TextStyle(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              edit.detail,
                              style: TextStyle(
                                color: colors.onSurfaceVariant,
                                fontSize: 14,
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ],
              const SizedBox(height: 20),
              FilledButton(
                onPressed: done
                    ? () => Navigator.maybePop(ctx)
                    : busy
                    ? null
                    : () {
                        setState(() => retried = true);
                        unawaited(model.refresh());
                      },
                child: Text(
                  done
                      ? 'Готово'
                      : busy
                      ? 'Синхронизируем…'
                      : 'Повторить отправку',
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

String _reviewDate(int time) {
  final date = DateTime.fromMillisecondsSinceEpoch(time);
  String two(int value) => value.toString().padLeft(2, '0');
  return '${two(date.day)}.${two(date.month)}.${date.year} · ${two(date.hour)}:${two(date.minute)}';
}

// A due date can pass while the plan or its sheet remains open.
class _ReviewClock extends StatefulWidget {
  const _ReviewClock(this.builder);
  final Widget Function(DateTime now) builder;
  @override
  State<_ReviewClock> createState() => _ReviewClockState();
}

class _ReviewClockState extends State<_ReviewClock> {
  late final Timer timer;
  @override
  void initState() {
    super.initState();
    timer = Timer.periodic(const Duration(seconds: 15), (_) => setState(() {}));
  }

  @override
  void dispose() {
    timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(DateTime.now());
}

class _ReviewSheet extends StatelessWidget {
  const _ReviewSheet(this.model, this.id, this.name, this.check);
  final LearningPlan model;
  final String id;
  final String name;
  final VoidCallback check;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: model,
    builder: (context, _) => _ReviewClock((now) {
      if (!model.history.containsKey(id)) {
        return const Text('Материал больше не доступен в истории.');
      }
      final step = model.reviews[id];
      final canRate = step == null || step.due <= now.millisecondsSinceEpoch;
      Widget choice(int grade, String label) {
        final days = nextReview(step, grade, now).days;
        final delay = switch (days) {
          0 => 'через 10 мин',
          1 => 'через день',
          _ => 'через $days дн.',
        };
        return ListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: Text(label, style: const TextStyle(fontSize: 15)),
          trailing: Text(delay),
          onTap: () => model.rateReview(id, grade),
        );
      }

      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(name, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 12),
          if (canRate) ...[
            const Text(
              'Вспомните ответ или повторите движение без подсказки. Затем сверьтесь с материалом.',
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: check,
              icon: const Icon(LucideIcons.play, size: 16),
              label: const Text('Свериться с материалом'),
            ),
            const SizedBox(height: 16),
            Text(
              'Как удалось вспомнить?',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            choice(1, 'Не вспомнил'),
            choice(3, 'С трудом'),
            choice(4, 'Вспомнил'),
            choice(5, 'Легко'),
            if (step == null || step.days <= 1)
              Text(
                'После первых двух успешных попыток интервалы будут зависеть от ваших оценок.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
          ] else ...[
            const Text('Следующее повторение'),
            const SizedBox(height: 4),
            Text(
              _reviewDate(step.due),
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            const Text(
              'Когда придёт время, откройте «Мой план» → «Обучение» → «По расписанию».',
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Готово'),
            ),
          ],
          if (step != null)
            TextButton(
              onPressed: () {
                model.stopReview(id);
                Navigator.pop(context);
              },
              child: const Text('Отключить повторения'),
            ),
        ],
      );
    }),
  );
}

class _PlanView extends StatelessWidget {
  _PlanView(this.library) {
    for (final copy in library.downloads.copies.values) {
      if (copy.complete) entries[copy.entry.id] = copy.entry;
    }
    for (final item in library.videos) {
      entries[item.id] = item;
    }
    for (final key in model.clips.keys) {
      final item = entries[key.split(':').first];
      if (item != null) entries[key] = item;
    }
  }

  final _VideoLibraryState library;
  final entries = <String, VideoEntry>{};
  LearningPlan get model => library.learning;
  _PlanPage get page => library.planPage;
  bool get managing => page == _PlanPage.catalog || page == _PlanPage.edit;
  late final rooms = {
    for (final chat in library.userChats) chat.id: chat.title,
  };
  late final queue = model.queue.where(entries.containsKey).toList();
  late final completed = model.history.keys.where(entries.containsKey).toList()
    ..sort((a, b) => model.last(b).compareTo(model.last(a)));
  static const tint = Color(0x33ffbe60);

  String title(String id) => model.clips[id]?['name'] ?? entries[id]!.title;
  String room(String id) =>
      rooms[entries[id]!.chatId] ?? _VideoLibraryState.unfiled.title;
  String detail(String id) {
    final clip = model.clips[id];
    return [
      room(id),
      if (clip != null) ...[
        entries[id]!.title,
        '${clipTime(clip['ms'])}–${clipTime(clip['end'])}',
      ],
      if (model.history.containsKey(id)) 'Повторение',
    ].join(' · ');
  }

  IconData icon(String id) => model.clips.containsKey(id)
      ? LucideIcons.scissors
      : entries[id]!.isPost
      ? LucideIcons.fileText
      : entries[id]!.isAudio
      ? LucideIcons.music
      : LucideIcons.video;

  void open(String id, {bool checking = false}) {
    final item = entries[id]!;
    final clip = model.clips[id];
    if (clip == null && (!checking || item.isPost)) {
      library.play(item);
    } else {
      openShared(
        library.context,
        RecordLink(item.id, start: clip?['ms'], end: clip?['end']),
        title(id),
        () => library.api.playback(item.id),
        format: item.format,
        localFile: library.downloads.local(item.id),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final next = page == _PlanPage.next;
    final mobile = !library.desktop;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: mobile ? 16 : 28),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    if (mobile || next || managing)
                      IconButton(
                        tooltip: 'Назад',
                        onPressed: library.backFromPlan,
                        icon: const Icon(LucideIcons.arrowLeft, size: 19),
                      ),
                    Expanded(
                      child: Text(
                        managing
                            ? 'Настроить план'
                            : next
                            ? 'Очередь'
                            : 'Мой план',
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 19,
                        ),
                      ),
                    ),
                    if (!managing &&
                        page != _PlanPage.collections &&
                        (queue.isNotEmpty || next || completed.isNotEmpty))
                      TextButton(
                        onPressed: () => library.showPlan(_PlanPage.catalog),
                        child: const Text('Настроить'),
                      ),
                  ],
                ),
              ),
              if (model.awaitingConfirmation) _PlanSyncNotice(model),
              if (!next)
                Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: Row(
                    children: [
                      if (managing) ...[
                        tab('Материалы', _PlanPage.catalog),
                        tab('Очередь', _PlanPage.edit, queue.length),
                      ] else ...[
                        tab('Обучение', _PlanPage.current),
                        tab('Пройденные', _PlanPage.history),
                        tab('Подборки', _PlanPage.collections),
                      ],
                    ],
                  ),
                ),
              if (page == _PlanPage.catalog)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: library.searchField(false),
                ),
              Expanded(
                child: KeyedSubtree(
                  key: ValueKey(page),
                  child: switch (page) {
                    _PlanPage.collections => collectionList(context),
                    _PlanPage.current => current(),
                    _PlanPage.history => items(completed, history: true),
                    _PlanPage.next => items(queue.skip(1).toList()),
                    _PlanPage.catalog => catalog(),
                    _PlanPage.edit => editor(),
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<SessionClip> sessionItems(ClipCollection group) => [
    for (final key in group.ids)
      if (entries[key] case final item?)
        if (model.clips[key] case final clip?)
          SessionClip(
            key,
            RecordLink(item.id, start: clip['ms'], end: clip['end']),
            title(key),
            () => library.api.playback(item.id),
            format: item.format,
            localFile: library.downloads.local(item.id),
          ),
  ];
  Widget sessionButton(BuildContext context, ClipCollection c) {
    final items = sessionItems(c);
    final available = items.length;
    final resume = items.indexWhere((item) => item.key == c.resume);
    void start(int at) {
      if (items.isEmpty) return;
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => CollectionPlayer(
            title: c.name,
            items: sessionItems(c),
            startIndex: at,
            plan: model,
            onStep: (key) => model.saveStep(c.id, key),
          ),
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (available < c.ids.length)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              'Доступно $available из ${c.ids.length}. Недоступные фрагменты будут пропущены.',
            ),
          ),
        FilledButton.icon(
          icon: const Icon(LucideIcons.play, size: 16),
          label: Text(
            resume < 0
                ? 'Начать занятие'
                : 'Продолжить · ${resume + 1} из $available',
          ),
          onPressed: available == 0
              ? null
              : () => start(resume < 0 ? 0 : resume),
        ),
        if (available > 0)
          ListenableBuilder(
            listenable: library.downloads,
            builder: (context, _) {
              final store = library.downloads;
              final batch = store.plan(items.map((clip) => entries[clip.key]!));
              if (batch.missing.isEmpty) {
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Text(
                    available == c.ids.length
                        ? 'Готово без сети'
                        : 'Доступные записи скачаны',
                    textAlign: TextAlign.center,
                  ),
                );
              }
              final active = store.activeGroup == c.id;
              final size = _DownloadsView.size;
              final done = batch.total - batch.remaining;
              final failed = batch.missing.any(
                (entry) => store.copies[entry.id]?.error != null,
              );
              return Column(
                children: [
                  if (active)
                    LinearProgressIndicator(value: done / batch.total),
                  TextButton.icon(
                    icon: Icon(
                      active ? LucideIcons.pause : LucideIcons.download,
                      size: 16,
                    ),
                    label: Text(
                      active
                          ? 'Пауза · ${(100 * done / batch.total).floor()} %'
                          : '${done > 0 ? "Докачать подборку" : "Скачать подборку"} · ${size(batch.remaining)}',
                    ),
                    onPressed: active
                        ? store.pauseGroup
                        : store.activeGroup != null
                        ? null
                        : () => store.downloadGroup(
                            c.id,
                            items.map((clip) => entries[clip.key]!),
                          ),
                  ),
                  if (store.shortages[c.id] case final bytes?)
                    Text('Освободите ещё ${size(bytes)} и повторите.'),
                  if (failed && !active)
                    const Text('Скачивание прервалось. Повторите попытку.'),
                  if (store.error case final message?) Text(message),
                ],
              );
            },
          ),
        if (resume > 0)
          TextButton(
            onPressed: () => start(0),
            child: const Text('Начать сначала'),
          ),
      ],
    );
  }

  Widget collectionList(BuildContext context) {
    const hint = Text(
      'Откройте «⋯» рядом с фрагментом записи и выберите «В подборку».',
    );
    return ListView(
      children: [
        if (model.collections.isEmpty) hint,
        for (final c in model.collections.values) ...[
          Row(
            children: [
              const Icon(LucideIcons.listMusic, size: 19),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  c.name,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Text('${c.ids.length}'),
              ActionDots('Действия с подборкой: ${c.name}', [
                (
                  LucideIcons.pencil,
                  'Переименовать',
                  () => collectionName(
                    context,
                    model,
                    heading: 'Переименовать подборку',
                    submit: 'Сохранить',
                    original: c,
                    description: 'Изменится только название подборки.',
                    onSave: (name) => model.renameCollection(c.id, name),
                  ),
                ),
                (
                  LucideIcons.copy,
                  'Создать копию',
                  () => collectionName(
                    context,
                    model,
                    heading: 'Копия подборки',
                    submit: 'Создать копию',
                    original: c,
                    copy: true,
                    description:
                        'Порядок фрагментов из «${c.name}» сохранится. Копию можно менять отдельно.',
                    onSave: (name) => model.copyCollection(c.id, name),
                  ),
                ),
                (
                  LucideIcons.trash2,
                  'Удалить подборку',
                  () async {
                    if (await confirmCollectionAction(
                          context,
                          'Удалить подборку?',
                          '«${c.name}» исчезнет на всех устройствах. Записи и фрагменты сохранятся.',
                          'Удалить',
                        ) &&
                        context.mounted) {
                      model.deleteCollection(c.id);
                    }
                  },
                ),
              ]),
            ],
          ),
          const SizedBox(height: 10),
          if (c.ids.isNotEmpty) sessionButton(context, c),
          if (c.ids.isEmpty)
            hint
          else
            ReorderableListView.builder(
              key: ValueKey(c.id),
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              buildDefaultDragHandles: false,
              itemCount: c.ids.length,
              onReorderItem: (a, b) => model.moveClip(c.id, c.ids[a], b),
              itemBuilder: (ctx, i) {
                final key = c.ids[i],
                    available =
                        entries.containsKey(key) &&
                        model.clips.containsKey(key);
                final name = available ? title(key) : 'Фрагмент недоступен';
                return Row(
                  key: ValueKey(key),
                  children: [
                    if (c.ids.length > 1)
                      ReorderableDragStartListener(
                        index: i,
                        child: const SizedBox.square(
                          dimension: 44,
                          child: Icon(LucideIcons.gripVertical, size: 18),
                        ),
                      ),
                    Expanded(
                      child: ListTile(
                        contentPadding: EdgeInsets.zero,
                        enabled: available,
                        leading: available
                            ? const Icon(LucideIcons.play, size: 16)
                            : null,
                        minLeadingWidth: 16,
                        horizontalTitleGap: 8,
                        title: Text(
                          name,
                          style: const TextStyle(
                            fontWeight: FontWeight.w600,
                            fontSize: 14,
                          ),
                        ),
                        subtitle: Text(
                          available
                              ? detail(key)
                              : 'Исходник удалён или недоступен',
                          style: const TextStyle(fontSize: 12),
                        ),
                        onTap: available ? () => open(key) : null,
                      ),
                    ),
                    IconButton(
                      tooltip: 'Убрать из подборки: $name',
                      icon: const Icon(LucideIcons.x, size: 17),
                      onPressed: () async {
                        if (await confirmCollectionAction(
                              context,
                              'Убрать из подборки?',
                              '«$name» исчезнет из подборки «${c.name}». Исходная запись и план сохранятся.',
                              'Убрать',
                            ) &&
                            context.mounted) {
                          model.removeClip(c.id, key);
                        }
                      },
                    ),
                  ],
                );
              },
            ),
          const SizedBox(height: 20),
        ],
      ],
    );
  }

  Widget tab(String text, _PlanPage target, [int? count]) => Expanded(
    child: Semantics(
      selected: page == target,
      child: TextButton(
        style: TextButton.styleFrom(
          backgroundColor: page == target ? tint : null,
          padding: const EdgeInsets.symmetric(horizontal: 4),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
        ),
        onPressed: () => library.showPlan(target),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Flexible(child: Text(text)),
            if (count != null) ...[
              const SizedBox(width: 8),
              Text('$count', style: const TextStyle(fontSize: 12)),
            ],
          ],
        ),
      ),
    ),
  );

  void review(String id) {
    panel<void>(
      library.context,
      'Интервальные повторения',
      _ReviewSheet(model, id, title(id), () => open(id, checking: true)),
      bottom: true,
    );
  }

  Widget? schedule() {
    final ids = completed.where(model.reviews.containsKey).toList();
    if (ids.isEmpty) return null;
    final steps = model.reviews;
    int due(String id) => steps[id]!.due;
    ids.sort((a, b) => due(a).compareTo(due(b)));
    return _ReviewClock((now) {
      bool ready(String id) => due(id) <= now.millisecondsSinceEpoch;
      final count = ids.where(ready).length;
      return ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: Text('По расписанию · ${ids.length}'),
        subtitle: Text(
          count > 0
              ? 'Пора повторить · $count'
              : 'Ближайшее ${_reviewDate(due(ids.first))}',
        ),
        children: [
          for (final id in ids)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(icon(id), size: 18),
              title: Text(title(id)),
              subtitle: Text(
                ready(id) ? 'Пора повторить' : _reviewDate(due(id)),
              ),
              trailing: const Icon(LucideIcons.chevronRight, size: 16),
              onTap: () => review(id),
            ),
        ],
      );
    });
  }

  Widget empty(String text, {String? action, Widget? header}) => ListView(
    shrinkWrap: true,
    children: [
      ?header,
      const SizedBox(height: 32),
      const Icon(LucideIcons.listOrdered, size: 27),
      Padding(
        padding: const EdgeInsets.all(14),
        child: Text(text, textAlign: TextAlign.center),
      ),
      if (action != null)
        Center(
          child: OutlinedButton(
            onPressed: () => library.showPlan(_PlanPage.catalog),
            child: Text(action),
          ),
        ),
    ],
  );

  Widget current() {
    final scheduled = schedule();
    if (queue.isEmpty) {
      return empty(
        scheduled != null
            ? 'В ручной очереди пока нет материалов'
            : completed.isEmpty
            ? 'Что будете проходить?'
            : 'Очередь пуста',
        header: scheduled,
        action: 'Составить план',
      );
    }
    final id = queue.first;
    final today = model.today.where(entries.containsKey).toList();
    return ListView(
      children: [
        ?scheduled,
        if (today.isNotEmpty)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text('Повторить сегодня · ${today.length}'),
            children: [
              for (final key in today)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(LucideIcons.play),
                  title: Text(title(key)),
                  subtitle: Text(entries[key]!.title),
                  onTap: () => open(key),
                  trailing: IconButton(
                    tooltip: 'Освоено',
                    icon: const Icon(LucideIcons.check),
                    onPressed: () => model.assess(key, mastered: true),
                  ),
                ),
            ],
          ),
        Container(
          padding: const EdgeInsets.fromLTRB(16, 18, 16, 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: Theme.of(library.context).colorScheme.outlineVariant,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: tint,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(icon(id), size: 22),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title(id),
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          detail(id),
                          style: Theme.of(library.context).textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 22),
              FilledButton(
                onPressed: () => open(id),
                child: const Text('Открыть материал'),
              ),
              const SizedBox(height: 4),
              TextButton.icon(
                onPressed: () => model.complete(id),
                icon: const Icon(LucideIcons.check, size: 16),
                label: Text(
                  model.history.containsKey(id)
                      ? 'Отметить повторение'
                      : 'Отметить пройденным',
                ),
              ),
            ],
          ),
        ),
        if (queue.length > 1)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(LucideIcons.listOrdered, size: 18),
            title: const Text('Посмотреть очередь'),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('${queue.length - 1}'),
                const SizedBox(width: 8),
                const Icon(LucideIcons.chevronRight, size: 16),
              ],
            ),
            onTap: () => library.showPlan(_PlanPage.next),
          ),
      ],
    );
  }

  Widget items(List<String> ids, {bool history = false}) {
    if (ids.isEmpty) {
      return empty(
        history ? 'История пока пуста' : 'В очереди больше нет материалов',
      );
    }
    return ListView.builder(
      itemCount: ids.length,
      itemBuilder: (_, index) {
        final id = ids[index];
        final status = model.history[id]?['reviewed'] == null
            ? 'Пройдено'
            : 'Повторено';
        final stamp = DateTime.fromMillisecondsSinceEpoch(model.last(id));
        final date =
            "${stamp.day.toString().padLeft(2, '0')}.${stamp.month.toString().padLeft(2, '0')}.${stamp.year}";
        return Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(icon(id), size: 18),
              title: Text(title(id)),
              subtitle: Text(history ? '$status · $date' : detail(id)),
              onTap: () => open(id),
              trailing: const Icon(LucideIcons.chevronRight, size: 16),
            ),
            if (history)
              Wrap(
                alignment: WrapAlignment.end,
                children: [
                  TextButton.icon(
                    onPressed: () => review(id),
                    icon: const Icon(LucideIcons.calendar, size: 16),
                    label: Text(
                      model.reviews.containsKey(id)
                          ? 'Расписание'
                          : 'Интервалы',
                    ),
                  ),
                  TextButton(
                    onPressed: () => model.toggle(id),
                    child: Text(
                      model.queue.contains(id)
                          ? 'Убрать из плана'
                          : 'На повторение',
                    ),
                  ),
                ],
              ),
            const Divider(),
          ],
        );
      },
    );
  }

  Widget catalog() {
    final term = library.search.text.trim().toLowerCase();
    final groups = <String, List<String>>{};
    for (final id in entries.keys) {
      if ('${title(id)} ${entries[id]!.title} ${room(id)}'
          .toLowerCase()
          .contains(term)) {
        (groups[entries[id]!.chatId] ??= []).add(id);
      }
    }
    if (groups.isEmpty) {
      return empty(
        term.isEmpty ? 'В чатах пока нет материалов' : 'Ничего не найдено',
      );
    }
    final selected = queue.toSet();
    return ListView(
      children: [
        for (final group in groups.entries)
          ExpansionTile(
            key: ValueKey((term, group.key)),
            tilePadding: EdgeInsets.zero,
            initiallyExpanded:
                term.isNotEmpty || group.key == groups.keys.first,
            title: Text(room(group.value.first)),
            children: [
              for (final id in group.value)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: Icon(icon(id), size: 18),
                  title: Text(title(id)),
                  value: selected.contains(id),
                  subtitle: model.clips.containsKey(id)
                      ? Text(detail(id))
                      : model.history.containsKey(id)
                      ? const Text('Пройдено')
                      : null,
                  onChanged: (_) => model.toggle(id),
                ),
            ],
          ),
      ],
    );
  }

  Widget editor() {
    if (queue.isEmpty) {
      return empty('Очередь пока пуста', action: 'Выбрать материалы');
    }
    return ReorderableListView.builder(
      buildDefaultDragHandles: false,
      itemCount: queue.length,
      onReorderItem: (a, b) => model.move(queue[a], queue[b]),
      itemBuilder: (_, i) {
        final id = queue[i];
        final row = ListTile(
          contentPadding: EdgeInsets.zero,
          tileColor: i == 0 ? tint : null,
          leading: ReorderableDragStartListener(
            index: i,
            child: const Padding(
              padding: EdgeInsets.all(10),
              child: Icon(LucideIcons.gripVertical, size: 18),
            ),
          ),
          title: Text(title(id)),
          subtitle: Text(detail(id)),
          onTap: () => open(id),
          trailing: IconButton(
            tooltip: 'Убрать из плана',
            icon: const Icon(LucideIcons.x, size: 17),
            onPressed: () => model.toggle(id),
          ),
        );
        return CallbackShortcuts(
          key: ValueKey(id),
          bindings: {
            if (i > 0)
              const SingleActivator(
                LogicalKeyboardKey.arrowUp,
                alt: true,
              ): () =>
                  model.move(id, queue[i - 1]),
            if (i + 1 < queue.length)
              const SingleActivator(
                LogicalKeyboardKey.arrowDown,
                alt: true,
              ): () =>
                  model.move(id, queue[i + 1]),
          },
          child: library.desktop
              ? row
              : Slidable(
                  endActionPane: ActionPane(
                    motion: const DrawerMotion(),
                    extentRatio: .25,
                    children: [
                      SlidableAction(
                        onPressed: (_) => model.toggle(id),
                        icon: LucideIcons.x,
                        label: 'Убрать',
                        backgroundColor: Theme.of(
                          library.context,
                        ).colorScheme.error,
                      ),
                    ],
                  ),
                  child: row,
                ),
        );
      },
    );
  }
}
