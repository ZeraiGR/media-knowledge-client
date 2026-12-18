import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'design.dart';
import 'record_notes.dart';

Uri? storageUri(String input, {String? videoId}) {
  final uri = Uri.tryParse(input.trim());
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host != 'storage.yandexcloud.net' ||
      uri.port != 443 ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment ||
      !(videoId == null
          ? RegExp(
              r'^/[a-z0-9.-]+/infra-probe/[a-f0-9-]{36}\.bin$',
            ).hasMatch(uri.path)
          : RegExp(
                  r'^/[a-z0-9.-]+/videos/[a-f0-9]{32}\.mp4$',
                ).hasMatch(uri.path) &&
                uri.pathSegments.last == '$videoId.mp4') ||
      !RegExp(
        r'^[a-f0-9]{64}$',
      ).hasMatch(uri.queryParameters['X-Amz-Signature'] ?? '')) {
    return null;
  }
  return uri;
}

Uri? probeUri(String input) => storageUri(input);

String progressKey(Uri uri) => uri.pathSegments[1] == 'videos'
    ? 'video.positionMs.${uri.pathSegments.last}'
    : 'probe.positionMs.${uri.pathSegments.last}';

Duration resumePoint(int? ms, Duration duration) =>
    ms != null && ms > 0 && ms < duration.inMilliseconds
    ? Duration(milliseconds: ms)
    : Duration.zero;

String _time(Duration value) =>
    '${value.inMinutes.toString().padLeft(2, '0')}:${(value.inSeconds % 60).toString().padLeft(2, '0')}';

final _replies = stdin
    .transform(utf8.decoder)
    .transform(const LineSplitter())
    .asBroadcastStream();

Future<String> requestProbeLink() {
  stdout.writeln('MK_REQUEST_VIDEO');
  return _replies.first;
}

class S3Player extends StatefulWidget {
  const S3Player({
    super.key,
    this.requestLink,
    this.videoId,
    this.onChats,
    this.onSettings,
    this.title = 'Тестовая запись',
  });
  final Future<String> Function()? requestLink;
  final String? videoId;
  final VoidCallback? onChats, onSettings;
  final String title;

  @override
  State<S3Player> createState() => _S3PlayerState();
}

