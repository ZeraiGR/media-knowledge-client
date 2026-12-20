import 'dart:convert';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'design.dart';
import 'collection_panels.dart';
import 'fragment_editor.dart';
import 'record_timeline.dart';
import 'record_tabs.dart';
import 'transcript_search.dart';
import 'transcript_sync.dart';
import 'learning_plan.dart';
import 'local_speech.dart';

class RecordNotes extends StatefulWidget {
  const RecordNotes({
    super.key,
    required this.id,
    required this.title,
    required this.prefs,
    required this.position,
    required this.seek,
    required this.editClip,
    required this.playClip,
    this.onRepeat,
    this.repeating,
    required this.initialTab,
    required this.onTab,
    required this.duration,
    required this.onChanged,
    required this.share,
    this.onEdit,
    this.saveNotes,
    this.readerNotes,
    this.localPath,
    this.newSpeech,
    this.transcriptSync,
    this.onTranscriptChanged,
    this.learning,
  });
  final Future<void> Function(List<Annotation>)? saveNotes;
  final List<Annotation> Function()? readerNotes;
  final LearningPlan? learning;
  final String id, title;
  final int duration;
  final int? initialTab;
  final ValueChanged<int> onTab;
  final VoidCallback onChanged;
  final String? localPath;
  final LocalSpeech Function()? newSpeech;
  final TranscriptSync? transcriptSync;
  final VoidCallback? onTranscriptChanged;
  final VoidCallback? onEdit;
  final ValueChanged<Annotation?> share;
  final SharedPreferences prefs;
  final Duration Function() position;
  final ValueChanged<double> seek;
  final Future<Annotation?> Function(Annotation?) editClip;
  final void Function(int, int) playClip;
  final ValueChanged<Annotation?>? onRepeat;
  final Annotation? repeating;
  @override
  State<RecordNotes> createState() => _RecordNotesState();
}

class _RecordNotesState extends State<RecordNotes> {
  List<Annotation> _items() =>
      widget.readerNotes?.call() ?? annotations(widget.prefs, widget.id);
  late RecordTabs tabs = widget.readerNotes != null
      ? RecordTabs([0], {})
      : RecordTabs.load(widget.prefs);
  late int tab = tabs.visible.contains(widget.initialTab)
      ? widget.initialTab!
      : tabs.visible.first;
  late List<Annotation> items = _items();

  @override
  void initState() {
    super.initState();
    widget.transcriptSync?.addListener(_reloadTranscript);
    RecordTabs.changes(widget.prefs).addListener(_reloadTabs);
  }

  void _reloadTabs() {
    if (widget.readerNotes != null) return;
    setState(() {
      tabs = RecordTabs.load(widget.prefs);
      if (!tabs.visible.contains(tab)) tab = tabs.visible.first;
    });
  }

