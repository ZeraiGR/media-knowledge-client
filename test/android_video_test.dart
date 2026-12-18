import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:media_knowledge/library_api.dart';
import 'package:media_knowledge/record_form.dart';

// Unlike MockClient this consumes a PUT without first buffering the whole body.
class _VideoSink extends http.BaseClient {
  int received = 0;
  int largestChunk = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.method == 'PUT') {
      await for (final block in request.finalize()) {
        if (block.length > largestChunk) largestChunk = block.length;
        received += block.length;
      }
      expect(received, request.contentLength);
      return http.StreamedResponse(const Stream.empty(), 200);
    }
    final id = 'a' * 32;
    final metadata = jsonDecode(await request.finalize().bytesToString());
    expect(metadata['title'], 'Мой урок');
    final response = jsonEncode({
      'id': id,
      'url':
          'https://storage.yandexcloud.net/example/videos/$id.mp4?X-Amz-Signature=${'b' * 64}',
    });
    return http.StreamedResponse(Stream.value(utf8.encode(response)), 200);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('media_knowledge/video');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'Android picker returns a file path; upload and cleanup stay file-backed',
    () async {
      final dir = await Directory.systemTemp.createTemp('mk-stream-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/clip-123.mp4');
      const size = 164404920;
      final handle = await file.open(mode: FileMode.write);
      await handle.truncate(size);
      await handle.close();
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'pick');
        return {'path': file.path, 'name': 'Мой урок.mp4'};
      });
      final selected = (await AndroidVideoFile.pick())!;
      expect(selected.name, 'Мой урок.mp4');
      final sink = _VideoSink();
      final video = await LibraryApi(
        Uri.https('example.org'),
        sink,
      ).upload(selected, (_) {});
      expect(video.bytes, size);
      expect(sink.received, size);
      expect(sink.largestChunk, inInclusiveRange(1, 64 * 1024));
      await selected.discard();
      expect(await file.exists(), isFalse);
      await selected.discard();
    },
  );

  test('cancelling Android selection returns no file', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    expect(await AndroidVideoFile.pick(), isNull);
  });
}