class _S3PlayerState extends State<S3Player> with WidgetsBindingObserver {
  final _input = TextEditingController();
  static const _stallLimit = Duration(seconds: 12);
  Timer? _stall;
  Duration _position = Duration.zero;
  Duration? _refreshAt;
  bool _wantsPlay = false;
  bool _seeking = false;
  VideoPlayerController? _player;
  SharedPreferences? _prefs;
  String? _key;
  String? _error;
  bool _loading = false;
  bool _saveFailed = false;
  int _lastMs = 0;
  double? _drag;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.requestLink != null) _open();
  }

  Future<void> _open({bool automatic = false}) async {
    if (_loading) return;
    setState(() {
      _error = null;
      _loading = true;
      _drag = null;
      _seeking = false;
    });
    try {
      await _releasePlayer();
      if (!mounted) return;
      final request = widget.requestLink;
      final input = request == null
          ? _input.text
          : await request().timeout(const Duration(seconds: 35));
      if (!mounted) return;
      final uri = storageUri(input, videoId: widget.videoId);
      if (uri == null) {
        if (request != null) throw StateError('Signing unavailable');
        _error =
            'Нужна временная ссылка на тестовую запись в Yandex Object Storage.';
        return;
      }
      _input.clear();
      final key = progressKey(uri);
      if (request != null && _key != null && key != _key) {
        throw StateError('Unexpected video');
      }
      _prefs ??= await SharedPreferences.getInstance();
      if (!mounted) return;
      final player = _player = VideoPlayerController.networkUrl(uri);
      await player.initialize().timeout(const Duration(seconds: 25));
      if (!mounted) return;
      if (_key != key) {
        _key = key;
        _position = resumePoint(_prefs!.getInt(key), player.value.duration);
        _lastMs = _position.inMilliseconds;
        _wantsPlay = _position == Duration.zero;
      }
      _refreshAt = automatic ? _position : null;
      if (_position > Duration.zero) {
        await player.seekTo(_position).timeout(_stallLimit);
      }
      if (!mounted) return;
      if (_wantsPlay) await player.play().timeout(_stallLimit);
      if (!mounted) return;
      if (player.value.hasError) throw StateError('Playback failed');
      player.addListener(_changed);
      _watchProgress();
    } catch (_) {
      if (mounted) _failed();
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _releasePlayer() async {
    _stall?.cancel();
    final old = _player;
    _player = null;
    old?.removeListener(_changed);
    await old?.dispose();
  }

  void _watchProgress() {
    _stall?.cancel();
    if (_wantsPlay && !_seeking) {
      _stall = Timer(_stallLimit, _interrupted);
    }
  }

  void _interrupted() {
    if (!mounted || _loading || _player == null) return;
    _save(force: true);
    if (widget.requestLink != null && _refreshAt == null) {
      _open(automatic: true);
    } else {
      _failed();
    }
  }

  void _failed() {
    _releasePlayer();
    setState(() {
      _error = widget.requestLink != null
          ? 'Не удалось воспроизвести видео. Проверьте сеть и запросите новую ссылку.'
          : 'Не удалось воспроизвести видео. Проверьте сеть и вставьте свежую ссылку.';
    });
  }

  void _changed() {
    final value = _player!.value;
    if (value.hasError) {
      _interrupted();
      return;
    }
    if (_seeking) return;
    if (value.isCompleted) {
      _wantsPlay = false;
      _stall?.cancel();
    } else if (value.position.inSeconds != _position.inSeconds) {
      _watchProgress();
    }
    _position = value.isCompleted ? Duration.zero : value.position;
    // Re-arm the automatic retry only after playback has actually advanced.
    if (_refreshAt != null &&
        _position - _refreshAt! >= const Duration(seconds: 5)) {
      _refreshAt = null;
    }
    _save(force: !value.isPlaying);
  }

  Future<void> _save({required bool force}) async {
    if (_key == null || _loading) return;
    final ms = _position.inMilliseconds;
    final delta = (ms - _lastMs).abs();
    if (delta == 0 || !force && delta < 2000) return;
    _lastMs = ms;
    bool ok;
    try {
      ok = await _prefs!.setInt(_key!, ms);
    } catch (_) {
      ok = false;
    }
    final failed = !ok;
    if (mounted && _saveFailed != failed) setState(() => _saveFailed = failed);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _save(force: true);
  }

  Future<void> _toggle() async {
    final player = _player;
    if (player == null) return;
    setState(() => _wantsPlay = !_wantsPlay);
    _watchProgress();
    try {
      if (_wantsPlay) {
        await player.play().timeout(_stallLimit);
      } else {
        await player.pause().timeout(_stallLimit);
        if (player == _player) await _save(force: true);
      }
    } catch (_) {
      if (player == _player) _interrupted();
    }
  }

  Future<void> _seek(double ms) async {
    final player = _player;
    if (player == null || _seeking) return;
    setState(() => _seeking = true);
    _stall?.cancel();
    _position = Duration(milliseconds: ms.round());
    try {
      await player.seekTo(_position).timeout(_stallLimit);
      if (player == _player) await _save(force: true);
    } catch (_) {
      if (player == _player) _interrupted();
    } finally {
      if (mounted && player == _player) {
        setState(() {
          _seeking = false;
          _drag = null;
        });
        _watchProgress();
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _save(force: true);
    _releasePlayer();
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final player = _player;
    if (widget.videoId != null &&
        player != null &&
        _error == null &&
        !_loading &&
        MediaQuery.orientationOf(context) == Orientation.portrait) {
      return _record(player);
    }
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: _loading
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const CircularProgressIndicator(),
                    if (_position > Duration.zero) ...[
                      const SizedBox(height: 16),
                      Text('Восстанавливаем видео с ${_time(_position)}…'),
                    ],
                  ],
                )
              : player == null || _error != null
              ? _source()
              : _video(player),
        ),
      ),
    );
  }

  Widget _source() => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 480),
    child: SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_error != null)
            Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          if (_position > Duration.zero)
            Text('Продолжить с ${_time(_position)}'),
          if (widget.requestLink == null) ...[
            const Text(
              'Откройте тестовое видео из закрытого S3. Позиция сохранится на этом Mac.',
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _input,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(
                labelText: 'Временная ссылка на видео',
              ),
              onSubmitted: (_) => _open(),
            ),
          ],
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: _open,
            icon: const Icon(Icons.play_arrow),
            label: Text(
              widget.requestLink != null
                  ? 'Получить новую ссылку'
                  : 'Воспроизвести',
            ),
          ),
        ],
      ),
    ),
  );

  Widget _record(VideoPlayerController player) {
    void leave(VoidCallback? action) {
      Navigator.pop(context);
      action?.call();
    }

    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        toolbarHeight: 60,
        titleSpacing: 20,
        title: Text(
          widget.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 13),
        ),
        actions: [
          IconButton(
            tooltip: 'Закрыть',
            onPressed: () => Navigator.pop(context),
            icon: const Icon(LucideIcons.x, size: 20),
          ),
          const SizedBox(width: 16),
        ],
      ),
      bottomNavigationBar: ChatNav(
        onChats: () => leave(widget.onChats),
        onSettings: () => leave(widget.onSettings),
      ),
      body: SafeArea(
        child: Column(
          children: [
            Flexible(
              flex: 5,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(26),
                child: AspectRatio(
                  aspectRatio: 16 / 9,
                  child: ColoredBox(
                    color: Colors.black,
                    child: ValueListenableBuilder(
                      valueListenable: player,
                      child: VideoPlayer(player),
                      builder: (_, value, video) {
                        final pos =
                            _drag ?? value.position.inMilliseconds.toDouble();
                        final end = value.duration.inMilliseconds.toDouble();
                        return Stack(
                          fit: StackFit.expand,
                          children: [
                            GestureDetector(
                              onTap: _toggle,
                              child: Center(
                                child: AspectRatio(
                                  aspectRatio: value.aspectRatio,
                                  child: video,
                                ),
                              ),
                            ),
                            if (_seeking || (_wantsPlay && value.isBuffering))
                              const Center(
                                child: CircularProgressIndicator(
                                  color: Colors.white,
                                ),
                              )
                            else if (!_wantsPlay)
                              Center(
                                child: IconButton.filled(
                                  onPressed: _toggle,
                                  style: IconButton.styleFrom(
                                    backgroundColor: Colors.white,
                                    foregroundColor: Colors.black,
                                  ),
                                  icon: const Icon(
                                    Icons.play_arrow_rounded,
                                    size: 36,
                                  ),
                                ),
                              ),
                            Positioned(
                              left: 8,
                              bottom: 8,
                              right: 8,
                              child: Material(
                                color: Colors.black45,
                                borderRadius: BorderRadius.circular(12),
                                child: IconTheme(
                                  data: const IconThemeData(
                                    color: Colors.white,
                                    size: 16,
                                  ),
                                  child: Row(
                                    children: [
                                      IconButton(
                                        color: Colors.white,
                                        tooltip: _wantsPlay
                                            ? 'Пауза'
                                            : 'Воспроизвести',
                                        onPressed: _toggle,
                                        icon: Icon(
                                          _wantsPlay
                                              ? Icons.pause
                                              : Icons.play_arrow,
                                        ),
                                      ),
                                      IconButton(
                                        color: Colors.white,
                                        tooltip: value.volume == 0
                                            ? 'Включить звук'
                                            : 'Выключить звук',
                                        onPressed: () => player.setVolume(
                                          value.volume == 0 ? 1 : 0,
                                        ),
                                        icon: Icon(
                                          value.volume == 0
                                              ? LucideIcons.volumeX
                                              : LucideIcons.volume2,
                                        ),
                                      ),
                                      Text(
                                        _time(
                                          Duration(milliseconds: pos.round()),
                                        ),
                                        style: const TextStyle(
                                          fontSize: 12,
                                          color: Colors.white,
                                        ),
                                      ),
                                      Expanded(
                                        child: Slider(
                                          activeColor: Colors.white,
                                          inactiveColor: Colors.white38,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                          ),
                                          value: pos.clamp(0, end),
                                          max: end,
                                          onChanged: _seeking
                                              ? null
                                              : (ms) =>
                                                    setState(() => _drag = ms),
                                          onChangeEnd: _seek,
                                        ),
                                      ),
                                      Text(
                                        _time(value.duration),
                                        style: const TextStyle(
                                          fontSize: 12,
                                          color: Colors.white,
                                        ),
                                      ),
                                      PopupMenuButton<double>(
                                        tooltip: 'Скорость',
                                        icon: const Icon(
                                          LucideIcons.settings,
                                          color: Colors.white,
                                          size: 18,
                                        ),
                                        onSelected: player.setPlaybackSpeed,
                                        itemBuilder: (_) => [
                                          for (final speed in [
                                            0.5,
                                            1.0,
                                            1.25,
                                            1.5,
                                            2.0,
                                          ])
                                            PopupMenuItem(
                                              value: speed,
                                              child: Text('$speed×'),
                                            ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
              ),
            ),
            if (_saveFailed)
              const Text('Не удалось сохранить позицию просмотра.'),
            Expanded(
              flex: 6,
              child: RecordNotes(
                id: widget.videoId!,
                title: widget.title,
                prefs: _prefs!,
                position: () => player.value.position,
                seek: _seek,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _video(VideoPlayerController player) => Column(
    children: [
      Expanded(
        child: Center(
          child: AspectRatio(
            aspectRatio: player.value.aspectRatio,
            child: ValueListenableBuilder(
              valueListenable: player,
              child: VideoPlayer(player),
              builder: (context, value, video) => Stack(
                fit: StackFit.expand,
                children: [
                  video!,
                  if (_seeking || (_wantsPlay && value.isBuffering))
                    const Center(child: CircularProgressIndicator()),
                ],
              ),
            ),
          ),
        ),
      ),
      ValueListenableBuilder(
        valueListenable: player,
        builder: (context, value, _) {
          final current = _drag ?? value.position.inMilliseconds.toDouble();
          final end = value.duration.inMilliseconds.toDouble();
          return Row(
            children: [
              IconButton.filled(
                tooltip: _wantsPlay ? 'Пауза' : 'Воспроизвести',
                onPressed: _toggle,
                icon: Icon(_wantsPlay ? Icons.pause : Icons.play_arrow),
              ),
              const SizedBox(width: 12),
              Text(_time(Duration(milliseconds: current.round()))),
              Expanded(
                child: Slider(
                  value: current.clamp(0, end),
                  max: end,
                  onChanged: _seeking
                      ? null
                      : (ms) => setState(() => _drag = ms),
                  onChangeEnd: _seek,
                  semanticFormatterCallback: (v) =>
                      _time(Duration(milliseconds: v.round())),
                ),
              ),
              Text(_time(value.duration)),
            ],
          );
        },
      ),
      if (_saveFailed)
        const Text(
          'Не удалось сохранить позицию просмотра на этом устройстве.',
        ),
    ],
  );
}
