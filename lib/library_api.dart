import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show min;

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
  (String, String, String) get fields => (id, title, folder);
}

const mediaTypes = {
  'mp4': 'video/mp4',
  'mp3': 'audio/mpeg',
  'm4a': 'audio/mp4',
  'wav': 'audio/wav',
};
String? mediaFormat(String name) {
  final dot = name.lastIndexOf('.');
  if (dot < 0) return null;
  final format = name.substring(dot + 1).toLowerCase();
  return mediaTypes.containsKey(format) ? format : null;
}

const fileHint = 'MP4, MP3, M4A или WAV';

class VideoEntry {
  const VideoEntry(
    this.id,
    this.title,
    this.bytes, {
    this.chatId = 'library',
    this.description = '',
    this.format = 'mp4',
    this.transcriptVersion = 0,
  });
  factory VideoEntry.fromJson(Map<String, dynamic> row) => VideoEntry(
    row['id'],
    row['title'],
    row['bytes'],
    chatId: row['chatId'] ?? 'library',
    description: row['description'] ?? '',
    format: row['format'] ?? 'mp4',
    transcriptVersion: row['transcriptVersion'] ?? 0,
  );
  final String id;
  final String title;
  final int bytes;
  final int transcriptVersion;
  final String chatId, description, format;
  bool get isAudio => mediaTypes[format]?.startsWith('audio/') == true;
  bool get isPost => format == 'post';
  (String, String, int, String, String, String) get fields =>
      (id, title, bytes, chatId, description, format);
}

class UploadedRecording extends VideoEntry {
  const UploadedRecording(
    super.id,
    super.title,
    super.bytes, {
    required super.chatId,
    required super.description,
    required super.format,
    required this.etags,
  });
  final List<String> etags;
}

class _VideoUpload extends http.BaseRequest {
  _VideoUpload(
    Uri uri,
    this.file,
    int size,
    String contentType,
    this.progress, {
    this.offset = 0,
  }) : super('PUT', uri) {
    contentLength = size;
    followRedirects = false;
    headers['Content-Type'] = contentType;
  }
  final XFile file;
  final int offset;
  final void Function(double) progress;

