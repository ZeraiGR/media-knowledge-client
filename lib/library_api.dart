import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:http/http.dart' as http;

import 's3_player.dart' show storageUri;

class LibraryError implements Exception {
  const LibraryError(this.message);
  final String message;
}

class Chat {
  const Chat(this.id, this.title, this.folder);
  factory Chat.fromJson(Map<String, dynamic> row) =>
      Chat(row['id'], row['title'], row['folder']);
  final String id, title, folder;
}

class VideoEntry {
  const VideoEntry(
    this.id,
    this.title,
    this.bytes, {
    this.chatId = 'library',
    this.description = '',
  });
  factory VideoEntry.fromJson(Map<String, dynamic> row) => VideoEntry(
    row['id'],
    row['title'],
    row['bytes'],
    chatId: row['chatId'] ?? 'library',
    description: row['description'] ?? '',
  );
  final String id;
  final String title;
  final int bytes;
  final String chatId, description;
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
    final req = http.Request(verb, origin.resolve('/api/v1/$path'))
      ..followRedirects = false
      ..headers['X-Media-Knowledge'] = '1';
    if (data != null) {
      req.bodyBytes = utf8.encode(jsonEncode(data));
      if (req.bodyBytes.length > 2048) {
        throw const LibraryError('Сократите название или описание.');
      }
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
    if ((res.statusCode == 404 || res.statusCode == 405) &&
        verb == 'POST' &&
        RegExp(r'^videos/[a-f0-9]{32}$').hasMatch(path)) {
      throw const LibraryError(
        'Запись недоступна или сервер ещё не поддерживает редактирование.',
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

  Future<List<Chat>> chats() async {
    final rows = await _request('GET', 'chats') as List;
    return [for (final row in rows) Chat.fromJson(row)];
  }

  Future<Chat> saveChat(String title, String folder, {String? id}) async =>
      Chat.fromJson(
        await _request('POST', id == null ? 'chats' : 'chats/$id', {
          'title': title,
          'folder': folder,
        }),
      );

  Future<void> removeChat(String id) async {
    await _request('POST', 'chats/$id/remove');
  }

  Future<List<VideoEntry>> list() async {
    final rows = await _request('GET', 'videos') as List;
    return [for (final row in rows) VideoEntry.fromJson(row)];
  }

  Future<VideoEntry> editVideo(
    String id,
    String title,
    String description,
  ) async {
    final result = VideoEntry.fromJson(
      await _request('POST', 'videos/$id', {
        'title': title,
        'description': description,
      }),
    );
    if (result.id != id) {
      throw const LibraryError('Не удалось подтвердить изменение записи.');
    }
    return result;
  }

  Future<String> playback(String id) async {
    final data = await _request('GET', 'videos/$id/play');
    return data['url'] as String;
  }

  Future<void> complete(String id) async {
    await _request('POST', 'videos/$id/complete');
  }

  Future<VideoEntry> upload(
    XFile file,
    void Function(double) progress, {
    String? chatId,
    String? nameOverride,
    String description = '',
  }) async {
    var sendingFile = false;
    try {
      final size = await file.length();
      if (size < 1 ||
          size > 1 << 30 ||
          !file.name.toLowerCase().endsWith('.mp4')) {
        throw const LibraryError(
          'Выберите непустое видео MP4 размером до 1 ГиБ.',
        );
      }
      final name = file.name.substring(0, file.name.length - 4).trim();
      final title =
          nameOverride ??
          (name.isEmpty ? 'Видео' : String.fromCharCodes(name.runes.take(180)));
      final data = await _request('POST', 'videos', {
        'title': title,
        'bytes': size,
        'chatId': ?chatId,
        if (description.isNotEmpty) 'description': description,
      });
      final id = data['id'] as String;
      final uri = storageUri(data['url'] as String, videoId: id);
      if (uri == null) {
        throw const LibraryError('Сервер вернул неверный адрес загрузки.');
      }
      sendingFile = true;
      final response = await client
          .send(_VideoUpload(uri, file, size, progress))
          .timeout(const Duration(minutes: 30));
      await response.stream.drain<void>().timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) {
        throw const LibraryError(
          'Хранилище не приняло файл. Попробуйте загрузить его ещё раз.',
        );
      }
      return VideoEntry(
        id,
        title,
        size,
        chatId: chatId ?? 'library',
        description: description,
      );
    } on FileSystemException {
      throw const LibraryError(
        'Файл недоступен. Выберите видео ещё раз через «Заменить файл».',
      );
    } catch (e) {
      if (e is! http.ClientException &&
          e is! IOException &&
          e is! TimeoutException) {
        rethrow;
      }
      throw LibraryError(
        sendingFile
            ? 'Не удалось передать видео в хранилище. Проверьте интернет и повторите попытку.'
            : 'Нет связи с медиатекой. Проверьте Tailscale и нажмите «Сохранить» ещё раз.',
      );
    }
  }
}
