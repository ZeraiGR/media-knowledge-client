import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';
import 'design.dart';
import 'learning_plan.dart';
import 'fragment_editor.dart';
import 'record_timeline.dart';
import 'study_sync.dart';
import 's3_player.dart' show storageUri;

final playbackRoutes = RouteObserver<PageRoute<dynamic>>();

const linkChannel = MethodChannel('media_knowledge/links');

class AudioArtwork extends StatelessWidget {
  const AudioArtwork({super.key});
  @override
  Widget build(BuildContext context) => const DecoratedBox(
    decoration: BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xff344a5d), Color(0xff142332)],
      ),
    ),
    child: Center(
      child: Icon(LucideIcons.audioLines, size: 86, color: Colors.white30),
    ),
  );
}

class RecordLink {
  const RecordLink(this.id, {this.start = 0, this.end, this.post = false});
  final String id;
  final int start;
  final int? end;
  final bool post;
  @override
  String toString() => Uri(
    scheme: 'mediaknowledge',
    host: post ? 'post' : 'video',
    path: '/$id',
    queryParameters: start == 0 && end == null
        ? null
        : {'start': '$start', if (end != null) 'end': '$end'},
  ).toString();

  static RecordLink? parse(String value) {
    if (value.length > 160) return null;
    final post = RegExp(
      r'^mediaknowledge://post/([a-f0-9]{32})$',
    ).firstMatch(value.trim());
    if (post != null) return RecordLink(post[1]!, post: true);
    final match = RegExp(
      r'^mediaknowledge://video/([a-f0-9]{32})(?:\?start=([0-9]{1,10})(?:&end=([0-9]{1,10}))?)?$',
    ).firstMatch(value.trim());
    if (match == null) return null;
    final start = int.parse(match[2] ?? '0');
    final end = match[3] == null ? null : int.parse(match[3]!);
    if (end != null && end <= start) return null;
    return RecordLink(match[1]!, start: start, end: end);
  }
}

Future<void> showSharing(
  BuildContext context, {
  required String id,
  required String title,
  required SharedPreferences prefs,
  required Future<String> Function() playback,
  String format = 'mp4',
  int? position,
  Annotation? fragment,
}) async {
  final clips = annotations(prefs, id).where((e) => e['tab'] == 2).toList();
  final point =
      position ?? savedPosition(prefs, 'video.positionMs.$id.$format') ?? 0;
  var choice = fragment == null
      ? 0
      : clips.indexWhere(
              (e) => e['ms'] == fragment['ms'] && e['end'] == fragment['end'],
            ) +
            2;
  final isPost = format == 'post';
  final choices = isPost
      ? [(label: 'Пост', link: RecordLink(id, post: true))]
      : <({String label, RecordLink link})>[
          (label: 'С начала', link: RecordLink(id)),
          (
            label: 'С позиции · ${clipTime(point)}',
            link: RecordLink(id, start: point),
          ),
          for (final clip in clips)
            (
              label:
                  '${clip["name"]} · ${clipTime(clip["ms"])}–${clipTime(clip["end"])}',
              link: RecordLink(id, start: clip['ms'], end: clip['end']),
            ),
        ];
  String? feedback;
  Timer? reset;
  await panel<void>(
    context,
    'Поделиться',
    StatefulBuilder(
      builder: (ctx, update) {
        final item = choices[choice];
        final text = item.link.toString();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 10),
            if (!isPost)
              DropdownButton<int>(
                value: choice,
                isExpanded: true,
                items: [
                  for (final (index, v) in choices.indexed)
                    DropdownMenuItem(
                      value: index,
                      child: Text(v.label, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: (v) => update(() {
                  choice = v!;
                  feedback = null;
                }),
              ),
            Row(
              children: [
                const Expanded(child: Text('Личная ссылка')),
                if (!isPost)
                  IconButton(
                    tooltip: 'Предпросмотр',
                    icon: const Icon(LucideIcons.eye, size: 18),
                    onPressed: () => openShared(
                      ctx,
                      item.link,
                      title,
                      playback,
                      format: format,
                    ),
                  ),
              ],
            ),
            SelectableText(text, style: const TextStyle(fontSize: 13)),
            const SizedBox(height: 12),
            const Text(
              'Откроется только на устройствах с доступом к вашей медиатеке через Tailscale.',
              style: TextStyle(fontSize: 13),
            ),
            if (feedback != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(feedback!, semanticsLabel: feedback),
              ),
            const SizedBox(height: 18),
            LayoutBuilder(
              builder: (context, constraints) {
                final copy = OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  onPressed: () async {
                    try {
                      await Clipboard.setData(ClipboardData(text: text));
                      if (!ctx.mounted) return;
                      reset?.cancel();
                      update(() => feedback = 'Ссылка скопирована');
                      reset = Timer(const Duration(seconds: 3), () {
                        if (ctx.mounted) update(() => feedback = null);
                      });
                    } catch (_) {
                      if (ctx.mounted) {
                        update(
                          () => feedback =
                              'Выделите ссылку и скопируйте вручную.',
                        );
                      }
                    }
                  },
                  child: const Text('Копировать', textAlign: TextAlign.center),
                );
                final share = FilledButton(
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  onPressed: () async {
                    try {
                      await linkChannel.invokeMethod<void>('share', text);
                    } catch (_) {
                      if (ctx.mounted) {
                        update(
                          () => feedback =
                              'Меню отправки недоступно. Скопируйте ссылку.',
                        );
                      }
                    }
                  },
                  child: const Text('Поделиться', textAlign: TextAlign.center),
                );
                final textSize = MediaQuery.textScalerOf(context).scale(14);
                if (constraints.maxWidth < 18 * textSize) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [copy, const SizedBox(height: 10), share],
                  );
                }
                return IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: copy),
                      const SizedBox(width: 10),
                      Expanded(child: share),
                    ],
                  ),
                );
              },
            ),
          ],
        );
      },
    ),
    bottom: true,
  );
  reset?.cancel();
}

