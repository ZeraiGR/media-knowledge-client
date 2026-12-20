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
import 'local_speech.dart';
import 'learning_plan.dart';
import 'study_sync.dart';
import 'transcript_sync.dart';
import 'record_timeline.dart';
import 'record_links.dart';
import 'fragment_editor.dart';

Uri? storageUri(String input, {String? videoId, String format = 'mp4'}) {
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
                  r'^/[a-z0-9.-]+/videos/[a-f0-9]{32}\.(mp4|mp3|wav|m4a)$',
                ).hasMatch(uri.path) &&
                uri.pathSegments.last == '$videoId.$format') ||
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
    this.readOnly = false,
    this.startMs,
    this.transcriptSync,
    this.study,
    this.learning,
    this.localFile,
    this.editRecording,
    this.videoId,
    this.format = 'mp4',
    this.onClose,
    this.onFullscreen,
    this.onChats,
    this.onSettings,
    this.title = 'Тестовая запись',
  });
  final bool readOnly;
  final int? startMs;
  final TranscriptSync? transcriptSync;
  final LearningPlan? learning;
  final File? localFile;
  final StudySync? study;
  final Future<String> Function()? requestLink;
  final String? videoId;
  final String format;
  bool get audio => format != 'mp4';
  final Future<String?> Function()? editRecording;
  final VoidCallback? onChats, onSettings, onClose;
  final ValueChanged<bool>? onFullscreen;
  final String title;

  @override
  State<S3Player> createState() => _S3PlayerState();
}

