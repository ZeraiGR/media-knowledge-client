import 'dart:convert';
import 'dart:io';
import 'package:file_selector/file_selector.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:media_knowledge/library_api.dart';

void main() {
  final origin = Uri.https('example.org');
  final id = 'c' * 32;
  const chunk = 64 << 20;
  final link =
      'https://storage.yandexcloud.net/example/videos/$id.mp4?X-Amz-Signature=${'d' * 64}&uploadId=session';
  test(
    'stream a sparse 1 GiB + 1 file, replay only the failed part, then retry completion',
    () async {
      final dir = await Directory.systemTemp.createTemp('mk-parts-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/large.mp4');
      final sink = await file.open(mode: FileMode.write);
      for (var i = 0; i < 17; i++) {
        await sink.setPosition(i * chunk);
        await sink.writeByte(i + 1);
      }
      await sink.close();
      final parts = <int>[];
      final signs = <int>[];
      var confirms = 0;
      final api = LibraryApi(
        origin,
        MockClient.streaming((req, stream) async {
          http.StreamedResponse reply(Object data) => http.StreamedResponse(
            Stream.value(utf8.encode(jsonEncode(data))),
            200,
          );
          if (req.method == 'PUT') {
            expect(req.headers.containsKey('X-Media-Knowledge'), isFalse);
            expect(req.followRedirects, isFalse);
            final n = int.parse(req.url.queryParameters['partNumber']!);
            parts.add(n);
            var count = 0;
            await for (final block in stream) {
              if (count == 0) expect(block.first, n);
              count += block.length;
            }
            expect(count, req.contentLength);
            expect(count, n == 17 ? 1 : chunk);
            if (parts.length == 2) {
              return http.StreamedResponse(const Stream.empty(), 503);
            }
            return http.StreamedResponse(
              const Stream.empty(),
              200,
              headers: {'ETag': '"tag-$n"'},
            );
          }
          expect(req.url.host, 'example.org');
          final path = req.url.path;
          final body = await stream.bytesToString();
          if (path.endsWith('/videos')) {
            expect(jsonDecode(body)['bytes'], (1 << 30) + 1);
            return reply({'id': id, 'partSize': chunk});
          }
          if (path.contains('/parts/')) {
            final n = int.parse(req.url.pathSegments.last);
            signs.add(n);
            return reply({'url': '$link&partNumber=$n'});
          }
          expect(path, '/api/v1/videos/$id/complete');
          expect(jsonDecode(body)['etags'], [
            for (var i = 1; i <= 17; i++) '"tag-$i"',
          ]);
          return http.StreamedResponse(
            const Stream.empty(),
            ++confirms == 1 ? 503 : 204,
          );
        }),
      );
      final progress = <double>[];
      final result = await api.upload(XFile(file.path), progress.add);
      expect(progress.last, 1.0);
      expect(progress, orderedEquals([...progress]..sort()));
      await expectLater(
        api.complete(result.id, etags: result.etags),
        throwsA(isA<LibraryError>()),
      );
      await api.complete(result.id, etags: result.etags);
      expect(confirms, 2);
      expect(parts, [1, 2, for (var i = 2; i <= 17; i++) i]);
      expect(signs, parts);
    },
  );
  test(
    'a mismatched part URL is never sent and the session is aborted',
    () async {
      final calls = <String>[];
      final api = LibraryApi(
        origin,
        MockClient((req) async {
          calls.add(req.url.path);
          expect(req.method, 'POST');
          if (req.url.path.endsWith('/abort')) return http.Response('', 204);
          return http.Response(
            jsonEncode(
              req.url.path.endsWith('/videos')
                  ? {'id': id, 'partSize': chunk}
                  : {'url': '$link&partNumber=2'},
            ),
            200,
          );
        }),
      );
      await expectLater(
        api.upload(
          XFile.fromData(utf8.encode('test'), path: 'sample.mp4'),
          (_) {},
        ),
        throwsA(isA<LibraryError>()),
      );
      expect(calls, [
        '/api/v1/videos',
        '/api/v1/videos/$id/parts/1',
        '/api/v1/videos/$id/abort',
      ]);
    },
  );
}
