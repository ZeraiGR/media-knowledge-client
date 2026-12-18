import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import 'library_api.dart';
import 's3_player.dart';

class VideoLibrary extends StatefulWidget {
  const VideoLibrary({
    super.key,
    required this.origin,
    required this.client,
    required this.onSettings,
    required this.updateAvailable,
  });

  final Uri origin;
  final http.Client client;
  final VoidCallback onSettings;
  final bool updateAvailable;

  @override
  State<VideoLibrary> createState() => _VideoLibraryState();
}

class _VideoLibraryState extends State<VideoLibrary> {
  late final _api = LibraryApi(widget.origin, widget.client);
  final _videos = <VideoEntry>[];
  bool _loading = false;
  bool _adding = false;
  double? _progress;
  String? _error;
  VideoEntry? _pending;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (_adding || _loading || _pending != null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final videos = await _api.list();
      if (!mounted) return;
      _videos
        ..clear()
        ..addAll(videos);
    } catch (e) {
      _error = e is LibraryError
          ? e.message
          : 'Не удалось открыть список. Проверьте подключение к Tailscale.';
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _add() async {
    if (_adding || _loading) return;
    setState(() {
      _error = null;
      _adding = true;
      _progress = null;
    });
    try {
      if (_pending == null) {
        final file = await openFile(
          acceptedTypeGroups: const [
            XTypeGroup(
              label: 'MP4',
              extensions: ['mp4'],
              mimeTypes: ['video/mp4'],
              uniformTypeIdentifiers: ['public.mpeg-4'],
            ),
          ],
        );
        if (file == null || !mounted) return;
        _pending = await _api.upload(file, (fraction) {
          if (mounted) setState(() => _progress = fraction);
        });
      }
      final entry = _pending!;
      if (mounted) setState(() {});
      await _api.complete(entry.id);
      if (!mounted) return;
      _pending = null;
      _videos.removeWhere((item) => item.id == entry.id);
      _videos.insert(0, entry);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Text('Видео в медиатеке'),
          action: SnackBarAction(
            label: 'Смотреть',
            onPressed: () => _play(entry),
          ),
        ),
      );
    } catch (e) {
      _error = _pending != null
          ? 'Файл передан. Повторите подтверждение, чтобы добавить видео в медиатеку.'
          : e is LibraryError
          ? e.message
          : 'Не удалось добавить видео. Проверьте соединение и выберите файл ещё раз.';
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  void _play(VideoEntry item) {
    if (!mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => S3Player(
          videoId: item.id,
          title: item.title,
          requestLink: () => _api.playback(item.id),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final busy = _loading || _adding;
    final progress = _progress;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Медиатека'),
        actions: [
          IconButton(
            onPressed: busy || _pending != null ? null : _load,
            icon: const Icon(Icons.refresh),
            tooltip: 'Обновить список',
          ),
          IconButton(
            onPressed: _adding ? null : widget.onSettings,
            icon: Badge(
              isLabelVisible: widget.updateAvailable,
              child: const Icon(Icons.settings_outlined),
            ),
            tooltip: 'Настройки',
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_loading) const LinearProgressIndicator(),
                if (_error case final message?)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                    child: Text(message, style: TextStyle(color: colors.error)),
                  ),
                Expanded(
                  child: _videos.isEmpty
                      ? Center(
                          child: SingleChildScrollView(
                            padding: const EdgeInsets.all(24),
                            child: Column(
                              children: [
                                Icon(
                                  Icons.video_library_outlined,
                                  size: 56,
                                  color: colors.primary,
                                ),
                                const SizedBox(height: 18),
                                Text(
                                  _loading
                                      ? 'Открываем медиатеку…'
                                      : _error != null
                                      ? 'Медиатека'
                                      : 'Добавьте первое видео',
                                  style: theme.textTheme.titleLarge,
                                  textAlign: TextAlign.center,
                                ),
                                const SizedBox(height: 8),
                                Text(
                                  'MP4 до 1 ГиБ. Исходный файл останется на устройстве.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        )
                      : RefreshIndicator(
                          onRefresh: _load,
                          child: ListView.separated(
                            physics: const AlwaysScrollableScrollPhysics(),
                            padding: const EdgeInsets.all(16),
                            itemCount: _videos.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(height: 8),
                            itemBuilder: (context, index) {
                              final video = _videos[index];
                              return Material(
                                color: colors.surfaceContainer,
                                borderRadius: BorderRadius.circular(16),
                                clipBehavior: Clip.antiAlias,
                                child: ListTile(
                                  leading: Icon(
                                    Icons.play_circle_fill_rounded,
                                    size: 38,
                                    color: colors.primary,
                                  ),
                                  title: Text(
                                    video.title,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  subtitle: Text(
                                    'MP4 · ${(video.bytes / 1048576).toStringAsFixed(1)} МиБ',
                                  ),
                                  onTap: () => _play(video),
                                ),
                              );
                            },
                          ),
                        ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
                  child: _adding
                      ? Column(
                          children: [
                            Text(
                              _pending != null
                                  ? 'Проверяем загрузку…'
                                  : progress == null
                                  ? 'Подготовка видео…'
                                  : 'Загрузка · ${(progress * 100).floor()} %',
                            ),
                            const SizedBox(height: 12),
                            LinearProgressIndicator(value: progress),
                            const SizedBox(height: 8),
                            const Text('Оставьте приложение открытым.'),
                          ],
                        )
                      : FilledButton.icon(
                          onPressed: busy ? null : _add,
                          icon: Icon(
                            _pending == null ? Icons.add : Icons.refresh,
                          ),
                          label: Text(
                            _pending == null
                                ? 'Добавить видео'
                                : 'Подтвердить загрузку',
                          ),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(52),
                          ),
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
