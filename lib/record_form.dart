import 'dart:async';
import 'dart:io';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter/services.dart';
import 'design.dart';
import 'video_previews.dart';
import 'library_api.dart';

// Only this type owns a temporary copy. Desktop paths refer to the original.
class AndroidVideoFile extends XFile {
  AndroidVideoFile._(super.path, this.name);

  @override
  final String name;

  static Future<AndroidVideoFile?> pick() async {
    final metadata = await const MethodChannel(
      'media_knowledge/video',
    ).invokeMapMethod<String, String>('pick');
    if (metadata == null) return null;
    return AndroidVideoFile._(metadata['path']!, metadata['name']!);
  }

  Future<void> discard() async {
    try {
      await File(path).delete();
    } on FileSystemException {
      // The copy may already be gone.
    }
  }
}

Future<void> cacheCover(XFile source, String id) async {
  Future<String> local() async => source.path;
  await Future.wait([
    videoPreview(id, VideoPreview.cover, local),
    videoPreview(id, VideoPreview.strip, local),
  ]);
}

class RecordForm extends StatefulWidget {
  const RecordForm(this.api, this.chat, {super.key});
  final LibraryApi api;
  final Chat chat;
  @override
  State<RecordForm> createState() => _RecordFormState();
}

class _RecordFormState extends State<RecordForm> {
  final title = TextEditingController(), description = TextEditingController();
  XFile? file;
  String? error;
  int size = 0;
  bool busy = false;
  bool picking = false;
  double progress = 0;
  UploadedRecording? pending;
  String suggested = '';
  @override
  void dispose() {
    if (!busy && pending != null && pending!.etags.isNotEmpty) {
      unawaited(widget.api.abort(pending!.id));
    }
    if (file case AndroidVideoFile temp) unawaited(temp.discard());
    title.dispose();
    description.dispose();
    super.dispose();
  }