class _S3PlayerState extends State<S3Player>
    with WidgetsBindingObserver, RouteAware {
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
  bool get docked => widget.onClose != null;
  final _focus = FocusNode();
  bool _pip = false;
  bool _pipAvailable = false;
  bool _editing = false;
  bool _previewFailed = false;
  int? _stopMs;
  Annotation? _repeating;
  void _cancelRange() {
    _playRequest++;
    _stopMs = null;
    _repeating = null;
  }

  void _stopRepeat() => setState(_cancelRange);

  int _playRequest = 0;
  String? _updatedTitle;
  String get _title => docked ? widget.title : (_updatedTitle ?? widget.title);
  int? _tab;
  Future<void> _editRecording() async {
    await _pauseClip();
    if (!mounted) return;
    final title = await widget.editRecording!();
    if (mounted && title != null) setState(() => _updatedTitle = title);
  }

  Future<void> _share(Annotation? clip) async {
    await _pauseClip();
    if (!mounted || _player == null) return;
    await showSharing(
      context,
      id: widget.videoId!,
      format: widget.format,
      title: _title,
      prefs: _prefs!,
      position: _player!.value.position.inMilliseconds,
      fragment: clip,
      playback: widget.requestLink ?? () async => _player!.dataSource,
    );
  }

  RecordTimeline? _timeline;
  void _studyChanged() {
    if (!mounted || _loading || _player == null || _prefs == null) return;
    setState(_reloadTimeline);
  }

  void _reloadTimeline() {
    if (widget.videoId == null || widget.readOnly) return;
    final rows = annotations(_prefs!, widget.videoId!);
    if (_repeating case final loop?) {
      if (!rows.any(
        (row) =>
            row['tab'] == 2 &&
            row['id'] == loop['id'] &&
            row['ms'] == loop['ms'] &&
            row['end'] == loop['end'],
      )) {
        _cancelRange();
      }
    }
    _timeline = RecordTimeline(rows, _player!.value.duration.inMilliseconds);
  }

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
        if (mounted) {
          setState(() => _pipAvailable = !widget.audio && ok == true);
        }
      });
    }
    if (docked) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _focus.requestFocus();
        _platform.setMethodCallHandler((call) async {
          if (mounted && call.method == 'exitFullscreen' && _fullscreen) {
            _setFullscreen(false);
          }
        });
      });
    }
    widget.study?.addListener(_studyChanged);
    if (widget.requestLink != null) _open();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route is PageRoute) playbackRoutes.subscribe(this, route);
  }

  @override
  void didPushNext() {
    if (_wantsPlay && !_loading) _pauseClip();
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
      final studyReady = _key == null
          ? widget.study?.refresh(open: true)
          : null;
      final request = widget.requestLink;
      final local = widget.localFile;
      final input = local != null
          ? ''
          : request == null
          ? _input.text
          : await request().timeout(const Duration(seconds: 35));
      if (!mounted) return;
      final uri = storageUri(
        input,
        videoId: widget.videoId,
        format: widget.format,
      );
      if (local == null && uri == null) {
        if (request != null) throw StateError('Signing unavailable');
        _error =
            'Нужна временная ссылка на тестовую запись в Yandex Object Storage.';
        return;
      }
      _input.clear();
      final key = local == null
          ? progressKey(uri!)
          : 'video.positionMs.${widget.videoId}.${widget.format}';
      if (request != null && _key != null && key != _key) {
        throw StateError('Unexpected video');
      }
      if (!widget.readOnly || widget.study?.isReader == true) {
        _prefs ??= await SharedPreferences.getInstance();
      }
      if (!mounted) return;
      final player = _player = local == null
          ? VideoPlayerController.networkUrl(uri!)
          : VideoPlayerController.file(local);
      await player.initialize().timeout(const Duration(seconds: 25));
      if (local == null) {
        await studyReady;
      } else {
        unawaited(studyReady);
      }
      if (!mounted) return;
      _reloadTimeline();
      if (_key != key) {
        _key = key;
        _position = resumePoint(
          widget.startMs ?? widget.study?.position ?? _prefs?.getInt(key),
          player.value.duration,
        );
        _lastMs = _position.inMilliseconds;
        _wantsPlay = widget.startMs != null || _position == Duration.zero;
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
    _cancelRange();
    if (_editing) {
      _stall?.cancel();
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
      _error = widget.localFile != null
          ? 'Не удалось открыть копию. Удалите её с устройства и скачайте заново.'
          : widget.requestLink != null
          ? 'Не удалось воспроизвести запись. Проверьте сеть и запросите новую ссылку.'
          : 'Не удалось воспроизвести запись. Проверьте сеть и вставьте свежую ссылку.';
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
      if (_repeating case final loop? when _wantsPlay) {
        unawaited(_restartClip(loop, stop));
      } else {
        _repeating = null;
        _finishClip(stop);
      }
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
    if ((widget.readOnly && widget.study?.isReader != true) ||
        _key == null ||
        _loading ||
        _editing) {
      return;
    }
    final ms = _position.inMilliseconds;
    final delta = (ms - _lastMs).abs();
    if (delta == 0 || !force && delta < 2000) return;
    _lastMs = ms;
    bool ok;
    try {
      final study = widget.study;
      if (study == null) {
        ok = await _prefs!.setInt(_key!, ms);
      } else {
        await study.savePosition(ms);
        ok = true;
      }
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

  Future<void> _restartClip(Annotation loop, int stop) async {
    final request = _playRequest;
    final player = _player!;
    await _seek((loop['ms'] as int).toDouble(), save: false);
    if (!mounted || request != _playRequest || player != _player) return;
    _stopMs = stop;
    // At EOF the platform can pause by itself. A user pause always wins.
    if (_wantsPlay && !player.value.isPlaying) {
      try {
        await player.play().timeout(_stallLimit);
      } catch (_) {
        if (mounted && player == _player && request == _playRequest) {
          _interrupted();
        }
      }
    }
  }

  Future<void> _pauseClip() async {
    _cancelRange();
    if (_wantsPlay && mounted) await _toggle();
  }

  Future<void> _finishClip(int end) async {
    final current = _playRequest;
    if (_wantsPlay) await _toggle();
    if (mounted && current == _playRequest) await _seek(end.toDouble());
  }

  Future<void> _playClip(int start, int? end, {Annotation? repeat}) async {
    if (_previewFailed || _seeking || _loading || _player == null) return;
    if (repeat != null &&
        (start >= _player!.value.duration.inMilliseconds ||
            end == null ||
            end <= start)) {
      return;
    }
    _cancelRange();
    final request = _playRequest;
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
    _repeating = repeat;
    await _toggle();
  }

  Future<Map<String, dynamic>?> _editClip(
    Map<String, dynamic>? original,
  ) async {
    final player = _player;
    if (player == null || _seeking || _editing) return null;
    _cancelRange();
    final initial = player.value.position;
    await _save(force: true);
    if (!mounted || player != _player) return null;
    setState(() => _editing = true);
    try {
      return await editFragment(
        context,
        id: widget.videoId!,
        frameSource: widget.audio
            ? null
            : () async {
                if (widget.localFile != null) return widget.localFile!.path;
                final link =
                    await widget.requestLink?.call() ?? player.dataSource;
                return storageUri(
                  link,
                  videoId: widget.videoId,
                  format: widget.format,
                )?.toString();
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
    if (widget.readOnly) return;
    final rows = annotations(
      _prefs!,
      widget.videoId!,
    ).where((e) => e['tab'] == 2);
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

  Future<void> _seek(double ms, {bool save = true}) async {
    final player = _player;
    if (player == null || _seeking) return;
    setState(() => _seeking = true);
    _stall?.cancel();
    _position = Duration(milliseconds: ms.round());
    try {
      await player.seekTo(_position).timeout(_stallLimit);
      if (save && player == _player) await _save(force: true);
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
    widget.onFullscreen?.call(value);
    if (docked) _focus.requestFocus();
    _showControls();
    _systemBars(value);
  }

  void _systemBars(bool fullscreen) {
    if (docked) {
      _platform
          .invokeMethod<void>('fullscreen', fullscreen)
          .onError<MissingPluginException>((_, _) {});
    } else if (Platform.isAndroid) {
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
    widget.study?.removeListener(_studyChanged);
    playbackRoutes.unsubscribe(this);
    _focus.dispose();
    if (docked || (Platform.isAndroid && widget.videoId != null)) {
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
    final body = _body();
    if (!docked) return body;
    final player = _player;
    void skip(int seconds) {
      if (player == null) return;
      _cancelRange();
      _showControls();
      _seek(
        (player.value.position.inMilliseconds + seconds * 1000)
            .clamp(0, player.value.duration.inMilliseconds)
            .toDouble(),
      );
    }

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () {
          if (_fullscreen) {
            _setFullscreen(false);
          } else {
            widget.onClose!();
          }
        },
        if (player != null && !_loading && !_editing) ...{
          const SingleActivator(
            LogicalKeyboardKey.space,
            includeRepeats: false,
          ): _toggle,
          const SingleActivator(LogicalKeyboardKey.arrowLeft): () => skip(-10),
          const SingleActivator(LogicalKeyboardKey.arrowRight): () => skip(10),
          const SingleActivator(
            LogicalKeyboardKey.keyM,
            includeRepeats: false,
          ): () =>
              player.setVolume(player.value.volume == 0 ? 1 : 0),
          const SingleActivator(
            LogicalKeyboardKey.keyF,
            includeRepeats: false,
          ): () =>
              _setFullscreen(!_fullscreen),
        },
      },
      child: Focus(autofocus: true, focusNode: _focus, child: body),
    );
  }

  Widget _body() {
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
        (!widget.readOnly || widget.study?.isReader == true) &&
        (docked ||
            MediaQuery.orientationOf(context) == Orientation.portrait ||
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
                  child: BackButton(
                    color: Colors.white,
                    onPressed: widget.onClose,
                  ),
                ),
            ],
          ),
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: Text(_title),
        actions: [
          if (docked)
            IconButton(
              tooltip: 'Закрыть',
              onPressed: widget.onClose,
              icon: const Icon(LucideIcons.x),
            ),
        ],
      ),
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
                      Text('Восстанавливаем запись с ${_time(_position)}…'),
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
          _title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 13),
        ),
        actions: [
          IconButton(
            tooltip: 'Закрыть',
            onPressed: widget.onClose ?? () => Navigator.pop(context),
            icon: const Icon(LucideIcons.x, size: 20),
          ),
          const SizedBox(width: 16),
        ],
      ),
      bottomNavigationBar: docked
          ? null
          : ChatNav(
              onChats: () => leave(widget.onChats),
              onSettings: () => leave(widget.onSettings),
            ),
      body: SafeArea(
        child: Column(
          children: [
            Flexible(
              flex: docked ? 8 : 5,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(28),
                child: AspectRatio(
                  aspectRatio: 16 / 9,
                  child: _surface(player),
                ),
              ),
            ),
            if (_saveFailed)
              const Text('Не удалось сохранить позицию просмотра.')
            else if (widget.study?.positionConflict == true)
              const Text(
                'Позиция изменена на другом устройстве. Откройте запись заново.',
              )
            else if (widget.study?.isReader == true &&
                widget.study!.notesTooLarge)
              const Text(
                'Сократите заметки до 1 МиБ. Изменения пока не отправлены.',
              )
            else if (widget.study?.notesTooLarge == true)
              const Text(
                'Разметка сохранена только здесь. Сократите её до 1 МиБ для синхронизации.',
              )
            else if (widget.study?.isReader == true && widget.study!.pending)
              const Text('Изменения пока не отправлены. Оставьте чат открытым.')
            else if (widget.study?.pending == true)
              const Text('Сохранено на устройстве. Ожидается синхронизация.'),
            Expanded(
              flex: 6,
              child: RecordNotes(
                localPath: widget.localFile?.path,
                newSpeech: LocalSpeech.available ? LocalSpeech.new : null,
                learning: widget.learning,
                saveNotes: widget.study?.saveNotes,
                readerNotes: widget.study?.isReader == true
                    ? widget.study!.readerNotes
                    : null,
                id: widget.videoId!,
                title: _title,
                prefs: _prefs!,
                position: () => player.value.position,
                seek: (ms) {
                  _cancelRange();
                  _seek(ms);
                },
                editClip: _editClip,
                share: _share,
                onEdit: widget.editRecording == null ? null : _editRecording,
                playClip: _playClip,
                repeating: _repeating,
                onRepeat: (clip) {
                  if (clip == null) {
                    _stopRepeat();
                  } else {
                    _playClip(clip['ms'], clip['end'], repeat: clip);
                  }
                },
                duration: player.value.duration.inMilliseconds,
                onChanged: () => setState(_reloadTimeline),
                initialTab: _tab ?? (widget.startMs == null ? null : 3),
                transcriptSync: widget.study?.isReader == true
                    ? null
                    : widget.transcriptSync,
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

  Widget _repeatButton(Annotation clip) {
    final compact = _fullscreen && MediaQuery.sizeOf(context).width < 460;
    final times = '${clipTime(clip["ms"])}–${clipTime(clip["end"])}';
    return Tooltip(
      message: 'Выключить повтор',
      child: TextButton(
        onPressed: _stopRepeat,
        style: TextButton.styleFrom(
          backgroundColor: Colors.black54,
          foregroundColor: Colors.white,
          minimumSize: const Size(44, 40),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.repeat, size: 17, color: Color(0xffffbe5c)),
            if (!compact)
              Padding(
                padding: const EdgeInsets.only(left: 6),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 102),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(times, style: const TextStyle(fontSize: 12)),
                  ),
                ),
              ),
            const SizedBox(width: 5),
            const Icon(Icons.close, size: 15),
          ],
        ),
      ),
    );
  }

  Widget _surface(VideoPlayerController player) => ColoredBox(
    color: Colors.black,
    child: ValueListenableBuilder(
      valueListenable: player,
      child: widget.audio ? const AudioArtwork() : VideoPlayer(player),
      builder: (context, value, video) {
        final pos = _drag ?? value.position.inMilliseconds.toDouble();
        final end = value.duration.inMilliseconds.toDouble();
        final controls = !_editing && _controlsVisible;
        final segmented = _timeline?.isEmpty == false;
        final slider = SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 4,
            trackShape: segmented ? ChapterTrack(_timeline!) : null,
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 4),
          ),
          child: Slider(
            semanticFormatterCallback: (value) => [
              _time(Duration(milliseconds: value.round())),
              ?_timeline?.titleAt(value),
            ].join(' · '),
            thumbColor: const Color(0xffffbe5c),
            activeColor: Colors.white,
            inactiveColor: Colors.white38,
            padding: const EdgeInsets.symmetric(horizontal: 10),
            value: pos.clamp(0, end),
            max: end,
            onChanged: _seeking ? null : (ms) => setState(() => _drag = ms),
            onChangeEnd: (ms) {
              _cancelRange();
              _seek(ms);
              _showControls();
            },
          ),
        );
        Widget skip(int seconds) => IconButton.filled(
          tooltip: seconds < 0 ? 'Назад на 10 секунд' : 'Вперёд на 10 секунд',
          onPressed: _seeking
              ? null
              : () {
                  _cancelRange();
                  _seek((pos + seconds * 1000).clamp(0.0, end));
                },
          style: IconButton.styleFrom(
            backgroundColor: Colors.black45,
            foregroundColor: Colors.white,
          ),
          icon: Icon(seconds < 0 ? Icons.replay_10 : Icons.forward_10),
        );
        return Listener(
          onPointerHover: docked ? (_) => _showControls() : null,
          onPointerDown: (_) {
            if (docked) _focus.requestFocus();
            _hideControls?.cancel();
          },
          onPointerUp: (_) => _scheduleControlsHide(),
          onPointerCancel: (_) => _scheduleControlsHide(),
          child: Stack(
            fit: StackFit.expand,
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _editing ? null : _toggleControls,
                onDoubleTap: docked && !_editing
                    ? () => _setFullscreen(!_fullscreen)
                    : null,
                child: Center(
                  child: AspectRatio(
                    aspectRatio: widget.audio ? 16 / 9 : value.aspectRatio,
                    child: video,
                  ),
                ),
              ),
              if (_seeking || (_wantsPlay && value.isBuffering))
                const Center(
                  child: CircularProgressIndicator(color: Colors.white),
                )
              else if (controls && (!docked || _fullscreen || !_wantsPlay))
                Center(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (!docked || _fullscreen) skip(-10),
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
                      if (!docked || _fullscreen) skip(10),
                    ],
                  ),
                ),
              if (controls && _repeating != null)
                Positioned(left: 8, top: 8, child: _repeatButton(_repeating!)),
              if (controls && (!docked || _fullscreen))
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
                          if (_fullscreen && !widget.readOnly)
                            IconButton(
                              tooltip: 'Фрагменты',
                              onPressed: _listClips,
                              icon: const Icon(
                                LucideIcons.listVideo,
                                size: 17,
                                color: Colors.white,
                              ),
                            ),
                          if (_fullscreen &&
                              widget.videoId != null &&
                              !widget.readOnly)
                            IconButton(
                              tooltip: 'Поделиться записью',
                              onPressed: () => _share(null),
                              icon: const Icon(
                                LucideIcons.share2,
                                color: Colors.white,
                                size: 16,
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
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (segmented) SizedBox(height: 30, child: slider),
                        SizedBox(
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
                                  tooltip: _wantsPlay
                                      ? 'Пауза'
                                      : 'Воспроизвести',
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
                                  _time(Duration(milliseconds: pos.round())),
                                  style: const TextStyle(
                                    fontSize: 12,
                                    color: Colors.white,
                                  ),
                                ),
                                if (!segmented)
                                  Expanded(child: slider)
                                else if (_timeline!.clips.isEmpty)
                                  const Spacer()
                                else
                                  Expanded(
                                    child: TextButton(
                                      onPressed: _listClips,
                                      style: TextButton.styleFrom(
                                        foregroundColor: Colors.white,
                                      ),
                                      child: Text(
                                        _timeline!.titleAt(pos) ?? 'Фрагменты',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(fontSize: 12),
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
                                if (docked && !_fullscreen) _fullscreenButton(),
                              ],
                            ),
                          ),
                        ),
                      ],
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