  @override
  void didUpdateWidget(RecordNotes oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.transcriptSync != widget.transcriptSync) {
      oldWidget.transcriptSync?.removeListener(_reloadTranscript);
      widget.transcriptSync?.addListener(_reloadTranscript);
      transcript = _currentTranscript();
    }
    if (oldWidget.prefs != widget.prefs) {
      RecordTabs.changes(oldWidget.prefs).removeListener(_reloadTabs);
      RecordTabs.changes(widget.prefs).addListener(_reloadTabs);
      _reloadTabs();
    }
    if (widget.saveNotes != null) items = _items();
  }

  final scroll = ScrollController();
  final tabKeys = List.generate(tabNames.length, (_) => GlobalKey());
  String get key => 'video.annotations.${widget.id}';
  String get transcriptKey => 'video.transcript.${widget.id}';
  void _reloadTranscript() {
    if (mounted) setState(() => transcript = _currentTranscript());
  }

  late List<Annotation> transcript = _currentTranscript();
  List<Annotation> _currentTranscript() => widget.readerNotes != null
      ? []
      : widget.transcriptSync?.items ??
            [
              for (final cue in readTranscript(widget.prefs, widget.id))
                {'ms': cue.ms, 'name': cue.text},
            ];

  @override
  void dispose() {
    widget.transcriptSync?.removeListener(_reloadTranscript);
    speech?.cancel();
    RecordTabs.changes(widget.prefs).removeListener(_reloadTabs);
    scroll.dispose();
    super.dispose();
  }

  void select(int id) {
    widget.onTab(id);
    setState(() => tab = id);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = tabKeys[id].currentContext;
      if (ctx != null && scroll.hasClients) {
        scroll.position.ensureVisible(
          ctx.findRenderObject()!,
          alignment: .5,
          duration: const Duration(milliseconds: 180),
        );
      }
    });
  }

  Future<void> settings() async {
    final next = await chooseTabs(context, widget.prefs);
    if (!mounted || next == null) return;
    tabs = next;
    select(tabs.visible.contains(tab) ? tab : tabs.visible.first);
  }

  void failure(String text) {
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  Future<void> persist(List<Annotation> next) async {
    next.sort((a, b) => (a['ms'] as int).compareTo(b['ms']));
    try {
      if (widget.saveNotes case final save?) {
        await save(next);
      } else if (!await widget.prefs.setStringList(
        key,
        next.map(jsonEncode).toList(),
      )) {
        throw StateError('Write failed');
      }
      if (!mounted) return;
      setState(() => items = _items());
      widget.onChanged();
      return;
    } catch (_) {}
    failure('Не удалось сохранить изменения.');
  }

  Future<void> edit([Annotation? original]) async {
    final entry = tab == 2
        ? await widget.editClip(original)
        : await editText(original);
    if (mounted && entry != null) {
      final next = _items();
      final index = original == null
          ? -1
          : next.indexWhere((e) => mapEquals(e, original));
      if (index >= 0) {
        final id = next.removeAt(index)['id'];
        if (id != null) entry['id'] = id;
      }
      // An incoming edit during the sheet must not be overwritten.
      await persist([...next, entry]);
    }
  }

  Future<Annotation?> editText(Annotation? old) async {
    final note = tab == 0;
    final ms = old?['ms'] as int? ?? widget.position().inMilliseconds;
    var time = clipTime(ms);
    var name = old?['name'] as String? ?? '';
    String? error;
    return panel<Annotation>(
      context,
      note
          ? (old == null ? 'Новая заметка' : 'Редактировать заметку')
          : (old == null ? 'Новая метка' : 'Редактировать метку'),
      StatefulBuilder(
        builder: (ctx, update) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (note)
              FieldLabel('Начало · ${clipTime(ms)}')
            else ...[
              const FieldLabel('Время'),
              TextFormField(
                initialValue: time,
                onChanged: (value) => time = value,
                decoration: InputDecoration(errorText: error),
              ),
              const SizedBox(height: 12),
            ],
            TextFormField(
              initialValue: name,
              autofocus: true,
              maxLines: note ? 4 : 1,
              decoration: InputDecoration(
                hintText: note ? 'Текст заметки' : 'Название',
              ),
              onChanged: (s) => name = s.trim(),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () {
                final at = parseClipTime(time);
                if (at == null ||
                    at > widget.duration ||
                    !note && at == widget.duration) {
                  update(() => error = 'Укажите время внутри записи.');
                  return;
                }
                Navigator.pop(ctx, {
                  'ms': at,
                  'tab': tab,
                  'name': name.isEmpty ? clipTime(at) : name,
                });
              },
              child: const Text('Сохранить'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> remove(Annotation item) async {
    final ok = await panel<bool>(
      context,
      ['Удалить заметку?', 'Удалить метку?', 'Удалить фрагмент?'][tab],
      Builder(
        builder: (ctx) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(item['name'], maxLines: 3, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 18),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Удалить'),
            ),
            const SizedBox(height: 8),
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Отмена'),
            ),
          ],
        ),
      ),
      bottom: true,
    );
    if (ok == true && mounted) {
      final next = _items();
      final index = next.indexWhere((e) => mapEquals(e, item));
      if (index < 0) return failure('Запись изменилась. Проверьте её ещё раз.');
      await persist(next..removeAt(index));
    }
  }

  LocalSpeech? speech;
  String? phase;
  double? fraction;

  Future<void> resolveTranscript() async {
    final sync = widget.transcriptSync!;
    final remote = sync.conflict;
    if (remote == null) return;
    final here = sync.items;
    final other = remote.items;
    int i = 0;
    while (i < here.length &&
        i < other.length &&
        mapEquals(here[i], other[i])) {
      i++;
    }
    Widget sample(String label, List<Annotation> lines) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 16),
        FieldLabel('$label · ${lines.length}'),
        Text(
          i < lines.length
              ? "${clipTime(lines[i]['ms'])}  ${lines[i]['name']}"
              : 'Конец текста',
          maxLines: 5,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    );
    final local = await panel<bool>(
      context,
      'Какой текст оставить?',
      Builder(
        builder: (ctx) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Показано первое отличие. Выбранная версия заменит весь текст на ваших устройствах.',
            ),
            sample('На этом устройстве', here),
            sample('На сервере', other),
            const SizedBox(height: 20),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Оставить с этого устройства'),
            ),
            const SizedBox(height: 8),
            OutlinedButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Взять с сервера'),
            ),
          ],
        ),
      ),
      bottom: true,
    );
    if (local == null || !mounted) return;
    if (sync.conflict != remote) {
      return failure('Текст изменился. Сравните версии ещё раз.');
    }
    try {
      await sync.resolve(remote, keepLocal: local);
    } catch (_) {
      failure('Не удалось сохранить выбор.');
    }
  }

  Future<void> correctCue(int index) async {
    final before = transcript;
    final baseVersion = widget.transcriptSync?.version;
    final original = before[index];
    final id = widget.id;
    var draft = original['name'] as String;
    final value = await panel<String>(
      context,
      'Исправить реплику',
      StatefulBuilder(
        builder: (ctx, update) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FieldLabel('Начало · ${clipTime(original['ms'])}'),
              TextFormField(
                initialValue: original['name'],
                autofocus: true,
                minLines: 2,
                maxLines: 6,
                decoration: const InputDecoration(hintText: 'Текст реплики'),
                onChanged: (text) => update(() => draft = text.trim()),
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: draft.isEmpty || draft == original['name']
                    ? null
                    : () => Navigator.pop(ctx, draft),
                child: const Text('Сохранить'),
              ),
            ],
          );
        },
      ),
      bottom: true,
    );
    if (!mounted || value == null || value == original['name']) return;
    if (widget.id != id || (baseVersion == null && transcript != before)) {
      return failure('Транскрипция изменилась. Откройте реплику ещё раз.');
    }
    final rows = [...before];
    rows[index] = {...original, 'name': value};
    try {
      await saveTranscript(rows, replaceAll: false, baseVersion: baseVersion);
    } catch (_) {
      failure('Не удалось сохранить исправление.');
    }
  }

  Future<void> saveTranscript(
    List<Annotation> rows, {
    bool replaceAll = true,
    int? baseVersion,
  }) async {
    if (!mounted) return;
    baseVersion ??= widget.transcriptSync?.version;
    if (replaceAll && transcript.isNotEmpty) {
      final confirmed = await panel<bool>(
        context,
        'Заменить транскрипцию?',
        Builder(
          builder: (ctx) => FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Заменить'),
          ),
        ),
        bottom: true,
      );
      if (confirmed != true || !mounted) return;
    }
    if (widget.transcriptSync case final sync?) {
      await sync.save(rows, baseVersion: baseVersion);
      return;
    }
    if (!await widget.prefs.setStringList(
      transcriptKey,
      rows.map(jsonEncode).toList(),
    )) {
      throw const FormatException();
    }
    if (mounted) {
      setState(() => transcript = rows);
      widget.onTranscriptChanged?.call();
    }
  }

  Future<bool> confirmModel() async {
    if (!mounted) return false;
    return await panel<bool>(
          context,
          'Распознавание на Mac',
          Builder(
            builder: (ctx) => Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Для русского языка нужна модель Whisper base. Она загрузится один раз с Hugging Face. Распознавание пройдёт на Mac. Текст синхронизируется через закрытый сервер между вашими устройствами.',
                ),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('Скачать модель · 141 МиБ'),
                ),
              ],
            ),
          ),
          bottom: true,
        ) ??
        false;
  }

  Future<void> recognize() async {
    if (speech != null || widget.localPath == null) return;
    final task = widget.newSpeech!();
    final id = widget.id;
    setState(() {
      speech = task;
      phase = 'Подготовка';
      fraction = null;
    });
    void update(String label, double percent) {
      if (!mounted || speech != task) return;
      if (phase == label &&
          fraction != null &&
          (fraction! * 100).floor() == (percent * 100).floor()) {
        return;
      }
      setState(() {
        phase = label;
        fraction = percent;
      });
    }

    try {
      final rows = await task.run(
        widget.localPath!,
        widget.duration,
        confirmModel,
        (value) => update('Загрузка модели', value),
        (value) => update('Распознавание', value),
      );
      if (!mounted || speech != task || widget.id != id) return;
      if (rows.isEmpty) {
        failure('Не удалось найти речь в записи.');
        return;
      }
      await saveTranscript(rows);
    } catch (_) {
      if (speech == task && !task.cancelled) {
        failure(
          phase == 'Распознавание'
              ? 'Не удалось распознать речь. Проверьте скачанную запись.'
              : 'Не удалось подготовить модель. Проверьте соединение и место на диске.',
        );
      }
    } finally {
      if (mounted && speech == task) setState(() => speech = null);
    }
  }

  Future<void> subtitles() async {
    try {
      final file = await openFile(
        acceptedTypeGroups: const [
          XTypeGroup(
            label: 'Субтитры',
            extensions: ['srt', 'vtt'],
            mimeTypes: ['text/vtt', 'application/x-subrip', 'text/plain'],
            uniformTypeIdentifiers: ['public.text', 'public.data'],
          ),
        ],
      );
      if (file == null) return;
      if (await file.length() > 1024 * 1024) throw const FormatException();
      final rows = parseSubtitles(await file.readAsString(), widget.duration);
      if (rows.isEmpty) throw const FormatException();
      await saveTranscript(rows);
    } catch (_) {
      failure(
        'Выберите файл SRT или WebVTT в UTF-8 до 1 МБ с тайм-кодами этой записи.',
      );
    }
  }

  Widget tabsRow(bool desktop) {
    Widget arrow(int sign) => IconButton(
      tooltip: sign < 0 ? 'Предыдущие вкладки' : 'Следующие вкладки',
      icon: Icon(
        sign < 0 ? LucideIcons.chevronLeft : LucideIcons.chevronRight,
        size: 14,
      ),
      onPressed: () => scroll.animateTo(
        (scroll.offset + sign * 135).clamp(0, scroll.position.maxScrollExtent),
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
      ),
    );
    return LayoutBuilder(
      builder: (ctx, bounds) {
        final arrows =
            desktop &&
            bounds.maxWidth < tabs.visible.length * 112 + 40 &&
            bounds.maxWidth >= 320;
        return Row(
          children: [
            if (arrows) arrow(-1),
            Expanded(
              child: SingleChildScrollView(
                controller: scroll,
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final id in tabs.visible)
                      TextButton(
                        key: tabKeys[id],
                        onPressed: () => select(id),
                        style: TextButton.styleFrom(
                          backgroundColor: id == tab
                              ? const Color(0x33ffbe60)
                              : null,
                          minimumSize: Size(0, desktop ? 36 : 44),
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(6),
                          ),
                        ),
                        child: Row(
                          children: [
                            Text(
                              tabNames[id],
                              style: const TextStyle(fontSize: 13),
                            ),
                            if (id != 3) ...[
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(12),
                                  color: Theme.of(context).colorScheme.onSurface
                                      .withValues(alpha: id == tab ? .15 : .06),
                                ),
                                child: Text(
                                  items
                                      .where((e) => e['tab'] == id)
                                      .length
                                      .toString(),
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ),
            if (arrows) arrow(1),
            IconButton(
              tooltip: 'Настроить вкладки',
              onPressed: settings,
              icon: const Icon(LucideIcons.slidersHorizontal, size: 16),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final desktop = isDesktopPlatform(Theme.of(context).platform);
    final sync = widget.transcriptSync;
    final editable = speech == null && sync?.conflict == null;
    final visible = tab == 3
        ? transcript
        : items.where((e) => e['tab'] == tab).toList();
    return ListView.builder(
      padding: EdgeInsets.fromLTRB(20, desktop ? 12 : 8, 20, 8),
      itemCount: visible.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.title,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (widget.readerNotes == null)
                    ActionDots('Действия с записью', [
                      (
                        LucideIcons.share2,
                        'Поделиться',
                        () => widget.share(null),
                      ),
                      if (widget.onEdit != null)
                        (LucideIcons.pencil, 'Редактировать', widget.onEdit!),
                    ]),
                ],
              ),
              const SizedBox(height: 8),
              const Divider(),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: widget.readerNotes == null
                    ? tabsRow(desktop)
                    : const Text('Мои заметки видны только мне'),
              ),
              const Divider(),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      tab == 3 ? 'Транскрипция' : '${tabNames[tab]} к записи',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                  if (tab == 3)
                    TextButton(
                      onPressed: editable ? subtitles : null,
                      child: const Text('Импорт SRT/VTT'),
                    )
                  else
                    IconButton(
                      tooltip: 'Добавить',
                      onPressed: edit,
                      icon: const Icon(LucideIcons.plus, size: 18),
                    ),
                ],
              ),
              if (tab == 3 && sync != null && widget.readerNotes == null)
                if (sync.conflict != null)
                  Row(
                    children: [
                      const Expanded(child: Text('Есть две версии текста')),
                      TextButton(
                        onPressed: resolveTranscript,
                        child: const Text('Сравнить'),
                      ),
                    ],
                  )
                else if (sync.pending)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      sync.tooLarge
                          ? 'Текст сохранён здесь. Для синхронизации сократите его до 1 МиБ.'
                          : 'Сохранено здесь. Ожидается синхронизация.',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
              if (tab == 3 &&
                  widget.readerNotes == null &&
                  widget.newSpeech != null) ...[
                if (speech != null) ...[
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          fraction == null
                              ? phase!
                              : '$phase · ${(fraction! * 100).floor()} %',
                        ),
                      ),
                      TextButton(
                        onPressed: () {
                          speech?.cancel();
                          setState(() => speech = null);
                        },
                        child: const Text('Отменить'),
                      ),
                    ],
                  ),
                  LinearProgressIndicator(
                    value: fraction == 0 ? null : fraction,
                  ),
                ] else if (widget.localPath != null)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      icon: const Icon(LucideIcons.audioLines, size: 16),
                      onPressed: editable ? recognize : null,
                      label: const Text('Распознать на Mac'),
                    ),
                  )
                else if (visible.isEmpty)
                  const Text(
                    'Чтобы распознать речь на Mac, скачайте запись в чате и откройте её снова.',
                  ),
              ] else if (tab == 3 && visible.isEmpty)
                const Text(
                  'Загрузите файл субтитров, чтобы переходить к нужным репликам.',
                ),
            ],
          );
        }
        final e = visible[index - 1];
        final repeating =
            tab == 2 &&
            widget.repeating != null &&
            widget.repeating!['id'] == e['id'] &&
            widget.repeating!['ms'] == e['ms'] &&
            widget.repeating!['end'] == e['end'];
        return Column(
          children: [
            InkWell(
              onTap: () => tab == 2
                  ? widget.playClip(e['ms'], e['end'])
                  : widget.seek((e['ms'] as int).toDouble()),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Row(
                  children: [
                    if (tab == 2)
                      Icon(
                        repeating ? Icons.repeat : LucideIcons.play,
                        size: 16,
                      )
                    else
                      Text(
                        clipTime(e['ms']),
                        style: const TextStyle(fontSize: 11),
                      ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        e['name'],
                        maxLines: tab == 3
                            ? null
                            : tab == 2
                            ? 1
                            : 2,
                        overflow: tab == 3 ? null : TextOverflow.ellipsis,
                        style: tab == 2
                            ? const TextStyle(
                                fontWeight: FontWeight.w600,
                                fontSize: 13,
                              )
                            : null,
                      ),
                    ),
                    if (tab == 2) ...[
                      const SizedBox(width: 6),
                      Text(
                        '${clipTime(e["ms"])}–${clipTime(e["end"])}',
                        style: TextStyle(
                          fontSize: 12,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    if (tab == 2)
                      ListenableBuilder(
                        listenable: widget.learning ?? scroll,
                        builder: (context, _) {
                          final key = '${widget.id}:${e['id']}';
                          final queued =
                              widget.learning?.queue.contains(key) ?? false;
                          return ActionDots(
                            'Действия с фрагментом: ${e['name']}',
                            [
                              if (widget.onRepeat case final repeat?)
                                (
                                  Icons.repeat,
                                  repeating
                                      ? 'Выключить повтор'
                                      : 'Повторять по кругу',
                                  () => repeat(repeating ? null : e),
                                ),
                              if (widget.learning case final model?
                                  when e['id'] != null)
                                (
                                  LucideIcons.bookmark,
                                  'В подборку',
                                  () => collectClip(context, model, key, e),
                                ),
                              if (widget.learning case final model?
                                  when e['id'] != null)
                                (
                                  queued
                                      ? LucideIcons.listMinus
                                      : LucideIcons.listPlus,
                                  queued
                                      ? 'Убрать из плана'
                                      : model.history.containsKey(key)
                                      ? 'На повторение'
                                      : 'В план',
                                  () => model.toggle(key, clip: e),
                                ),
                              (
                                LucideIcons.share2,
                                'Поделиться',
                                () => widget.share(e),
                              ),
                              (
                                LucideIcons.pencil,
                                'Редактировать',
                                () => edit(e),
                              ),
                              (
                                LucideIcons.trash2,
                                'Удалить фрагмент',
                                () => remove(e),
                              ),
                            ],
                          );
                        },
                      )
                    else if (tab == 3)
                      IconButton(
                        tooltip: 'Исправить реплику',
                        onPressed: editable
                            ? () => correctCue(index - 1)
                            : null,
                        icon: const Icon(LucideIcons.pencil, size: 16),
                      )
                    else ...[
                      IconButton(
                        tooltip: [
                          'Редактировать заметку',
                          'Редактировать метку',
                        ][tab],
                        onPressed: () => edit(e),
                        icon: const Icon(LucideIcons.pencil, size: 16),
                      ),
                      IconButton(
                        tooltip: 'Удалить',
                        onPressed: () => remove(e),
                        icon: const Icon(LucideIcons.trash2, size: 15),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            const Divider(),
          ],
        );
      },
    );
  }
}

List<Annotation> parseSubtitles(String source, int duration) {
  final rows = <Annotation>[];
  for (final block
      in source.replaceAll('\r', '').split(RegExp(r'\n[ \t]*\n'))) {
    final lines = block.split('\n');
    final index = lines.indexWhere((line) => line.contains('-->'));
    if (index < 0) continue;
    final ms = parseClipTime(lines[index].split('-->').first.trim());
    final name = lines.skip(index + 1).join(' ').trim();
    if (ms != null && ms < duration && name.isNotEmpty) {
      rows.add({'ms': ms, 'name': name});
    }
  }
  return rows;
}
