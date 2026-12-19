import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:video_player/video_player.dart';
import 'design.dart';
import 'video_previews.dart';

String clipTime(int ms) {
  final seconds = ms ~/ 1000;
  final minutes = seconds ~/ 60;
  String pad(int n) => n.toString().padLeft(2, '0');
  final base = minutes < 60
      ? '$minutes'
      : '${minutes ~/ 60}:${pad(minutes % 60)}';
  final fraction = (ms % 1000)
      .toString()
      .padLeft(3, '0')
      .replaceFirst(RegExp(r'0+$'), '');
  return '$base:${pad(seconds % 60)}${fraction.isEmpty ? '' : ',$fraction'}';
}

int? parseClipTime(String input) {
  final parts = input.trim().replaceAll(',', '.').split('.');
  if (parts.length > 2 ||
      parts.length == 2 && !RegExp(r'^\d{1,3}$').hasMatch(parts[1])) {
    return null;
  }
  final fields = parts.first.split(':');
  if (fields.length > 3) return null;
  int seconds = 0;
  for (int i = 0; i < fields.length; i++) {
    final n = int.tryParse(fields[i]);
    if (n == null || n < 0 || n > 99999999 || i > 0 && n >= 60) return null;
    seconds = seconds * 60 + n;
  }
  return seconds * 1000 +
      (parts.length == 2 ? int.parse(parts[1].padRight(3, '0')) : 0);
}

class _Draft {
  _Draft(this.start, this.end, this.title);
  String start, end, title;
}

Future<Map<String, dynamic>?> editFragment(
  BuildContext context, {
  required String id,
  required Future<String?> Function()? frameSource,
  required VideoPlayerController player,
  required Future<void> Function(int, int?) play,
  required Future<void> Function() pause,
  Map<String, dynamic>? original,
}) async {
  final total = player.value.duration.inMilliseconds;
  if (total <= 0) return null;
  final position = player.value.position.inMilliseconds;
  final start =
      original?['ms'] as int? ??
      (total > 60000 || position >= total ? 0 : position ~/ 100 * 100);
  final end =
      original?['end'] as int? ??
      (total > 60000 ? total : (start + 5000).clamp(0, total));
  final title = original?['name'] as String? ?? '';
  final draft = _Draft(clipTime(start), clipTime(end), title);
  final frames = frameSource == null
      ? null
      : videoPreview(
          id,
          VideoPreview.strip,
          frameSource,
        ).timeout(const Duration(seconds: 30), onTimeout: () => null);
  await pause();
  while (true) {
    if (!context.mounted) return null;
    final saved = await panel<bool>(
      context,
      original == null ? 'Новый фрагмент' : 'Редактировать фрагмент',
      _Editor(draft, player, play, pause, frames, total),
      bottom: Theme.of(context).platform != TargetPlatform.macOS,
    );
    await pause();
    if (saved == true) {
      return {
        'tab': 2,
        'ms': parseClipTime(draft.start)!,
        'end': parseClipTime(draft.end)!,
        'name': draft.title.trim(),
      };
    }
    if (!context.mounted ||
        draft.title == title &&
            parseClipTime(draft.start) == start &&
            parseClipTime(draft.end) == end) {
      break;
    }
    if (await confirmDiscard(context)) break;
  }
  return null;
}