  Future<void> pick() async {
    if (picking || busy || pending != null) return;
    setState(() {
      picking = true;
      error = null;
    });
    XFile? selected;
    try {
      selected = Platform.isAndroid
          ? await AndroidVideoFile.pick()
          : await openFile(
              acceptedTypeGroups: const [
                XTypeGroup(
                  label: 'Аудио или видео',
                  extensions: ['mp4', 'mp3', 'm4a', 'wav'],
                  mimeTypes: [
                    'video/mp4',
                    'audio/mpeg',
                    'audio/mp4',
                    'audio/wav',
                    'audio/x-wav',
                  ],
                  uniformTypeIdentifiers: [
                    'public.mpeg-4',
                    'public.mp3',
                    'public.mpeg-4-audio',
                    'com.microsoft.waveform-audio',
                  ],
                ),
              ],
            );
      if (selected == null || !mounted) return;
      final length = await selected.length();
      if (!mounted) return;
      if (length <= 0 || mediaFormat(selected.name) == null) {
        setState(() => error = 'Выберите непустой файл. $fileHint.');
        return;
      }
      final name = String.fromCharCodes(
        selected.name
            .substring(0, selected.name.length - 4)
            .trim()
            .runes
            .take(180),
      );
      if (file case AndroidVideoFile temp) unawaited(temp.discard());
      setState(() {
        file = selected;
        size = length;
        error = null;
        if (title.text.trim().isEmpty || title.text == suggested) {
          title.text = name;
        }
        suggested = name;
      });
    } on PlatformException catch (e) {
      if (mounted) {
        setState(
          () => error = switch (e.code) {
            'invalid' => 'Выберите непустой файл. $fileHint.',
            'space' =>
              'Не хватает места для временной копии файла. Освободите место и повторите попытку.',
            _ => 'Не удалось прочитать файл. Выберите его ещё раз.',
          },
        );
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => error = 'Не удалось прочитать файл. Выберите его ещё раз.',
        );
      }
    } finally {
      if (selected is AndroidVideoFile && !identical(file, selected)) {
        await selected.discard();
      }
      if (mounted) setState(() => picking = false);
    }
  }

  Future<void> save() async {
    if (busy || picking) return;
    FocusScope.of(context).unfocus();
    if (file == null || title.text.trim().isEmpty) {
      setState(() => error = 'Укажите название и выберите файл.');
      return;
    }
    setState(() {
      busy = true;
      progress = 0;
      error = null;
    });
    try {
      pending ??= await widget.api.upload(
        file!,
        (v) {
          if (mounted) setState(() => progress = v);
        },
        nameOverride: title.text.trim(),
        description: description.text.trim(),
        chatId: widget.chat.id,
      );
      if (!mounted) return;
      setState(() {});
      await widget.api.complete(pending!.id, etags: pending!.etags);
      if (!pending!.isAudio) {
        await cacheCover(
          file!,
          pending!.id,
        ).timeout(const Duration(seconds: 3), onTimeout: () {});
      }
      if (mounted) Navigator.pop(context, pending);
    } catch (e) {
      if (mounted) {
        setState(() {
          busy = false;
          error = pending != null
              ? 'Файл передан. Повторите подтверждение.'
              : e is LibraryError
              ? e.message
              : 'Не удалось добавить запись. Повторите попытку.';
        });
      }
    }
  }

  Future<void> back() async {
    if (busy) return;
    if (file != null || title.text.isNotEmpty || description.text.isNotEmpty) {
      final leave = await confirmDiscard(context, pending: pending != null);
      if (leave != true || !mounted) return;
    }
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final locked = busy || picking || pending != null;
    final colors = Theme.of(context).colorScheme;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) back();
      },
      child: Scaffold(
        appBar: AppBar(
          toolbarHeight: 44,
          leadingWidth: 66,
          leading: IconButton(
            padding: const EdgeInsets.only(left: 18),
            onPressed: busy ? null : back,
            tooltip: 'Назад',
            icon: const Icon(LucideIcons.arrowLeft, size: 18),
          ),
          title: const Text('Добавить запись'),
          bottom: const PreferredSize(
            preferredSize: Size.fromHeight(1),
            child: Divider(),
          ),
        ),
        body: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 620),
              child: Column(
                children: [
                  Expanded(
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(16, 18, 16, 24),
                      children: [
                        const FieldLabel('Название'),
                        TextField(
                          controller: title,
                          enabled: !locked,
                          maxLength: 180,
                          decoration: const InputDecoration(counterText: ''),
                        ),
                        const SizedBox(height: 14),
                        const FieldLabel('Аудио или видео'),
                        if (file == null)
                          CustomPaint(
                            foregroundPainter: _DropBorder(
                              colors.onSurfaceVariant,
                            ),
                            child: Material(
                              color: colors.surfaceContainer,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                              child: InkWell(
                                onTap: picking ? null : pick,
                                borderRadius: BorderRadius.circular(12),
                                child: Container(
                                  constraints: const BoxConstraints(
                                    minHeight: 114,
                                  ),
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      Container(
                                        width: 40,
                                        height: 40,
                                        decoration: BoxDecoration(
                                          color: const Color(0xffe7edf2),
                                          borderRadius: BorderRadius.circular(
                                            12,
                                          ),
                                        ),
                                        child: const Icon(
                                          LucideIcons.cloudUpload,
                                          size: 22,
                                          color: Color(0xff8793a2),
                                        ),
                                      ),
                                      const SizedBox(height: 8),
                                      const Text(
                                        'Выбрать файл',
                                        style: TextStyle(
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        fileHint,
                                        style: Theme.of(
                                          context,
                                        ).textTheme.bodySmall,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          )
                        else
                          Container(
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: colors.surfaceContainer,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: colors.outlineVariant),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Icon(
                                  mediaFormat(file!.name) == 'mp4'
                                      ? LucideIcons.fileVideoCamera
                                      : LucideIcons.music,
                                  size: 24,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        file!.name,
                                        style: const TextStyle(
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      Text(
                                        size >= 1 << 30
                                            ? '${(size / (1 << 30)).toStringAsFixed(2).replaceFirst('.', ',')} ГиБ'
                                            : size < 1048576
                                            ? '${(size / 1024).ceil()} КБ'
                                            : '${(size / 1048576).toStringAsFixed(1)} МБ',
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: colors.onSurfaceVariant,
                                        ),
                                      ),
                                      if (!locked) const SizedBox(height: 8),
                                      if (!locked)
                                        OutlinedButton(
                                          onPressed: pick,
                                          style: OutlinedButton.styleFrom(
                                            shape: RoundedRectangleBorder(
                                              borderRadius:
                                                  BorderRadius.circular(6),
                                            ),
                                          ),
                                          child: const Text('Заменить файл'),
                                        ),
                                    ],
                                  ),
                                ),
                                if (!locked)
                                  IconButton(
                                    tooltip: 'Убрать выбранный файл',
                                    onPressed: () => setState(() {
                                      if (file case AndroidVideoFile temp) {
                                        unawaited(temp.discard());
                                      }
                                      file = null;
                                      error = null;
                                    }),
                                    icon: const Icon(LucideIcons.x, size: 16),
                                  ),
                              ],
                            ),
                          ),
                        const SizedBox(height: 14),
                        const FieldLabel('Описание'),
                        TextField(
                          controller: description,
                          style: const TextStyle(fontSize: 16, height: 1.3),
                          enabled: !locked,
                          maxLength: 600,
                          minLines: 3,
                          maxLines: 8,
                          decoration: const InputDecoration(counterText: ''),
                        ),
                      ],
                    ),
                  ),
                  const Divider(),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 10,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (error != null) ...[
                          Text(error!, style: TextStyle(color: colors.error)),
                          const SizedBox(height: 12),
                        ],
                        if (busy || picking)
                          UploadProgress(
                            label: picking
                                ? 'Подготовка файла…'
                                : pending != null
                                ? 'Подтверждаем…'
                                : 'Загрузка',
                            progress: picking || pending != null
                                ? null
                                : progress,
                          )
                        else
                          FilledButton(
                            onPressed: save,
                            child: Text(
                              pending != null
                                  ? 'Повторить подтверждение'
                                  : 'Сохранить',
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class UploadProgress extends StatelessWidget {
  const UploadProgress({
    super.key,
    required this.label,
    required this.progress,
  });
  final String label;
  final double? progress;

  @override
  Widget build(BuildContext context) {
    final value = progress;
    return SizedBox(
      height: 44,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              if (value != null) Text('${(value * 100).floor()} %'),
            ],
          ),
          const SizedBox(height: 10),
          TweenAnimationBuilder<double>(
            tween: Tween(end: value ?? 0),
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 180),
            builder: (_, v, _) => LinearProgressIndicator(
              value: value == null ? null : v,
              minHeight: 6,
              borderRadius: BorderRadius.circular(6),
              color: const Color(0xffffbe60),
              backgroundColor: Theme.of(
                context,
              ).colorScheme.onSurface.withValues(alpha: .06),
            ),
          ),
        ],
      ),
    );
  }
}