Future<void> openShared(
  BuildContext context,
  RecordLink link,
  String title,
  Future<String> Function() playback, {
  String format = "mp4",
  File? localFile,
}) => Navigator.push<void>(
  context,
  MaterialPageRoute(
    builder: (_) => _SharedPlayer(link, title, playback, format, localFile),
  ),
);

class SessionClip {
  const SessionClip(
    this.key,
    this.link,
    this.title,
    this.playback, {
    this.format = 'mp4',
    this.localFile,
  });
  final String key;
  final RecordLink link;
  final String title;
  final Future<String> Function() playback;
  final String format;
  final File? localFile;
}

class CollectionPlayer extends StatefulWidget {
  const CollectionPlayer({
    super.key,
    required this.title,
    required this.items,
    this.startIndex = 0,
    this.onStep,
    this.plan,
  });
  final int startIndex;
  final ValueChanged<String>? onStep;
  final LearningPlan? plan;
  final String title;
  final List<SessionClip> items;
  @override
  State<CollectionPlayer> createState() => _CollectionPlayerState();
}

class _PracticeView {
  double speed = 1;
  int passes = 1, pauseSeconds = 0;
  bool mirror = false, full = false, visible = true;
  Future<void> bars(bool value) async {
    try {
      if (Platform.isIOS) {
        await SystemChrome.setEnabledSystemUIMode(
          value ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
        );
      } else {
        await const MethodChannel(
          'media_knowledge/video',
        ).invokeMethod<void>('fullscreen', value);
      }
    } on MissingPluginException {
      // The video still fills the available window.
    } on PlatformException {
      return;
    }
  }
}

class _CollectionPlayerState extends State<CollectionPlayer> {
  late int index = widget.startIndex;
  int generation = 0;
  bool finished = false;
  bool repeat = false;
  final view = _PracticeView();
  @override
  void dispose() {
    if (view.full) unawaited(view.bars(false));
    super.dispose();
  }

  void select(int next) {
    setState(() {
      index = next;
      generation++;
      finished = false;
    });
  }

  void advance(int request) {
    if (request != generation ||
        !mounted ||
        ModalRoute.isCurrentOf(context) != true) {
      return;
    }
    if (index + 1 < widget.items.length) {
      select(index + 1);
    } else if (repeat) {
      select(0);
    } else {
      setState(() {
        finished = true;
        if (widget.plan != null && view.full) {
          view.full = false;
          unawaited(view.bars(false));
        }
        view.visible = true;
      });
      widget.onStep?.call('');
    }
  }