class _Editor extends StatefulWidget {
  const _Editor(
    this.draft,
    this.player,
    this.play,
    this.pause,
    this.frames,
    this.total,
  );
  final _Draft draft;
  final VideoPlayerController player;
  final Future<void> Function(int, int?) play;
  final Future<void> Function() pause;
  final Future<File?>? frames;
  final int total;
  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends State<_Editor> {
  late final start = TextEditingController(text: widget.draft.start);
  late final end = TextEditingController(text: widget.draft.end);
  bool missingName = false;
  int? get left => parseClipTime(start.text);
  int? get right => parseClipTime(end.text);
  bool get valid =>
      left != null && right != null && left! < right! && right! <= widget.total;

  @override
  void dispose() {
    start.dispose();
    end.dispose();
    super.dispose();
  }

  void change(int a, int b) {
    if (widget.player.value.isPlaying) widget.pause();
    setState(() {
      start.text = widget.draft.start = clipTime(a);
      end.text = widget.draft.end = clipTime(b);
    });
  }

  Widget field(String label, TextEditingController input) => Expanded(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          label,
          textAlign: TextAlign.center,
          style: const TextStyle(fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 6),
        TextField(
          controller: input,
          textAlign: TextAlign.center,
          style: TextStyle(
            fontSize: input.text.length > 8 ? 13 : 16,
            fontWeight: FontWeight.w500,
          ),
          decoration: InputDecoration(
            hintText: '0:00',
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 3,
              vertical: 11,
            ),
            floatingLabelBehavior: FloatingLabelBehavior.never,
          ),
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp('[0-9:,.]')),
            LengthLimitingTextInputFormatter(14),
          ],
          onChanged: (v) {
            if (widget.player.value.isPlaying) widget.pause();
            setState(() {
              if (input == start) {
                widget.draft.start = v;
              } else {
                widget.draft.end = v;
              }
            });
          },
          onSubmitted: (_) {
            final time = parseClipTime(input.text);
            if (time != null && time <= widget.total) widget.play(time, null);
          },
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final muted = TextStyle(color: colors.onSurfaceVariant, fontSize: 13);
    final narrow =
        MediaQuery.sizeOf(context).width < 355 ||
        MediaQuery.textScalerOf(context).scale(14) > 17;
    final length = valid ? clipTime(right! - left!) : '—';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            field('Начало', start),
            if (!narrow)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Column(
                  children: [
                    Text('Длительность', style: muted),
                    const SizedBox(height: 6),
                    SizedBox(
                      height: 44,
                      child: Center(
                        child: Text(
                          length,
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              )
            else
              const SizedBox(width: 10),
            field('Конец', end),
          ],
        ),
        if (narrow)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              'Длительность  $length',
              style: muted,
              textAlign: TextAlign.center,
            ),
          ),
        const SizedBox(height: 18),
        Padding(
          padding: EdgeInsets.only(
            left: (MediaQuery.systemGestureInsetsOf(context).left - 12).clamp(
              0,
              20,
            ),
            right: (MediaQuery.systemGestureInsetsOf(context).right - 12).clamp(
              0,
              20,
            ),
          ),
          child: _Timeline(
            total: widget.total,
            start: valid ? left! : 0,
            end: valid ? right! : widget.total,
            frames: widget.frames,
            player: widget.player,
            change: change,
            seek: (ms) => widget.play(ms, null),
          ),
        ),
        if (!valid)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(
              left == null || right == null
                  ? 'Введите время в формате 0:05 или 1:02:30.'
                  : right! <= left!
                  ? 'Конец должен быть позже начала.'
                  : 'Выберите время в пределах записи.',
              style: TextStyle(color: colors.error),
            ),
          ),
        const FieldLabel('Название'),
        TextFormField(
          initialValue: widget.draft.title,
          maxLength: 160,
          decoration: InputDecoration(
            counterText: '',
            errorText: missingName ? 'Введите название' : null,
          ),
          onChanged: (s) {
            widget.draft.title = s;
            if (missingName) setState(() => missingName = false);
          },
        ),
        const SizedBox(height: 20),
        const Divider(),
        const SizedBox(height: 14),
        Row(
          children: [
            Expanded(
              child: ValueListenableBuilder(
                valueListenable: widget.player,
                builder: (ctx, value, _) => TextButton.icon(
                  style: TextButton.styleFrom(
                    backgroundColor: colors.onSurface.withValues(alpha: .06),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(9),
                    ),
                  ),
                  onPressed: !valid
                      ? null
                      : () => value.isPlaying
                            ? widget.pause()
                            : widget.play(left!, right!),
                  icon: Icon(
                    value.isPlaying ? LucideIcons.pause : LucideIcons.play,
                    size: 16,
                  ),
                  label: Text(value.isPlaying ? 'Пауза' : 'Просмотр'),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: FilledButton(
                onPressed: !valid
                    ? null
                    : () {
                        if (widget.draft.title.trim().isEmpty) {
                          setState(() => missingName = true);
                          return;
                        }
                        Navigator.pop(context, true);
                      },
                child: const Text('Сохранить'),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

enum _Part { start, end, range }

class _Timeline extends StatefulWidget {
  const _Timeline({
    required this.total,
    required this.start,
    required this.end,
    required this.frames,
    required this.player,
    required this.change,
    required this.seek,
  });
  final int total, start, end;
  final VideoPlayerController player;
  final Future<File?>? frames;
  final void Function(int, int) change;
  final ValueChanged<int> seek;
  @override
  State<_Timeline> createState() => _TimelineState();
}

class _TimelineState extends State<_Timeline> {
  static const amber = Color(0xffffbe60);
  late int a, b, target;
  late double origin;
  late _Part part;
  int get step => widget.total > 60000 ? 1000 : 100;
  int get minimum => step.clamp(1, widget.total);

  void begin(double x, double width, {bool move = false}) {
    FocusScope.of(context).unfocus();
    a = widget.start;
    b = widget.end;
    origin = x;
    final left = 20 + width * a / widget.total,
        right = 20 + width * b / widget.total;
    // Keep an inward hit target clear of Android's system back gesture.
    final inset = ((right - left) / 4).clamp(0, 16);
    part = move || x > left + inset && x < right - inset
        ? _Part.range
        : x < (left + right) / 2
        ? _Part.start
        : _Part.end;
    target = part == _Part.end ? b : a;
  }

  void shift(int delta) {
    switch (part) {
      case _Part.range:
        final offset = delta.clamp(-a, widget.total - b);
        target = a + offset;
        widget.change(target, b + offset);
      case _Part.start:
        target = (a + delta).clamp(0, b - minimum.clamp(1, b));
        widget.change(target, b);
      case _Part.end:
        target = (b + delta).clamp(
          a + minimum.clamp(1, widget.total - a),
          widget.total,
        );
        widget.change(a, target);
    }
  }

  Widget handle(bool first) {
    final direction = first ? _Part.start : _Part.end;
    void adjust(int delta) {
      a = widget.start;
      b = widget.end;
      part = direction;
      shift(delta);
    }

    final value = first ? widget.start : widget.end;
    final low = first
        ? 0
        : widget.start + minimum.clamp(1, widget.total - widget.start);
    final high = first
        ? widget.end - minimum.clamp(1, widget.end)
        : widget.total;
    return Semantics(
      label: first ? 'Начало на шкале' : 'Конец на шкале',
      value: clipTime(value),
      increasedValue: clipTime((value + step).clamp(low, high)),
      decreasedValue: clipTime((value - step).clamp(low, high)),
      onIncrease: () => adjust(step),
      onDecrease: () => adjust(-step),
      child: Container(
        width: 20,
        height: 56,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: amber,
          borderRadius: BorderRadius.horizontal(
            left: Radius.circular(first ? 8 : 0),
            right: Radius.circular(first ? 0 : 8),
          ),
        ),
        child: Container(
          width: 3,
          height: 22,
          decoration: BoxDecoration(
            color: const Color(0xff513515),
            borderRadius: BorderRadius.circular(2),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth - 40;
      final left = 20 + width * widget.start / widget.total,
          right = 20 + width * widget.end / widget.total;
      final small = TextStyle(
        fontSize: 12,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      );
      Widget drag(Widget child, {bool move = false}) => GestureDetector(
        key: ValueKey(move ? 'clip-move' : 'clip-strip'),
        behavior: HitTestBehavior.opaque,
        onHorizontalDragDown: (d) =>
            begin(d.localPosition.dx, width, move: move),
        onHorizontalDragUpdate: (d) => shift(
          ((d.localPosition.dx - origin) * widget.total / width / step)
                  .round() *
              step,
        ),
        onHorizontalDragEnd: (_) => widget.seek(target),
        child: child,
      );
      return Column(
        children: [
          drag(
            SizedBox(
              height: 56,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  Positioned(
                    left: 20,
                    right: 20,
                    top: 0,
                    bottom: 0,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(7),
                      child: ColoredBox(
                        color: const Color(0xff53555b),
                        child: widget.frames == null
                            ? const Center(
                                child: Icon(
                                  Icons.graphic_eq,
                                  color: Colors.white70,
                                ),
                              )
                            : FutureBuilder<File?>(
                                future: widget.frames,
                                builder: (_, snap) {
                                  if (snap.connectionState ==
                                      ConnectionState.waiting) {
                                    return const Center(
                                      child: SizedBox.square(
                                        dimension: 18,
                                        child: CircularProgressIndicator(
                                          color: Colors.white,
                                          strokeWidth: 2,
                                          semanticsLabel: 'Загрузка кадров',
                                        ),
                                      ),
                                    );
                                  }
                                  const unavailable = Center(
                                    child: Text(
                                      'Кадры недоступны',
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontSize: 12,
                                      ),
                                    ),
                                  );
                                  if (snap.data == null) return unavailable;
                                  return Image.file(
                                    snap.data!,
                                    fit: BoxFit.fill,
                                    errorBuilder: (_, _, _) => unavailable,
                                  );
                                },
                              ),
                      ),
                    ),
                  ),
                  if (left > 20)
                    Positioned(
                      left: 20,
                      width: left - 20,
                      child: const ColoredBox(color: Colors.black54),
                    ),
                  if (right < width + 20)
                    Positioned(
                      left: right,
                      width: width + 20 - right,
                      child: const ColoredBox(color: Colors.black54),
                    ),
                  Positioned(
                    left: left,
                    width: right - left,
                    child: const DecoratedBox(
                      decoration: BoxDecoration(
                        border: Border.symmetric(
                          horizontal: BorderSide(color: amber, width: 3),
                        ),
                      ),
                    ),
                  ),
                  Positioned(left: left - 20, child: handle(true)),
                  Positioned(left: right, child: handle(false)),
                  IgnorePointer(
                    child: ValueListenableBuilder(
                      valueListenable: widget.player,
                      builder: (_, v, _) {
                        if (!v.isPlaying) return const SizedBox();
                        return Stack(
                          children: [
                            Positioned(
                              left:
                                  20 +
                                  width *
                                      v.position.inMilliseconds /
                                      widget.total,
                              top: 3,
                              bottom: 3,
                              child: const ColoredBox(
                                color: Colors.white,
                                child: SizedBox(width: 2),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ),
          SizedBox(
            height: 44,
            child: Row(
              children: [
                Text('0:00', style: small),
                Expanded(
                  child: widget.end - widget.start == widget.total
                      ? const SizedBox()
                      : drag(
                          Center(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  LucideIcons.moveHorizontal,
                                  size: 16,
                                ),
                                const SizedBox(width: 5),
                                Text('Сдвинуть', style: small),
                              ],
                            ),
                          ),
                          move: true,
                        ),
                ),
                Text(clipTime(widget.total), style: small),
              ],
            ),
          ),
        ],
      );
    },
  );
}