class _DropBorder extends CustomPainter {
  const _DropBorder(this.color);
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          (Offset.zero & size).deflate(.5),
          const Radius.circular(12),
        ),
      );
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..color = color
      ..strokeWidth = 1;
    for (final m in path.computeMetrics()) {
      for (double start = 0; start < m.length; start += 5) {
        canvas.drawPath(m.extractPath(start, start + 3), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DropBorder oldDelegate) => oldDelegate.color != color;
}

Future<VideoEntry?> editRecording(
  BuildContext context,
  LibraryApi api,
  VideoEntry item,
) {
  var title = item.title, description = item.description;
  String? error;
  bool busy = false;
  return panel<VideoEntry>(
    context,
    'Редактировать запись',
    StatefulBuilder(
      builder: (ctx, update) => PopScope(
        canPop: !busy,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const FieldLabel('Название'),
            TextFormField(
              initialValue: title,
              maxLength: 180,
              enabled: !busy,
              onChanged: (v) => update(() => title = v),
            ),
            const SizedBox(height: 14),
            const FieldLabel('Описание'),
            TextFormField(
              initialValue: description,
              maxLength: 600,
              maxLines: 4,
              enabled: !busy,
              onChanged: (v) => update(() => description = v),
            ),
            const SizedBox(height: 16),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  error!,
                  style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                ),
              ),
            FilledButton(
              onPressed: busy || title.trim().isEmpty
                  ? null
                  : () async {
                      update(() {
                        busy = true;
                        error = null;
                      });
                      try {
                        final entry = await api.editVideo(
                          item.id,
                          title.trim(),
                          description.trim(),
                        );
                        if (ctx.mounted) Navigator.pop(ctx, entry);
                      } catch (e) {
                        if (ctx.mounted) {
                          update(() {
                            busy = false;
                            error = e is LibraryError
                                ? e.message
                                : 'Не удалось сохранить. Проверьте соединение.';
                          });
                        }
                      }
                    },
              child: Text(busy ? 'Сохраняем…' : 'Сохранить'),
            ),
          ],
        ),
      ),
    ),
  );
}
