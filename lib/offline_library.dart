import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'library_api.dart';
import 's3_player.dart' show storageUri;

class OfflineCopy {
  OfflineCopy(this.entry, this.file);
  VideoEntry entry;
  final File file;
  File get part => File('${file.path}.part');
  File get metadata => File('${file.path}.json');
  int received = 0;
  bool complete = false;
  String? error;
  Completer<void>? _abort;
  bool get busy => _abort != null;
  void pause() {
    if (_abort?.isCompleted == false) _abort!.complete();
  }
}

class OfflineLibrary extends ChangeNotifier {
  OfflineLibrary(
    this.api, {
    Future<Directory> Function()? directory,
    this.retryDelays = const [
      Duration(seconds: 2),
      Duration(seconds: 5),
      Duration(seconds: 15),
      Duration(seconds: 30),
    ],
  }) : _directory = directory ?? getApplicationSupportDirectory;

  final LibraryApi api;
  final Future<Directory> Function() _directory;
  final copies = <String, OfflineCopy>{};
  bool _closed = false;
  String? error;
  late final Future<void> ready = _restore();
  late Directory _root;

  void _changed() {
    if (!_closed) notifyListeners();
  }

  OfflineCopy? _copy(VideoEntry entry) {
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(entry.id) ||
        (!entry.isPost &&
            (!mediaTypes.containsKey(entry.format) || entry.bytes <= 0))) {
      return null;
    }
    return OfflineCopy(
      entry,
      File('${_root.path}/${entry.id}.${entry.format}'),
    );
  }

  Future<void> _restore() async {
    try {
      final scope = base64Url.encode(utf8.encode(api.origin.origin));
      _root = Directory('${(await _directory()).path}/downloads/$scope');
      if (!await _root.exists()) return;
      await for (final file in _root.list(followLinks: false)) {
        if (_closed) return;
        if (file is! File || !file.path.endsWith('.json')) continue;
        try {
          final entry = VideoEntry.fromJson(
            jsonDecode(await file.readAsString()),
          );
          final copy = _copy(entry);
          if (copy == null || copy.metadata.path != file.path) continue;
          if (await copy.file.exists() &&
              await copy.file.length() == entry.bytes) {
            copy.complete = true;
            copy.received = entry.bytes;
          } else if (await copy.part.exists()) {
            copy.received = await copy.part.length();
          }
          copies[entry.id] = copy;
        } on Object {
          // An unreadable sidecar must not hide other downloads.
          continue;
        }
      }
      _changed();
    } on Object {
      error = 'Не удалось открыть хранилище устройства.';
      _changed();
    }
  }

  File? local(String id) {
    final copy = copies[id];
    return copy != null && copy.complete ? copy.file : null;
  }

  static const channel = MethodChannel('media_knowledge/downloads');
  final List<Duration> retryDelays;
  bool foregroundOnly = false;
  int _workers = 0;

  Future<void> _background(bool start) async {
    if (!Platform.isAndroid) return;
    if (start ? ++_workers != 1 : --_workers != 0) return;
    try {
      await channel.invokeMethod<void>(start ? 'start' : 'stop');
      foregroundOnly = false;
    } on Object {
      foregroundOnly = start;
    }
    _changed();
  }

  String? activeGroup;
  String? _current;
  bool _paused = false;
  final shortages = <String, int>{};

  ({List<VideoEntry> missing, int total, int remaining}) plan(
    Iterable<VideoEntry> clips,
  ) {
    final entries = {for (final entry in clips) entry.id: entry};
    var total = 0, remaining = 0;
    final missing = <VideoEntry>[];
    for (final item in entries.values) {
      total += item.bytes;
      final copy = copies[item.id];
      if (copy?.complete == true && copy!.entry.bytes == item.bytes) continue;
      missing.add(item);
      final received = copy?.received ?? 0;
      remaining += item.bytes - (received < item.bytes ? received : 0);
    }
    return (missing: missing, total: total, remaining: remaining);
  }

  Future<int?> _available() async {
    try {
      final value = await channel.invokeMethod<int>('free', _root.path);
      return value != null && value >= 0 ? value : null;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  Future<int> _offset(OfflineCopy copy) async {
    final part = copy.part;
    final length = await part.exists() ? await part.length() : 0;
    return length < copy.entry.bytes ? length : 0;
  }

  Future<({int remaining, int? free})> spaceFor(VideoEntry entry) async {
    await ready;
    await _root.create(recursive: true);
    final copy = copies[entry.id] ?? _copy(entry);
    final remaining = copy == null
        ? entry.bytes
        : copy.complete
        ? 0
        : copy.entry.bytes - await _offset(copy);
    return (remaining: remaining, free: await _available());
  }

  void pauseGroup() {
    _paused = true;
    copies[_current]?.pause();
  }

  Future<void> downloadGroup(
    String group,
    Iterable<VideoEntry> clips, {
    Future<int?> Function()? free,
  }) async {
    await ready;
    if (_closed || activeGroup != null || error != null) return;
    final batch = plan(clips);
    activeGroup = group;
    shortages.remove(group);
    _paused = false;
    _changed();
    try {
      await _background(true);
      await _root.create(recursive: true);
      final available = await (free ?? _available)();
      if (available != null && available < batch.remaining) {
        shortages[group] = batch.remaining - available;
        return;
      }
      for (final entry in batch.missing) {
        if (_closed || _paused) break;
        if (copies[entry.id]?.busy == true) break;
        _current = entry.id;
        await download(entry);
        if (local(entry.id) == null) break;
      }
    } on FileSystemException {
      error = 'Не удалось открыть хранилище устройства.';
    } finally {
      await _background(false);
      activeGroup = null;
      _current = null;
      _changed();
    }
  }

  Future<void> download(VideoEntry item) async {
    await ready;
    if (_closed || error != null) return;
    final copy = copies[item.id] ?? _copy(item);
    if (copy == null || copy.busy || copy.complete) return;
    copies[item.id] = copy;
    final cancel = copy._abort = Completer<void>();
    copy.error = null;
    _changed();
    var started = false;
    try {
      if (!copy.entry.isPost) {
        final space = await spaceFor(copy.entry);
        if (cancel.isCompleted || _closed) return;
        if (space.free != null && space.free! < space.remaining) {
          copy.error =
              'Недостаточно места. Освободите память устройства и повторите скачивание.';
          return;
        }
      }
      started = true;
      await _background(true);
      await _root.create(recursive: true);
      final entry = copy.entry;
      final post = entry.isPost ? await api.post(entry.id) : null;
      final bytes = post == null ? null : utf8.encode(post.description);
      final expected = bytes?.length ?? entry.bytes;
      if (cancel.isCompleted) return;
      if (!await copy.metadata.exists() || entry.isPost) {
        final temp = File('${copy.metadata.path}.tmp');
        await temp.writeAsString(
          jsonEncode({
            'id': entry.id,
            'chatId': entry.chatId,
            'title': post?.title ?? entry.title,
            'description': entry.isPost ? '' : entry.description,
            'bytes': expected,
            'format': entry.format,
          }),
          flush: true,
        );
        await temp.rename(copy.metadata.path);
      }
      if (bytes != null) {
        await copy.part.writeAsBytes(bytes, flush: true);
      } else {
        for (var attempt = 0; !cancel.isCompleted; attempt++) {
          try {
            await _transfer(copy, cancel);
            break;
          } on Object catch (e) {
            if (attempt >= retryDelays.length ||
                !(e is SocketException ||
                    e is TimeoutException ||
                    e is http.ClientException ||
                    e is HttpException)) {
              rethrow;
            }
            if (cancel.isCompleted) return;
            copy.error = 'Нет связи. Повторяем скачивание…';
            _changed();
            await Future.any([
              cancel.future,
              Future<void>.delayed(retryDelays[attempt]),
            ]);
            copy.error = null;
          }
        }
      }
      if (cancel.isCompleted) return;
      if (await copy.part.length() != expected) throw const FormatException();
      await copy.part.rename(copy.file.path);
      if (post != null) {
        copy.entry = VideoEntry(
          entry.id,
          post.title,
          expected,
          chatId: entry.chatId,
          format: 'post',
        );
      }
      copy.received = expected;
      copy.complete = true;
    } on Object {
      if (!cancel.isCompleted) {
        copy.error =
            'Загрузка прервалась. Проверьте подключение и свободное место.';
      }
    } finally {
      if (!cancel.isCompleted) cancel.complete();
      if (started) await _background(false);
      copy._abort = null;
      _changed();
    }
  }

  Future<void> _transfer(OfflineCopy copy, Completer<void> cancel) async {
    final entry = copy.entry;
    final url = storageUri(
      await api.playback(entry.id),
      videoId: entry.id,
      format: entry.format,
    );
    if (url == null) throw const FormatException();
    if (cancel.isCompleted) return;
    final part = copy.part;
    var start = await _offset(copy);
    final request = http.AbortableRequest(
      'GET',
      url,
      abortTrigger: cancel.future,
    )..followRedirects = false;
    if (start > 0) request.headers['Range'] = 'bytes=$start-';
    final response = await api.client
        .send(request)
        .timeout(const Duration(seconds: 25));
    if (response.statusCode == 200) start = 0;
    final range = 'bytes $start-${entry.bytes - 1}/${entry.bytes}';
    if (!(response.statusCode == 200 ||
            (response.statusCode == 206 &&
                response.headers['content-range'] == range)) ||
        (response.contentLength != null &&
            response.contentLength != entry.bytes - start)) {
      await response.stream.listen(null).cancel();
      throw const FormatException();
    }
    final sink = await part.open(
      mode: start > 0 ? FileMode.append : FileMode.write,
    );
    copy.received = start;
    final timer = Stopwatch()..start();
    try {
      await for (final chunk in response.stream.timeout(
        const Duration(seconds: 30),
      )) {
        if (cancel.isCompleted) return;
        if (copy.received + chunk.length > entry.bytes) {
          throw const FormatException();
        }
        await sink.writeFrom(chunk);
        copy.received += chunk.length;
        if (timer.elapsedMilliseconds >= 150) {
          _changed();
          timer.reset();
        }
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
  }

  Future<void> remove(OfflineCopy copy) async {
    if (copy.busy) return;
    try {
      for (final file in [copy.file, copy.part, copy.metadata]) {
        if (await file.exists()) await file.delete();
      }
      copies.remove(copy.entry.id);
    } on FileSystemException {
      copy.error = 'Закройте запись и повторите удаление.';
    }
    _changed();
  }

  @override
  void dispose() {
    _closed = true;
    for (final copy in copies.values) {
      copy.pause();
    }
    super.dispose();
  }
}