  @override
  Widget build(BuildContext context) {
    final plan = widget.plan;
    if (finished && plan != null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Занятие завершено')),
        bottomNavigationBar: SafeArea(
          top: false,
          child: Center(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    FilledButton(
                      onPressed: () => Navigator.maybePop(context),
                      child: const Text('Готово'),
                    ),
                    TextButton(
                      onPressed: () => select(0),
                      child: const Text('Начать сначала'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: ListenableBuilder(
                listenable: plan,
                builder: (context, _) => ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    Text(
                      widget.title,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      '«Повторить» добавит фрагмент в план на сегодня.',
                    ),
                    if (plan.pending)
                      Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: Text(
                          'План на устройстве. Ждём синхронизации.',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    for (final item in widget.items)
                      if (plan.clips.containsKey(item.key)) ...[
                        const Divider(height: 28),
                        Text(
                          item.title,
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        Wrap(
                          spacing: 8,
                          children: [
                            ChoiceChip(
                              showCheckmark: false,
                              label: const Text('Освоено'),
                              selected:
                                  plan.history.containsKey(item.key) &&
                                  !plan.queue.contains(item.key),
                              onSelected: (_) =>
                                  plan.assess(item.key, mastered: true),
                            ),
                            ChoiceChip(
                              showCheckmark: false,
                              label: const Text('Повторить'),
                              selected: plan.queue.contains(item.key),
                              onSelected: (_) =>
                                  plan.assess(item.key, mastered: false),
                            ),
                          ],
                        ),
                      ],
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }
    final clip = widget.items[index];
    final request = generation;
    return _SharedPlayer(
      clip.link,
      clip.title,
      clip.playback,
      clip.format,
      clip.localFile,
      key: ValueKey(generation),
      view: view,
      onFinished: () => advance(request),
      onStarted: () {
        if (mounted && request == generation) {
          widget.onStep?.call(clip.key);
        }
      },
      navigation: SafeArea(
        top: false,
        child: Material(
          color: Colors.black,
          child: Row(
            children: [
              IconButton(
                tooltip: 'Предыдущий фрагмент',
                color: Colors.white,
                disabledColor: Colors.white38,
                onPressed: index > 0 || repeat
                    ? () => select((index - 1) % widget.items.length)
                    : null,
                icon: const Icon(Icons.skip_previous),
              ),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      widget.title,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    Text(
                      finished
                          ? 'Занятие завершено'
                          : 'Фрагмент ${index + 1} из ${widget.items.length}',
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
              ),
              if (finished)
                IconButton(
                  tooltip: 'Начать сначала',
                  color: Colors.white,
                  onPressed: () => select(0),
                  icon: const Icon(Icons.replay),
                )
              else
                IconButton(
                  tooltip: 'Следующий фрагмент',
                  color: Colors.white,
                  disabledColor: Colors.white38,
                  onPressed: index + 1 < widget.items.length || repeat
                      ? () => select((index + 1) % widget.items.length)
                      : null,
                  icon: const Icon(Icons.skip_next),
                ),
              if (!finished)
                Semantics(
                  toggled: repeat,
                  child: IconButton(
                    tooltip: repeat
                        ? 'Выключить повтор занятия'
                        : 'Повторять занятие по кругу',
                    onPressed: () => setState(() => repeat = !repeat),
                    icon: Icon(
                      repeat ? Icons.repeat_on : Icons.repeat,
                      color: repeat ? const Color(0xffffbe60) : Colors.white,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SharedPlayer extends StatefulWidget {
  const _SharedPlayer(
    this.link,
    this.title,
    this.playback,
    this.format,
    this.localFile, {
    super.key,
    this.onFinished,
    this.onStarted,
    this.navigation,
    this.view,
  });
  final VoidCallback? onFinished;
  final VoidCallback? onStarted;
  final Widget? navigation;
  final _PracticeView? view;
  final File? localFile;
  final String format;
  final RecordLink link;
  final String title;
  final Future<String> Function() playback;
  @override
  State<_SharedPlayer> createState() => _SharedPlayerState();
}

class _SharedPlayerState extends State<_SharedPlayer> with RouteAware {
  VideoPlayerController? player;
  bool failed = false, ready = false, stopping = false;
  int get first => widget.link.end == null ? 0 : widget.link.start;
  int get last => widget.link.end ?? player!.value.duration.inMilliseconds;
  @override
  void initState() {
    super.initState();
    load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is PageRoute) playbackRoutes.subscribe(this, route);
  }

  @override
  void didPushNext() {
    if (timer != null) cancelCount();
    player?.pause();
  }

  Future<void> load() async {
    try {
      final local = widget.localFile;
      final uri = local == null
          ? storageUri(
              await widget.playback(),
              videoId: widget.link.id,
              format: widget.format,
            )
          : null;
      if (!mounted) return;
      if (local == null && uri == null) throw const FormatException();
      final p = player = local != null
          ? VideoPlayerController.file(local)
          : VideoPlayerController.networkUrl(uri!);
      await p.initialize().timeout(const Duration(seconds: 25));
      if (!mounted) return;
      if (last > p.value.duration.inMilliseconds || widget.link.start >= last) {
        throw const FormatException();
      }
      await p.seekTo(Duration(milliseconds: widget.link.start));
      if (!mounted) return;
      final speed = widget.view?.speed ?? 1.0;
      if (speed != 1) await p.setPlaybackSpeed(speed);
      if (!mounted) return;
      p.addListener(checkEnd);
      setState(() => ready = true);
      if (ModalRoute.isCurrentOf(context) == true) {
        await p.play();
        if (mounted) widget.onStarted?.call();
      }
    } catch (_) {
      if (mounted) setState(() => failed = true);
    }
  }

  int pass = 1, seconds = 0;
  Timer? timer;
  void cancelCount() {
    timer?.cancel();
    timer = null;
    setState(() {
      seconds = 0;
      pass = 1;
    });
  }

  Future<void> replayClip() async {
    if (!mounted || ModalRoute.isCurrentOf(context) != true) return;
    try {
      setState(() {
        seconds = 0;
        pass++;
      });
      await player!.seekTo(Duration(milliseconds: first));
      if (mounted && ModalRoute.isCurrentOf(context) == true) {
        await player!.play();
      }
    } on Object {
      if (mounted) setState(() => failed = true);
    }
  }

  Future<void> checkEnd() async {
    final p = player!;
    if (p.value.hasError) {
      if (mounted && !failed) setState(() => failed = true);
      return;
    }
    if (timer != null ||
        stopping ||
        failed ||
        (!p.value.isCompleted &&
            (!p.value.isPlaying || p.value.position.inMilliseconds < last))) {
      return;
    }
    stopping = true;
    try {
      await p.pause();
      if (mounted) await p.seekTo(Duration(milliseconds: last));
      if (!mounted) return;
      final view = widget.view;
      if (view == null || pass >= view.passes) {
        pass = 1;
        widget.onFinished?.call();
      } else if (view.pauseSeconds == 0) {
        await replayClip();
      } else {
        seconds = view.pauseSeconds;
        timer = Timer.periodic(const Duration(seconds: 1), (tick) {
          if (seconds > 1) {
            setState(() => seconds--);
          } else {
            tick.cancel();
            timer = null;
            unawaited(replayClip());
          }
        });
      }
    } catch (_) {
      if (mounted) setState(() => failed = true);
    } finally {
      if (mounted) setState(() => stopping = false);
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    playbackRoutes.unsubscribe(this);
    player?.removeListener(checkEnd);
    player?.dispose();
    super.dispose();
  }

  bool get full => widget.view?.full ?? false;
  bool get visible => failed || (widget.view?.visible ?? true);
  void fullscreen() {
    final view = widget.view!;
    setState(() {
      view.full = !view.full;
      view.visible = true;
    });
    unawaited(view.bars(view.full));
  }

  bool get compact => MediaQuery.sizeOf(context).width < 620 && !full;

  String rate(double speed) =>
      '${speed.toString().replaceFirst(RegExp(r'\.0$'), '').replaceAll(".", ",")}×';

  Future<void> configurePractice(
    _PracticeView view, {
    bool speed = false,
  }) async {
    final p = player!;
    if (stopping || seconds > 0 || failed) return;
    final wasPlaying = p.value.isPlaying;
    try {
      if (wasPlaying) await p.pause();
      if (!mounted) return;
      if (speed) {
        final selected = await panel<double>(
          context,
          'Скорость занятия',
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              for (final value in [0.5, 0.75, 1.0, 1.25, 1.5, 2.0])
                ChoiceChip(
                  label: Text(rate(value)),
                  selected: view.speed == value,
                  showCheckmark: false,
                  onSelected: (_) => Navigator.pop(context, value),
                ),
            ],
          ),
          bottom: true,
        );
        if (mounted && selected != null) {
          await p.setPlaybackSpeed(selected);
          if (mounted) setState(() => view.speed = selected);
        }
      } else {
        int count = view.passes, delay = view.pauseSeconds;
        final applied = await panel<bool>(
          context,
          'Повторы фрагмента',
          StatefulBuilder(
            builder: (ctx, update) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('Сколько раз проиграть'),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  children: [
                    for (final value in [1, 2, 3, 5, 10])
                      ChoiceChip(
                        label: Text('$value'),
                        showCheckmark: false,
                        selected: count == value,
                        onSelected: (_) => update(() => count = value),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                const Text('Пауза между повторами'),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  children: [
                    for (final value in [0, 2, 5, 10])
                      ChoiceChip(
                        label: Text(value == 0 ? 'Нет' : '$value с'),
                        showCheckmark: false,
                        selected: (count == 1 ? 0 : delay) == value,
                        onSelected: count == 1
                            ? null
                            : (_) => update(() => delay = value),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                Text(
                  count == 1
                      ? 'После фрагмента плеер перейдёт дальше.'
                      : 'Всего проходов · $count. Паузы только между ними.',
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
                const SizedBox(height: 18),
                FilledButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('Применить'),
                ),
              ],
            ),
          ),
          bottom: true,
        );
        if (mounted && applied == true) {
          setState(() {
            if (view.passes != count) pass = 1;
            view.passes = count;
            view.pauseSeconds = delay;
          });
        }
      }
    } on Object {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Не удалось изменить настройки занятия.'),
          ),
        );
      }
    } finally {
      if (mounted && wasPlaying && ModalRoute.isCurrentOf(context) == true) {
        try {
          await p.play();
        } on Object {
          if (mounted) setState(() => failed = true);
        }
      }
    }
  }

  Widget fullButton() => IconButton(
    tooltip: full ? 'Выйти из полноэкранного режима' : 'На весь экран',
    icon: Icon(full ? Icons.fullscreen_exit : Icons.fullscreen),
    onPressed: fullscreen,
  );

  List<Widget> tools(_PracticeView view) => [
    if (compact)
      TextButton.icon(
        onPressed: () => configurePractice(view),
        icon: const Icon(Icons.repeat_one, size: 19),
        label: const Text('Повторы'),
        style: TextButton.styleFrom(
          foregroundColor: view.passes > 1
              ? const Color(0xffffbe60)
              : Colors.white,
        ),
      )
    else
      IconButton(
        tooltip: 'Повторы фрагмента',
        icon: Icon(
          Icons.repeat_one,
          color: view.passes > 1 ? const Color(0xffffbe60) : null,
        ),
        onPressed: () => configurePractice(view),
      ),
    Tooltip(
      message: 'Скорость занятия',
      child: TextButton(
        style: TextButton.styleFrom(
          foregroundColor: full || compact
              ? Colors.white
              : Theme.of(context).colorScheme.onSurface,
        ),
        onPressed: () => configurePractice(view, speed: true),
        child: Text(rate(view.speed)),
      ),
    ),
    if (widget.format == 'mp4')
      IconButton(
        tooltip: view.mirror ? 'Убрать отражение' : 'Отразить видео',
        icon: Icon(
          Icons.flip,
          color: view.mirror
              ? const Color(0xffffbe60)
              : compact || full
              ? Colors.white
              : null,
        ),
        onPressed: () => setState(() => view.mirror = !view.mirror),
      ),
    if (!compact) fullButton(),
  ];

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !full,
    onPopInvokedWithResult: (popped, _) {
      if (!popped && full) fullscreen();
    },
    child: CallbackShortcuts(
      bindings: {
        if (full) const SingleActivator(LogicalKeyboardKey.escape): fullscreen,
        if (widget.view != null)
          const SingleActivator(LogicalKeyboardKey.keyF): fullscreen,
      },
      child: Focus(
        autofocus: widget.view != null,
        child: Scaffold(
          backgroundColor: Colors.black,
          appBar: !visible || full
              ? null
              : AppBar(
                  titleSpacing: widget.view != null ? 4 : null,
                  title: Text(
                    widget.title,
                    maxLines: widget.view != null ? 2 : 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  actions: [
                    if (widget.view != null && compact)
                      fullButton()
                    else if (ready && widget.view != null)
                      ...tools(widget.view!),
                  ],
                ),
          bottomNavigationBar: visible && !full ? widget.navigation : null,
          body: SafeArea(
            child: failed
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text(
                          'Запись или диапазон недоступны.',
                          style: TextStyle(color: Colors.white),
                        ),
                        TextButton(
                          onPressed: () async {
                            final old = player;
                            old?.removeListener(checkEnd);
                            setState(() {
                              player = null;
                              ready = false;
                              failed = false;
                              stopping = false;
                            });
                            await old?.dispose();
                            if (mounted) await load();
                          },
                          child: const Text(
                            'Повторить попытку',
                            style: TextStyle(color: Colors.white),
                          ),
                        ),
                      ],
                    ),
                  )
                : !ready
                ? const Center(
                    child: CircularProgressIndicator(color: Colors.white),
                  )
                : ValueListenableBuilder(
                    valueListenable: player!,
                    builder: (context, value, _) {
                      final p = player!;
                      final now = value.position.inMilliseconds.clamp(
                        first,
                        last,
                      );
                      final media = GestureDetector(
                        key: const ValueKey('practice-surface'),
                        behavior: HitTestBehavior.opaque,
                        onTap: widget.view == null
                            ? null
                            : () => setState(
                                () => widget.view!.visible = !visible,
                              ),
                        child: Center(
                          child: AspectRatio(
                            aspectRatio: value.aspectRatio,
                            child: widget.format == 'mp4'
                                ? Transform.flip(
                                    flipX: widget.view?.mirror ?? false,
                                    child: VideoPlayer(p),
                                  )
                                : const AudioArtwork(),
                          ),
                        ),
                      );
                      final bar = IconTheme(
                        data: const IconThemeData(color: Colors.white),
                        child: DefaultTextStyle(
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                          ),
                          child: Row(
                            children: [
                              IconButton(
                                color: Colors.white,
                                tooltip: value.isPlaying
                                    ? 'Пауза'
                                    : 'Воспроизвести',
                                icon: Icon(
                                  value.isPlaying
                                      ? Icons.pause
                                      : now == last
                                      ? Icons.replay
                                      : Icons.play_arrow,
                                ),
                                onPressed: stopping
                                    ? null
                                    : () async {
                                        if (value.isPlaying) {
                                          await p.pause();
                                          return;
                                        }
                                        if (now == last) {
                                          await p.seekTo(
                                            Duration(milliseconds: first),
                                          );
                                        }
                                        if (mounted) await p.play();
                                      },
                              ),
                              Text(
                                clipTime(
                                  now == last
                                      ? last - first
                                      : (now - first) ~/ 1000 * 1000,
                                ),
                              ),
                              Expanded(
                                child: Slider(
                                  activeColor: const Color(0xffffbe60),
                                  value: (now - first).toDouble(),
                                  max: (last - first).toDouble(),
                                  onChanged: (ms) => p.seekTo(
                                    Duration(milliseconds: first + ms.round()),
                                  ),
                                ),
                              ),
                              Text(clipTime(last - first)),
                              const SizedBox(width: 18),
                            ],
                          ),
                        ),
                      );
                      final controls = Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (widget.view != null && compact)
                            Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: tools(widget.view!),
                            ),
                          if ((widget.view?.passes ?? 1) > 1)
                            Text(
                              'Проход $pass из ${widget.view!.passes}',
                              style: const TextStyle(color: Colors.white70),
                            ),
                          bar,
                        ],
                      );
                      if (seconds > 0) {
                        return Stack(
                          fit: StackFit.expand,
                          children: [
                            IgnorePointer(child: media),
                            Center(
                              child: Material(
                                color: Colors.black87,
                                borderRadius: BorderRadius.circular(14),
                                child: Padding(
                                  padding: const EdgeInsets.all(14),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        'Повтор через $seconds с',
                                        style: const TextStyle(
                                          color: Colors.white,
                                        ),
                                      ),
                                      TextButton(
                                        onPressed: cancelCount,
                                        child: const Text(
                                          'Отменить повтор',
                                          style: TextStyle(
                                            color: Color(0xffffbe60),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                        );
                      }
                      if (!full) {
                        return Column(
                          children: [
                            Expanded(child: media),
                            if (visible) controls,
                          ],
                        );
                      }
                      return Stack(
                        fit: StackFit.expand,
                        children: [
                          media,
                          if (visible) ...[
                            Align(
                              alignment: Alignment.topRight,
                              child: Material(
                                color: Colors.black54,
                                textStyle: const TextStyle(color: Colors.white),
                                child: IconTheme(
                                  data: const IconThemeData(
                                    color: Colors.white,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: tools(widget.view!),
                                  ),
                                ),
                              ),
                            ),
                            Align(
                              alignment: Alignment.bottomCenter,
                              child: ColoredBox(
                                color: Colors.black54,
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [controls, widget.navigation!],
                                ),
                              ),
                            ),
                          ],
                        ],
                      );
                    },
                  ),
          ),
        ),
      ),
    ),
  );
}