  @override
  http.ByteStream finalize() {
    super.finalize();
    var sent = 0;
    var percent = -1;
    return http.ByteStream(
      file.openRead(offset, offset + contentLength!).map((chunk) {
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
  LibraryApi(this.origin, this.client);

  String? accountId;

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
    if (accountId case final String id) {
      req.headers['X-Media-Knowledge-Account'] = id;
    }
    if (data != null) {
      req.bodyBytes = utf8.encode(jsonEncode(data));
      if (path.startsWith('posts')) {
        if (req.bodyBytes.length > 65536) {
          throw const LibraryError(
            'Сократите текст поста. Размер запроса превышает 64 КиБ.',
          );
        }
      } else if (path == 'workspace' || path == 'plan') {
        if (req.bodyBytes.length > 1 << 20) {
          throw const LibraryError('Слишком много настроек для синхронизации.');
        }
      } else if (path.endsWith('/transcript')) {
        if (req.bodyBytes.length > 1 << 20) {
          throw const LibraryError('Размер транскрипции превышает 1 МиБ.');
        }
      } else if (path.endsWith('/annotations')) {
        if (req.bodyBytes.length > 1 << 20) {
          throw const LibraryError('Размер разметки превышает 1 МиБ.');
        }
      } else if (path.endsWith('/complete')) {
        if (req.bodyBytes.length > 1 << 20) {
          throw const LibraryError('Список частей файла слишком большой.');
        }
      } else if (path.endsWith('/clear')) {
        if (req.bodyBytes.length > 1 << 20) {
          throw const LibraryError(
            'Слишком много материалов для одной очистки.',
          );
        }
      } else if (req.bodyBytes.length > 2048) {
        throw const LibraryError('Сократите название или описание.');
      }
      req.headers['Content-Type'] = 'application/json';
    }
    final res = await client.send(req).timeout(const Duration(seconds: 20));
    final body = await res.stream.toBytes().timeout(
      const Duration(seconds: 10),
    );
    if (path.startsWith('reader/') &&
        (res.statusCode == 403 || res.statusCode == 404)) {
      throw const LibraryError(
        'Доступ закрыт. Проверьте аккаунт Tailscale или запросите новое приглашение.',
      );
    }
    if (path == 'invitations' && res.statusCode == 409) {
      throw const LibraryError(
        'Проверьте чат и список участников. Возможно, приглашение уже есть.',
      );
    }
    if (path == 'invitations' && res.statusCode == 400) {
      throw const LibraryError('Укажите логин другого пользователя Tailscale.');
    }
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
    if (res.statusCode == 409 &&
        (path == 'plan' ||
            path.endsWith('/position') ||
            path.endsWith('/transcript') ||
            path.endsWith('/annotations'))) {
      return {
        ...jsonDecode(utf8.decode(body)) as Map<String, dynamic>,
        'conflict': true,
      };
    }
    if (res.statusCode == 409 && path == 'chats/move-folder') {
      throw const LibraryError(
        'Список чатов изменился. Проверьте папку и повторите попытку.',
      );
    }
    if (res.statusCode == 409 && path.endsWith('/clear')) {
      throw const LibraryError(
        'Содержимое чата изменилось. Проверьте список ещё раз.',
      );
    }
    if ((res.statusCode == 404 || res.statusCode == 405) &&
        (path.endsWith('/clear') || path.endsWith('/remove'))) {
      throw const LibraryError(
        'Материал или чат недоступен. Проверьте список и версию сервера.',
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

  Future<void> moveFolder(String from, String to, int count) async {
    await _request('POST', 'chats/move-folder', {
      'from': from,
      'to': to,
      'count': count,
    });
  }

  Future<void> removeChat(String id) async {
    await _request('POST', 'chats/$id/remove');
  }

  Future<void> removeMaterial(VideoEntry item) async {
    final kind = item.isPost ? 'posts' : 'videos';
    await _request(
      'POST',
      'chats/${item.chatId}/materials/$kind/${item.id}/remove',
    );
  }

  Future<void> clearChat(String id, List<VideoEntry> items) async {
    await _request('POST', 'chats/$id/clear', {
      'posts': [
        for (final item in items)
          if (item.isPost) item.id,
      ],
      'videos': [
        for (final item in items)
          if (!item.isPost) item.id,
      ],
    });
  }

  Future<List<VideoEntry>> list() async {
    final rows = await _request('GET', 'videos?materials=1') as List;
    return [for (final row in rows) VideoEntry.fromJson(row)];
  }

  VideoEntry _post(Map<String, dynamic> data) => VideoEntry(
    data['id'],
    data['title'],
    0,
    chatId: data['chatId'],
    description: data['body'],
    format: 'post',
  );
  Future<VideoEntry> post(String id) async =>
      _post(await _request('GET', 'posts/$id'));
  Future<VideoEntry> savePost(
    String chatId,
    String title,
    String body, {
    String? id,
  }) async => _post(
    await _request('POST', id == null ? 'posts' : 'posts/$id', {
      if (id == null) 'chatId': chatId,
      'title': title,
      'body': body,
    }),
  );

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

  Future<Map<String, dynamic>> plan({
    int? since,
    Map<String, Object>? data,
  }) async => await _request(
    data == null ? 'GET' : 'POST',
    since == null ? 'plan' : 'plan?since=$since',
    data,
  ).timeout(const Duration(seconds: 6));

  Future<Map<String, dynamic>> workspace({
    int? since,
    String? slot,
    Map<String, Object>? data,
  }) async => await _request(
    data == null ? 'GET' : 'POST',
    slot != null
        ? 'workspace/$slot'
        : since == null
        ? 'workspace'
        : 'workspace?since=$since',
    data,
  ).timeout(const Duration(seconds: 4));

  Future<Map<String, dynamic>> study(
    String id,
    String field, [
    Map<String, Object>? data,
    String? grantId,
  ]) async => await _request(
    data == null ? 'GET' : 'POST',
    grantId == null
        ? 'videos/$id/$field'
        : 'reader/grants/$grantId/videos/$id/$field',
    data,
  ).timeout(const Duration(seconds: 4));

  Future<List<Map>> invitations() async =>
      (await _request('GET', 'invitations') as List).cast<Map>();

  Future<String> invite(String chat, String login) async {
    final result = await _request('POST', 'invitations', {
      'chatId': chat,
      'login': login,
    });
    return Uri(
      scheme: 'mediaknowledge',
      host: 'invite',
      queryParameters: {'server': origin.origin},
      fragment: result['token'] as String,
    ).toString();
  }

  Future<void> revoke(String id) async {
    await _request('POST', 'invitations/$id/revoke');
  }

  Future<Map> redeem(String token, {required bool accept}) async =>
      await _request('POST', accept ? 'reader/accept' : 'reader/preview', {
            'token': token,
          })
          as Map;

  Future<List<Map>> sharedChats() async =>
      (await _request('GET', 'reader/chats') as List).cast<Map>();

  Future<Map> sharedChat(String id) async =>
      await _request('GET', 'reader/chats/$id') as Map;

  Future<String> sharedLink(String chat, String id) async =>
      (await _request('GET', 'reader/chats/$chat/videos/$id/play'))['url']
          as String;

  Future<String> playback(String id) async {
    final data = await _request('GET', 'videos/$id/play');
    return data['url'] as String;
  }

  Future<void> complete(String id, {List<String> etags = const []}) async {
    await _request(
      'POST',
      'videos/$id/complete',
      etags.isEmpty ? null : {'etags': etags},
    );
  }

  Future<void> abort(String id) async {
    try {
      await _request('POST', 'videos/$id/abort');
    } catch (_) {
      // A disconnected device cannot clean up the upload. Preserve the original error.
    }
  }

  Future<List<String>> _sendParts(
    XFile file,
    String id,
    String format,
    int size,
    int chunk,
    void Function(double) progress,
  ) async {
    final tags = <String>[];
    var highWater = 0.0;
    try {
      if (chunk < 5 << 20 ||
          chunk > 5 << 30 ||
          (size + chunk - 1) ~/ chunk > 10000) {
        throw const LibraryError('Сервер вернул неверный размер части.');
      }
      for (var start = 0; start < size; start += chunk) {
        final number = tags.length + 1;
        final length = min(chunk, size - start);
        for (var attempt = 0; ; attempt++) {
          try {
            final part = await _request('POST', 'videos/$id/parts/$number');
            final uri = storageUri(
              part['url'] as String,
              videoId: id,
              format: format,
            );
            if (uri == null ||
                uri.queryParameters['partNumber'] != '$number' ||
                (uri.queryParameters['uploadId'] ?? '').isEmpty) {
              throw const LibraryError(
                'Сервер вернул неверный адрес части файла.',
              );
            }
            final response = await client
                .send(
                  _VideoUpload(uri, file, length, mediaTypes[format]!, (
                    fraction,
                  ) {
                    final value = (start + length * fraction) / size;
                    if (value > highWater) {
                      highWater = value;
                      progress(value);
                    }
                  }, offset: start),
                )
                .timeout(const Duration(minutes: 30));
            await response.stream.drain<void>().timeout(
              const Duration(seconds: 15),
            );
            final tag = response.headers.entries
                .where((e) => e.key.toLowerCase() == 'etag')
                .firstOrNull
                ?.value;
            if (response.statusCode != 200 || tag == null || tag.isEmpty) {
              throw http.ClientException('Part rejected');
            }
            tags.add(tag);
            break;
          } catch (e) {
            if (attempt >= 2 ||
                e is FileSystemException ||
                !(e is http.ClientException ||
                    e is TimeoutException ||
                    e is IOException)) {
              rethrow;
            }
            await Future<void>.delayed(
              Duration(milliseconds: 500 * (attempt + 1)),
            );
          }
        }
      }
      return tags;
    } catch (_) {
      await abort(id);
      rethrow;
    }
  }

  Future<UploadedRecording> upload(
    XFile file,
    void Function(double) progress, {
    String? chatId,
    String? nameOverride,
    String description = '',
  }) async {
    var sendingFile = false;
    try {
      final size = await file.length();
      final format = mediaFormat(file.name);
      if (size < 1 || format == null) {
        throw const LibraryError('Выберите непустой файл. $fileHint.');
      }
      final name = file.name.substring(0, file.name.length - 4).trim();
      final title =
          nameOverride ??
          (name.isEmpty
              ? 'Запись'
              : String.fromCharCodes(name.runes.take(180)));
      final data = await _request('POST', 'videos', {
        'title': title,
        'bytes': size,
        if (format != 'mp4') 'format': format,
        'chatId': ?chatId,
        if (description.isNotEmpty) 'description': description,
      });
      final id = data['id'] as String;
      if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(id)) {
        throw const LibraryError(
          'Сервер вернул неверный идентификатор записи.',
        );
      }
      final List<String> etags;
      sendingFile = true;
      if (data['partSize'] case final int chunk) {
        etags = await _sendParts(file, id, format, size, chunk, progress);
      } else {
        etags = const [];
        final uri = storageUri(
          data['url'] as String,
          videoId: id,
          format: format,
        );
        if (uri == null) {
          throw const LibraryError('Сервер вернул неверный адрес загрузки.');
        }
        final response = await client
            .send(_VideoUpload(uri, file, size, mediaTypes[format]!, progress))
            .timeout(const Duration(minutes: 30));
        await response.stream.drain<void>().timeout(
          const Duration(seconds: 15),
        );
        if (response.statusCode != 200) {
          throw const LibraryError(
            'Хранилище не приняло файл. Попробуйте загрузить его ещё раз.',
          );
        }
      }
      return UploadedRecording(
        id,
        title,
        size,
        etags: etags,
        chatId: chatId ?? 'library',
        description: description,
        format: format,
      );
    } on FileSystemException {
      throw const LibraryError(
        'Файл недоступен. Выберите файл ещё раз через «Заменить файл».',
      );
    } catch (e) {
      if (e is! http.ClientException &&
          e is! IOException &&
          e is! TimeoutException) {
        rethrow;
      }
      throw LibraryError(
        sendingFile
            ? 'Не удалось передать файл в хранилище. Проверьте интернет и повторите попытку.'
            : 'Нет связи с медиатекой. Проверьте Tailscale и нажмите «Сохранить» ещё раз.',
      );
    }
  }
}
