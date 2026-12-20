import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';
import 'design.dart';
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
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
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
                    child: const Text('Копировать'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: FilledButton(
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
                    child: const Text('Поделиться'),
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
  });
  final int startIndex;
  final ValueChanged<String>? onStep;
  final String title;
  final List<SessionClip> items;
  @override
  State<CollectionPlayer> createState() => _CollectionPlayerState();
}

class _CollectionPlayerState extends State<CollectionPlayer> {
  late int index = widget.startIndex;
  int generation = 0;
  bool finished = false;
  bool repeat = false;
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
      setState(() => finished = true);
      widget.onStep?.call('');
    }
  }

  @override
  Widget build(BuildContext context) {
    final clip = widget.items[index];
    final request = generation;
    return _SharedPlayer(
      clip.link,
      clip.title,
      clip.playback,
      clip.format,
      clip.localFile,
      key: ValueKey(generation),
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
  });
  final VoidCallback? onFinished;
  final VoidCallback? onStarted;
  final Widget? navigation;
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

  Future<void> checkEnd() async {
    final p = player!;
    if (p.value.hasError) {
      if (mounted && !failed) setState(() => failed = true);
      return;
    }
    if (stopping ||
        failed ||
        (!p.value.isCompleted &&
            (!p.value.isPlaying || p.value.position.inMilliseconds < last))) {
      return;
    }
    stopping = true;
    try {
      await p.pause();
      if (mounted) await p.seekTo(Duration(milliseconds: last));
      if (mounted) widget.onFinished?.call();
    } catch (_) {
      if (mounted) setState(() => failed = true);
    } finally {
      if (mounted) setState(() => stopping = false);
    }
  }

  @override
  void dispose() {
    playbackRoutes.unsubscribe(this);
    player?.removeListener(checkEnd);
    player?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.black,
    appBar: AppBar(title: Text(widget.title, overflow: TextOverflow.ellipsis)),
    bottomNavigationBar: widget.navigation,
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
          ? const Center(child: CircularProgressIndicator(color: Colors.white))
          : ValueListenableBuilder(
              valueListenable: player!,
              builder: (context, value, _) {
                final p = player!;
                final now = value.position.inMilliseconds.clamp(first, last);
                return Column(
                  children: [
                    Expanded(
                      child: Center(
                        child: AspectRatio(
                          aspectRatio: value.aspectRatio,
                          child: widget.format == 'mp4'
                              ? VideoPlayer(p)
                              : const AudioArtwork(),
                        ),
                      ),
                    ),
                    IconTheme(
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
                    ),
                  ],
                );
              },
            ),
    ),
  );
}
