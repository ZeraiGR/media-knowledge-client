import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'design.dart';
import 'record_notes.dart';
import 'fragment_editor.dart';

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
  static const _platform = MethodChannel('media_knowledge/video');
  bool _fullscreen = false;
  bool _pip = false;
  bool _pipAvailable = false;
  bool _editing = false;
  bool _previewFailed = false;
  int? _stopMs;
  int _playRequest = 0;
  int _tab = 0;

  bool _controlsVisible = true;
  Timer? _hideControls;
  int _lastMs = 0;
  double? _drag;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (Platform.isAndroid && widget.videoId != null) {
      _platform.setMethodCallHandler((call) async {
        if (mounted && call.method == 'pipChanged') {
          setState(() => _pip = call.arguments == true);
          if (!_pip) _showControls();
        }
      });
      _platform.invokeMethod<bool>('pipAvailable').then((ok) {
        if (mounted) setState(() => _pipAvailable = ok == true);
      });
    }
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
      if (widget.videoId != null) _showControls();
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
    if (_editing) {
      _stall?.cancel();
      _stopMs = null;
      _wantsPlay = false;
      if (!_previewFailed) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Просмотр прерван. Можно сохранить границы.'),
          ),
        );
      }
      _previewFailed = true;
      return;
    }
    _save(force: true);
    if (widget.requestLink != null && _refreshAt == null) {
      _open(automatic: true);
    } else {
      _failed();
    }
  }

  void _failed() {
    if (_fullscreen) _setFullscreen(false);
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
    if (_stopMs case final int stop
        when value.position.inMilliseconds >= stop || value.isCompleted) {
      _stopMs = null;
      _finishClip(stop);
      return;
    }
    if (value.isCompleted) {
      if (_wantsPlay) {
        _wantsPlay = false;
        _showControls();
      }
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
    if (_key == null || _loading || _editing) return;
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

  Future<void> _pauseClip() async {
    _playRequest++;
    _stopMs = null;
    if (_wantsPlay && mounted) await _toggle();
  }

  Future<void> _finishClip(int end) async {
    final current = _playRequest;
    if (_wantsPlay) await _toggle();
    if (mounted && current == _playRequest) await _seek(end.toDouble());
  }

  Future<void> _playClip(int start, int? end) async {
    if (_previewFailed) return;
    final request = ++_playRequest;
    _stopMs = null;
    if (_wantsPlay) await _toggle();
    if (!mounted || request != _playRequest || _seeking) return;
    await _seek(start.toDouble());
    if (!mounted ||
        _loading ||
        _player == null ||
        request != _playRequest ||
        end == null) {
      return;
    }
    _stopMs = end;
    await _toggle();
  }

  Future<Map<String, dynamic>?> _editClip(
    Map<String, dynamic>? original,
  ) async {
    final player = _player;
    if (player == null || _seeking || _editing) return null;
    final initial = player.value.position;
    await _save(force: true);
    if (!mounted || player != _player) return null;
    setState(() => _editing = true);
    try {
      return await editFragment(
        context,
        id: widget.videoId!,
        frameSource: () async {
          final link = await widget.requestLink?.call() ?? player.dataSource;
          return storageUri(link, videoId: widget.videoId)?.toString();
        },
        player: player,
        play: _playClip,
        pause: _pauseClip,
        original: original,
      );
    } finally {
      if (mounted && player == _player && !_previewFailed) {
        await _seek(initial.inMilliseconds.toDouble());
      }
      if (mounted) setState(() => _editing = false);
      if (mounted && _previewFailed) {
        _previewFailed = false;
        _position = initial;
        // Let RecordNotes persist the returned edit before replacing the player.
        WidgetsBinding.instance.addPostFrameCallback((_) => _interrupted());
      }
    }
  }

  Future<void> _listClips() async {
    final rows =
        (_prefs!.getStringList('video.annotations.${widget.videoId}') ?? [])
            .map((item) => jsonDecode(item) as Map<String, dynamic>)
            .where((e) => e['tab'] == 2);
    final clip = await panel<Map<String, dynamic>>(
      context,
      'Фрагменты',
      Builder(
        builder: (ctx) => Column(
          children: [
            if (rows.isEmpty) const Text('В записи пока нет фрагментов.'),
            for (final row in rows)
              ListTile(
                leading: const Icon(LucideIcons.play),
                title: Text(row['name']),
                subtitle: Text(
                  '${clipTime(row["ms"])}–${clipTime(row["end"])}',
                ),
                onTap: () => Navigator.pop(ctx, row),
              ),
          ],
        ),
      ),
      bottom: true,
    );
    if (mounted && clip != null) await _playClip(clip['ms'], clip['end']);
  }

  Future<void> _androidAction(String method) async {
    final ok = await _platform.invokeMethod<bool>(method);
    if (mounted && ok != true) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            method == 'pip'
                ? 'Проверьте разрешение на режим «Картинка в картинке».'
                : 'Трансляция экрана недоступна на этом устройстве.',
          ),
        ),
      );
    }
  }

  Future<void> _toggle() async {
    final player = _player;
    if (player == null) return;
    setState(() => _wantsPlay = !_wantsPlay);
    _showControls();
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

  void _toggleControls() {
    if (_controlsVisible) {
      _hideControls?.cancel();
      setState(() => _controlsVisible = false);
    } else {
      _showControls();
    }
  }

  void _showControls() {
    if (!_controlsVisible) setState(() => _controlsVisible = true);
    _scheduleControlsHide();
  }

  void _scheduleControlsHide() {
    _hideControls?.cancel();
    if (_controlsVisible &&
        widget.videoId != null &&
        _wantsPlay &&
        !MediaQuery.accessibleNavigationOf(context)) {
      _hideControls = Timer(const Duration(seconds: 3), () {
        if (mounted && _drag == null && _wantsPlay) {
          setState(() => _controlsVisible = false);
        }
      });
    }
  }

  void _setFullscreen(bool value) {
    setState(() => _fullscreen = value);
    _showControls();
    _systemBars(value);
  }

  void _systemBars(bool fullscreen) {
    if (Platform.isAndroid) {
      const MethodChannel(
        'media_knowledge/video',
      ).invokeMethod<void>('fullscreen', fullscreen);
    } else if (Platform.isIOS) {
      SystemChrome.setEnabledSystemUIMode(
        fullscreen ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
      );
    }
  }

  @override
  void dispose() {
    _hideControls?.cancel();
    if (Platform.isAndroid && widget.videoId != null) {
      _platform.setMethodCallHandler(null);
    }
    if (_fullscreen) _systemBars(false);
    WidgetsBinding.instance.removeObserver(this);
    _save(force: true);
    _releasePlayer();
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final player = _player;
    if (_pip && player != null) {
      return ColoredBox(
        color: Colors.black,
        child: Center(
          child: AspectRatio(
            aspectRatio: player.value.aspectRatio,
            child: VideoPlayer(player),
          ),
        ),
      );
    }
    if (_fullscreen) {
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (popped, _) {
          if (!popped) _setFullscreen(false);
        },
        child: Scaffold(
          backgroundColor: Colors.black,
          body: SafeArea(
            child: player == null || _loading
                ? const Center(child: CircularProgressIndicator())
                : _surface(player),
          ),
        ),
      );
    }
    if (widget.videoId != null &&
        player != null &&
        _error == null &&
        !_loading &&
        (MediaQuery.orientationOf(context) == Orientation.portrait ||
            _editing)) {
      return _record(player);
    }
    if (widget.videoId != null &&
        player != null &&
        !_loading &&
        _error == null) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: SafeArea(
          child: Stack(
            children: [
              Positioned.fill(child: _surface(player)),
              if (_controlsVisible)
                Positioned(
                  left: 8,
                  top: 8,
                  child: BackButton(color: Colors.white),
                ),
            ],
          ),
        ),
      );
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
                borderRadius: BorderRadius.circular(28),
                child: AspectRatio(
                  aspectRatio: 16 / 9,
                  child: _surface(player),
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
                seek: (ms) {
                  _stopMs = null;
                  _seek(ms);
                },
                editClip: _editClip,
                playClip: _playClip,
                initialTab: _tab,
                onTab: (value) => _tab = value,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _fullscreenButton() => IconButton(
    tooltip: _fullscreen ? 'Свернуть' : 'На весь экран',
    onPressed: () => _setFullscreen(!_fullscreen),
    icon: Icon(
      _fullscreen ? LucideIcons.minimize : LucideIcons.maximize,
      size: 16,
      color: Colors.white,
    ),
  );

  Widget _surface(VideoPlayerController player) => ColoredBox(
    color: Colors.black,
    child: ValueListenableBuilder(
      valueListenable: player,
      child: VideoPlayer(player),
      builder: (context, value, video) {
        final pos = _drag ?? value.position.inMilliseconds.toDouble();
        final end = value.duration.inMilliseconds.toDouble();
        final controls = !_editing && _controlsVisible;
        Widget skip(int seconds) => IconButton.filled(
          tooltip: seconds < 0 ? 'Назад на 10 секунд' : 'Вперёд на 10 секунд',
          onPressed: _seeking
              ? null
              : () {
                  _stopMs = null;
                  _seek((pos + seconds * 1000).clamp(0.0, end));
                },
          style: IconButton.styleFrom(
            backgroundColor: Colors.black45,
            foregroundColor: Colors.white,
          ),
          icon: Icon(seconds < 0 ? Icons.replay_10 : Icons.forward_10),
        );
        return Listener(
          onPointerDown: (_) => _hideControls?.cancel(),
          onPointerUp: (_) => _scheduleControlsHide(),
          onPointerCancel: (_) => _scheduleControlsHide(),
          child: Stack(
            fit: StackFit.expand,
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _editing ? null : _toggleControls,
                child: Center(
                  child: AspectRatio(
                    aspectRatio: value.aspectRatio,
                    child: video,
                  ),
                ),
              ),
              if (_seeking || (_wantsPlay && value.isBuffering))
                const Center(
                  child: CircularProgressIndicator(color: Colors.white),
                )
              else if (controls)
                Center(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      skip(-10),
                      const SizedBox(width: 8),
                      IconButton.filled(
                        onPressed: _toggle,
                        style: IconButton.styleFrom(
                          backgroundColor: Colors.white,
                          fixedSize: const Size.square(59),
                          foregroundColor: Colors.black,
                        ),
                        icon: Icon(
                          _wantsPlay
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          size: 36,
                        ),
                      ),
                      const SizedBox(width: 8),
                      skip(10),
                    ],
                  ),
                ),
              if (controls)
                Positioned(
                  top: 8,
                  right: 8,
                  child: Material(
                    color: Colors.black45,
                    borderRadius: BorderRadius.circular(10),
                    child: SizedBox(
                      height: 40,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_fullscreen)
                            IconButton(
                              tooltip: 'Фрагменты',
                              onPressed: _listClips,
                              icon: const Icon(
                                LucideIcons.listVideo,
                                size: 17,
                                color: Colors.white,
                              ),
                            ),
                          if (Platform.isAndroid)
                            IconButton(
                              tooltip: 'Трансляция экрана',
                              onPressed: () => _androidAction('castSettings'),
                              icon: const Icon(
                                LucideIcons.cast,
                                size: 16,
                                color: Colors.white,
                              ),
                            ),
                          if (_pipAvailable)
                            IconButton(
                              tooltip: 'Картинка в картинке',
                              onPressed: () => _androidAction('pip'),
                              icon: const Icon(
                                LucideIcons.pictureInPicture2,
                                size: 17,
                                color: Colors.white,
                              ),
                            ),
                          _fullscreenButton(),
                        ],
                      ),
                    ),
                  ),
                ),
              if (controls)
                Positioned(
                  left: 8,
                  bottom: 8,
                  right: 8,
                  child: Material(
                    color: Colors.black45,
                    borderRadius: BorderRadius.circular(12),
                    child: SizedBox(
                      height: 40,
                      child: IconTheme(
                        data: const IconThemeData(
                          color: Colors.white,
                          size: 16,
                        ),
                        child: Row(
                          children: [
                            IconButton(
                              color: Colors.white,
                              tooltip: _wantsPlay ? 'Пауза' : 'Воспроизвести',
                              onPressed: _toggle,
                              icon: Icon(
                                _wantsPlay ? Icons.pause : Icons.play_arrow,
                              ),
                            ),
                            IconButton(
                              color: Colors.white,
                              tooltip: value.volume == 0
                                  ? 'Включить звук'
                                  : 'Выключить звук',
                              onPressed: () =>
                                  player.setVolume(value.volume == 0 ? 1 : 0),
                              icon: Icon(
                                value.volume == 0
                                    ? LucideIcons.volumeX
                                    : LucideIcons.volume2,
                              ),
                            ),
                            Text(
                              _time(Duration(milliseconds: pos.round())),
                              style: const TextStyle(
                                fontSize: 12,
                                color: Colors.white,
                              ),
                            ),
                            Expanded(
                              child: SliderTheme(
                                data: SliderTheme.of(context).copyWith(
                                  trackHeight: 4,
                                  thumbShape: const RoundSliderThumbShape(
                                    enabledThumbRadius: 4,
                                  ),
                                ),
                                child: Slider(
                                  thumbColor: const Color(0xffffbe5c),
                                  activeColor: Colors.white,
                                  inactiveColor: Colors.white38,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                  ),
                                  value: pos.clamp(0, end),
                                  max: end,
                                  onChanged: _seeking
                                      ? null
                                      : (ms) => setState(() => _drag = ms),
                                  onChangeEnd: (ms) {
                                    _stopMs = null;
                                    _seek(ms);
                                    _showControls();
                                  },
                                ),
                              ),
                            ),
                            Text(
                              '-${_time(Duration(milliseconds: (end - pos).clamp(0, end).round()))}',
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
                                for (final speed in [0.5, 1.0, 1.25, 1.5, 2.0])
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
                ),
            ],
          ),
        );
      },
    ),
  );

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
              if (widget.videoId != null) _fullscreenButton(),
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
