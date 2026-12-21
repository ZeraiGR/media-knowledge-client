import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:media_knowledge/library_api.dart';
import 'package:media_knowledge/offline_library.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const id = 'aa0000000000000000000000000000bb';
  const video = VideoEntry(id, 'Занятие', 6);
  late Directory dir;
  late List<http.Request> requests;
  late http.Response Function(http.Request) storage;
  late String url;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('mk-offline-');
    requests = [];
    url =
        'https://storage.yandexcloud.net/example/videos/$id.mp4?X-Amz-Signature=${'b' * 64}';
    storage = (_) => http.Response.bytes([1, 2, 3, 4, 5, 6], 200);
  });
  tearDown(() async {
    await dir.delete(recursive: true);
  });
  Future<OfflineLibrary> device([String host = 'example.org']) async {
    final api = LibraryApi(
      Uri.https(host),
      MockClient((request) async {
        requests.add(request);
        if (request.url.host != host) return storage(request);
        if (request.url.path.endsWith('/play')) {
          return http.Response(jsonEncode({'url': url}), 200);
        }
        if (request.url.path.endsWith('/posts/$id')) {
          return http.Response.bytes(
            utf8.encode(
              jsonEncode({
                'id': id,
                'chatId': 'chat',
                'title': 'Занятие',
                'body': 'Весь **текст**',
              }),
            ),
            200,
          );
        }
        throw StateError('Unexpected API request');
      }),
    );
    final model = OfflineLibrary(api, directory: () async => dir);
    await model.ready;
    addTearDown(model.dispose);
    return model;
  }

  void reportSpace(int? bytes) {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(OfflineLibrary.channel, (call) async {
      expect(call.method, 'free');
      return bytes;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(OfflineLibrary.channel, null),
    );
  }

  test(
    'Check capacity at confirmation before a playback request or file write',
    () async {
      final store = await device();
      reportSpace(10);
      expect(await store.spaceFor(video), (remaining: 6, free: 10));
      expect(store.copies, isEmpty);
      reportSpace(5);
      await store.download(video);
      final copy = store.copies[id]!;
      expect(copy.error, contains('Недостаточно места'));
      expect(copy.busy, isFalse);
      expect(requests, isEmpty);
      expect(await copy.metadata.exists(), isFalse);
      expect(await copy.part.exists(), isFalse);
      reportSpace(6);
      await store.download(video);
      expect(store.local(id), isNotNull);
    },
  );

  test(
    'Partial file length determines shortage and Range, even after a disk change',
    () async {
      final store = await device();
      reportSpace(0);
      await store.download(video);
      final copy = store.copies[id]!;
      await copy.part.writeAsBytes([1, 2, 3]);
      reportSpace(2);
      expect(await store.spaceFor(video), (remaining: 3, free: 2));
      await store.download(video);
      expect(requests, isEmpty);
      expect(await copy.part.readAsBytes(), [1, 2, 3]);
      reportSpace(3);
      storage = (_) => http.Response.bytes(
        [4, 5, 6],
        206,
        headers: {'content-range': 'bytes 3-5/6'},
      );
      await store.download(video);
      expect(requests.last.headers['Range'], 'bytes=3-');
      expect(await store.local(id)!.readAsBytes(), [1, 2, 3, 4, 5, 6]);
    },
  );

  test('A capacity API failure allows an explicit download', () async {
    final store = await device();
    reportSpace(-1);
    expect((await store.spaceFor(video)).free, isNull);
    reportSpace(null);
    expect((await store.spaceFor(video)).free, isNull);
    await store.download(video);
    expect(store.local(id), isNotNull);
  });

  test('Network retry refreshes the link and uses one copy', () async {
    final device1 = await device();
    final store = OfflineLibrary(
      device1.api,
      directory: () async => dir,
      retryDelays: const [Duration.zero],
    );
    addTearDown(store.dispose);
    var attempts = 0;
    storage = (_) {
      if (attempts++ == 0) throw const SocketException('offline');
      return http.Response.bytes([1, 2, 3, 4, 5, 6], 200);
    };
    await store.download(video);
    expect(store.copies.length, 1);
    expect(await store.local(id)!.length(), 6);
    expect(requests.length, 4);
  });

  test('Five clips reuse two originals after offline restart', () async {
    const second = VideoEntry('aa0000000000000000000000000000cc', 'Вторая', 6);
    const clips = [video, second, video, second, video];
    final store = await device();
    await store.download(video);
    requests.clear();
    expect(store.plan(clips).remaining, 6);
    await store.downloadGroup('a', clips, free: () async => 4);
    expect(store.shortages['a'], 2);
    expect(requests, isEmpty);
    url = url.replaceAll(id, second.id);
    await store.downloadGroup('a', clips, free: () async => 6);
    expect(requests.length, 2);
    requests.clear();
    final restored = await device();
    expect(restored.plan(clips).missing, isEmpty);
    for (final clip in clips) {
      expect(await restored.local(clip.id)!.length(), 6);
    }
    expect(requests, isEmpty);
    await restored.local(id)!.delete();
    expect((await device()).plan(clips).remaining, 6);
  });

  test('Restart resumes beyond 1 GiB without rewriting the prefix', () async {
    const offset = (1 << 30) + 37;
    const entry = VideoEntry(id, 'Большое занятие', offset + 3);
    final first = await device();
    storage = (_) => http.Response('', 503);
    await first.download(entry);
    // Seek over the prefix instead of generating a gigabyte of test data.
    final part = await first.copies[id]!.part.open(mode: FileMode.write);
    try {
      await part.setPosition(offset - 1);
      await part.writeByte(9);
    } finally {
      await part.close();
    }

    final restored = await device();
    expect(restored.local(id), isNull);
    expect(restored.copies[id]!.received, offset);
    reportSpace(3);
    expect(await restored.spaceFor(entry), (remaining: 3, free: 3));
    storage = (_) => http.Response.bytes(
      [1, 2, 3],
      206,
      headers: {'content-range': 'bytes $offset-${offset + 2}/${entry.bytes}'},
    );
    await restored.download(entry);
    expect(requests.last.headers['Range'], 'bytes=$offset-');
    final file = restored.local(id)!;
    expect(await file.length(), entry.bytes);
    expect(await file.openRead(offset - 1).expand((chunk) => chunk).toList(), [
      9,
      1,
      2,
      3,
    ]);
    expect(await restored.copies[id]!.part.exists(), isFalse);
  });

  test(
    'Pause after a streamed chunk survives restart and resumes at exact byte',
    () async {
      late OfflineLibrary first;
      Stream<List<int>> stream() async* {
        yield [1, 2, 3];
        first.copies[id]!.pause();
        yield [4, 5, 6];
      }

      final client = MockClient.streaming((request, body) async {
        if (request.url.path.endsWith('/play')) {
          return http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode({'url': url}))),
            200,
          );
        }
        return http.StreamedResponse(stream(), 200, contentLength: 6);
      });
      first = OfflineLibrary(
        LibraryApi(Uri.https('example.org'), client),
        directory: () async => dir,
      );
      addTearDown(first.dispose);
      await first.download(video);
      expect(first.copies[id]!.error, isNull);
      expect(first.local(id), isNull);
      final second = await device();
      expect(second.copies[id]!.received, 3);
      storage = (_) => http.Response.bytes(
        [4, 5, 6],
        206,
        headers: {'content-range': 'bytes 3-5/6'},
      );
      await second.download(video);
      expect(requests.last.headers['Range'], 'bytes=3-');
      expect(await second.local(id)!.readAsBytes(), [1, 2, 3, 4, 5, 6]);
    },
  );

  test(
    'Restart reads a complete local copy without a link, different servers are isolated',
    () async {
      final first = await device();
      await first.download(video);
      expect(await first.local(id)!.readAsBytes(), [1, 2, 3, 4, 5, 6]);
      expect(
        await first.copies[id]!.metadata.readAsString(),
        isNot(contains('Signature')),
      );
      final other = await device('other.example.org');
      expect(other.copies, isEmpty);
      final second = await device();
      expect(second.copies[id]!.received, 6);
      await second.remove(second.copies[id]!);
      expect((await device()).copies, isEmpty);
      expect(requests.length, 2);
      expect(requests.every((r) => r.method == 'GET'), isTrue);
    },
  );
  test(
    'Resuming after a short response accepts only the expected range',
    () async {
      final first = await device();
      storage = (_) => http.Response.bytes(
        [1, 2, 3],
        206,
        headers: {'content-range': 'bytes 0-5/6'},
      );
      await first.download(video);
      expect(first.local(id), isNull);
      final partial = first.copies[id]!;
      expect(partial.error, isNotNull);
      // Simulate process termination after the first three bytes reached disk.
      await partial.part.writeAsBytes([1, 2, 3]);
      final next = await device();
      expect(next.copies[id]!.received, 3);
      storage = (r) {
        expect(r.headers['Range'], 'bytes=3-');
        return http.Response.bytes(
          [3, 4, 5],
          206,
          headers: {'content-range': 'bytes 2-4/6'},
        );
      };
      await next.download(video);
      expect(next.local(id), isNull);
      expect(await next.copies[id]!.part.readAsBytes(), [1, 2, 3]);
      storage = (_) => http.Response.bytes(
        [4, 5, 6],
        206,
        headers: {'content-range': 'bytes 3-5/6'},
      );
      await next.download(video);
      expect(await next.local(id)!.readAsBytes(), [1, 2, 3, 4, 5, 6]);
    },
  );
  test(
    'Fresh full response replaces a partial file and never appends to it',
    () async {
      final model = await device();
      storage = (_) => http.Response('', 403);
      await model.download(video);
      await model.copies[id]!.part.writeAsBytes([100, 0]);
      storage = (_) => http.Response.bytes([1, 2, 3, 4, 5, 6], 200);
      await model.download(video);
      expect(await model.local(id)!.readAsBytes(), [1, 2, 3, 4, 5, 6]);
      expect(requests.last.headers['Range'], 'bytes=2-');
    },
  );
  test('No redirects, untrusted hosts or path traversal', () async {
    final model = await device();
    await model.download(const VideoEntry('../outside', 'oops', 6));
    expect(requests, isEmpty);
    url = url.replaceFirst('storage.yandexcloud.net', 'evil.example.org');
    await model.download(video);
    expect(model.local(id), isNull);
    expect(requests.length, 1);
    url = url.replaceFirst('evil.example.org', 'storage.yandexcloud.net');
    storage = (_) =>
        http.Response('', 302, headers: {'location': 'https://example.net/'});
    await model.download(video);
    expect(requests.last.followRedirects, isFalse);
    expect(model.local(id), isNull);
  });
  test(
    'Downloaded posts include the full Markdown body after restart',
    () async {
      final first = await device();
      await first.download(
        const VideoEntry(
          id,
          'Занятие',
          0,
          format: 'post',
          description: 'Анонс',
        ),
      );
      final next = await device();
      expect(await next.local(id)!.readAsString(), 'Весь **текст**');
      expect(next.copies[id]!.received, utf8.encode('Весь **текст**').length);
      expect(requests.length, 1);
    },
  );
}
