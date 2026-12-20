import 'dart:convert';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:media_knowledge/library.dart';
import 'package:media_knowledge/library_api.dart';
import 'package:media_knowledge/record_links.dart';
import 'package:media_knowledge/s3_player.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final origin = Uri.https('example.org');
  final id = 'c' * 32;
  http.Response json(Object data) =>
      http.Response.bytes(utf8.encode(jsonEncode(data)), 200);
  for (final (ext, mime) in [
    ('mp3', 'audio/mpeg'),
    ('m4a', 'audio/mp4'),
    ('wav', 'audio/wav'),
  ]) {
    test('$ext uploads with exact type and validates signed path', () async {
      final signed =
          'https://storage.yandexcloud.net/example/videos/$id.$ext?X-Amz-Signature=${'d' * 64}';
      final bytes = Uint8List.fromList([0, 31, 42]);
      var sent = false;
      final api = LibraryApi(
        origin,
        MockClient((req) async {
          if (req.method == 'PUT') {
            expect(req.headers['content-type'], mime);
            expect(req.headers.containsKey('X-Media-Knowledge'), isFalse);
            expect(req.bodyBytes, bytes);
            sent = true;
            return http.Response('', 200);
          }
          expect(jsonDecode(req.body)['format'], ext);
          return json({'id': id, 'url': signed});
        }),
      );
      final entry = await api.upload(
        XFile.fromData(bytes, path: 'Music.${ext.toUpperCase()}'),
        (_) {},
      );
      expect(entry.isAudio, isTrue);
      expect(entry.title, 'Music');
      expect(sent, isTrue);
      expect(storageUri(signed, videoId: id), isNull);
      expect(storageUri(signed, videoId: 'a' * 32, format: ext), isNull);
      expect(storageUri(signed, videoId: id, format: ext).toString(), signed);
    });
  }
  test('post links carry only a private library ID', () {
    final raw = RecordLink(id, post: true).toString();
    expect(RecordLink.parse(raw)?.post, isTrue);
    expect(RecordLink.parse('$raw?start=1'), isNull);
    expect(RecordLink.parse('$raw/foo'), isNull);
  });
  test('oversized UTF-8 post stays on device', () async {
    final api = LibraryApi(
      origin,
      MockClient((req) async => fail('oversize request')),
    );
    await expectLater(
      api.savePost('library', 'Заголовок', 'я' * 32768),
      throwsA(isA<LibraryError>()),
    );
  });
  testWidgets(
    'write, preview, save, reopen and edit a formatted post in a chat',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      var post = {'id': id, 'chatId': 'course'};
      final client = MockClient((req) async {
        expect(req.headers['X-Media-Knowledge'], '1');
        final path = req.url.path;
        if (path.endsWith('/workspace') || path.endsWith('/plan')) {
          return http.Response('', 404);
        }
        if (path.endsWith('/chats')) {
          return json([
            {'id': 'course', 'title': 'Курс', 'folder': 'Обучение'},
          ]);
        }
        if (path.endsWith('/videos')) {
          expect(req.url.queryParameters['materials'], '1');
          return json([]);
        }
        expect(
          path,
          post.containsKey('title') ? '/api/v1/posts/$id' : '/api/v1/posts',
        );
        if (req.method == 'POST') {
          final data =
              jsonDecode(utf8.decode(req.bodyBytes)) as Map<String, dynamic>;
          expect(data.containsKey('chatId'), !post.containsKey('title'));
          post.addAll(data.cast<String, String>());
        }
        return json(post);
      });
      await tester.pumpWidget(
        MaterialApp(
          home: VideoLibrary(
            origin: origin,
            client: client,
            prefs: prefs,
            onAbout: () {},
            onConnect: () {},
            toggleTheme: () {},
            updateAvailable: false,
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(Finder finder) async {
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      await tap(find.text('Курс'));
      await tap(find.text('Добавить'));
      await tap(find.text('Написать пост'));
      await tap(find.text('Добавить пост'));
      expect(find.text('Добавьте заголовок поста'), findsOneWidget);
      await tester.enterText(find.byType(TextField).first, 'Физика');
      await tester.enterText(find.byType(TextField).last, 'Свет');
      final body = tester
          .widget<TextField>(find.byType(TextField).last)
          .controller!;
      body.selection = const TextSelection(baseOffset: 0, extentOffset: 4);
      await tap(find.byTooltip('Полужирный'));
      expect(body.text, '**Свет**');
      await tap(find.bySemanticsLabel('Предпросмотр'));
      expect(find.text('Свет', findRichText: true), findsWidgets);
      await tap(find.text('Добавить пост'));
      expect(post['body'], '**Свет**');
      await tap(find.text('Физика'));
      await tap(find.byTooltip('Редактировать пост'));
      await tester.enterText(find.byType(TextField).last, 'Отражение');
      await tap(find.text('Сохранить'));
      expect(post['body'], 'Отражение');
      await tap(find.byType(BackButton));
      expect(find.text('Отражение'), findsOneWidget);
    },
  );
}
