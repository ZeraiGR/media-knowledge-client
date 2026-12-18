import 'dart:async';
import 'dart:convert';

import 'package:file_selector/file_selector.dart';
import 'package:http/http.dart' as http;

import 's3_player.dart' show storageUri;

class LibraryError implements Exception {
  const LibraryError(this.message);
  final String message;
}

class VideoEntry {
  const VideoEntry(this.id, this.title, this.bytes);
  final String id;
  final String title;
  final int bytes;
}

class _VideoUpload extends http.BaseRequest {
  _VideoUpload(Uri uri, this.file, int size, this.progress)
    : super('PUT', uri) {
    contentLength = size;
    followRedirects = false;
    headers['Content-Type'] = 'video/mp4';
  }
  final XFile file;
  final void Function(double) progress;

  @override
  http.ByteStream finalize() {
    super.finalize();
    var sent = 0;
    var percent = -1;
    return http.ByteStream(
      file.openRead().map((chunk) {
        sent += chunk.length;
        final next = sent * 100 ~/ contentLength!;
        if (next != percent) {
          percent = next;
          progress(sent / contentLength!);
        }
        return chunk;
      }),
    );
  }
}

class LibraryApi {
  const LibraryApi(this.origin, this.client);

  final Uri origin;
  final http.Client client;

  Future<dynamic> _request(
    String verb,
    String path, [
    Map<String, Object>? data,
  ]) async {
    final req = http.Request(verb, origin.resolve('/api/v1/videos$path'))
      ..followRedirects = false
      ..headers['X-Media-Knowledge'] = '1';
    if (data != null) {
      req.bodyBytes = utf8.encode(jsonEncode(data));
      req.headers['Content-Type'] = 'application/json';
    }
    final res = await client.send(req).timeout(const Duration(seconds: 20));
    final body = await res.stream.toBytes().timeout(
      const Duration(seconds: 10),
    );
    if (res.statusCode == 403) {
      throw const LibraryError(
        'Проверьте, что в Tailscale выбран аккаунт владельца медиатеки.',
      );
    }
    if (res.statusCode == 204) return null;
    if (res.statusCode != 200) {
      throw const LibraryError(
        'Сервер не смог выполнить запрос. Повторите попытку.',
      );
    }
    return jsonDecode(utf8.decode(body));
  }

  Future<List<VideoEntry>> list() async {
    final rows = await _request('GET', '') as List;
    return [
      for (final row in rows)
        VideoEntry(
          row['id'] as String,
          row['title'] as String,
          row['bytes'] as int,
        ),
    ];
  }

  Future<String> playback(String id) async {
    final data = await _request('GET', '/$id/play');
    return data['url'] as String;
  }

  Future<void> complete(String id) async {
    await _request('POST', '/$id/complete');
  }

  Future<VideoEntry> upload(XFile file, void Function(double) progress) async {
    final size = await file.length();
    if (size < 1 ||
        size > 1 << 30 ||
        !file.name.toLowerCase().endsWith('.mp4')) {
      throw const LibraryError(
        'Выберите непустое видео MP4 размером до 1 ГиБ.',
      );
    }
    final name = file.name.substring(0, file.name.length - 4).trim();
    final title = name.isEmpty
        ? 'Видео'
        : String.fromCharCodes(name.runes.take(180));
    final data = await _request('POST', '', {'title': title, 'bytes': size});
    final id = data['id'] as String;
    final uri = storageUri(data['url'] as String, videoId: id);
    if (uri == null) {
      throw const LibraryError('Сервер вернул неверный адрес загрузки.');
    }
    final response = await client
        .send(_VideoUpload(uri, file, size, progress))
        .timeout(const Duration(minutes: 30));
    await response.stream.drain<void>().timeout(const Duration(seconds: 15));
    if (response.statusCode != 200) {
      throw const LibraryError(
        'Хранилище не приняло файл. Попробуйте загрузить его ещё раз.',
      );
    }
    return VideoEntry(id, title, size);
  }
}
