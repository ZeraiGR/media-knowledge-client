import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:media_knowledge/library.dart';
import 'package:media_knowledge/library_api.dart';
import 'package:media_knowledge/s3_player.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final origin = Uri.https('example.org');
  final id = 'c' * 32;
  final link =
      'https://storage.yandexcloud.net/example/videos/$id.mp4?X-Amz-Signature=${'d' * 64}';
  final bytes = Uint8List.fromList([0, 5, 21, 127, 255]);
  final file = XFile.fromData(bytes, path: 'Лекция.mp4');
  http.Response json(Object data) =>
      http.Response.bytes(utf8.encode(jsonEncode(data)), 200);

  test(
    'only object storage receives video bytes; confirmation can be repeated',
    () async {
      final methods = <String>[];
      final api = LibraryApi(
        origin,
        MockClient((request) async {
          methods.add(request.method);
          if (request.method == 'PUT') {
            expect(request.url.toString(), link);
            expect(request.bodyBytes, bytes);
            expect(request.headers['content-type'], 'video/mp4');
            expect(request.headers.containsKey('X-Media-Knowledge'), isFalse);
            return http.Response('', 200);
          }
          expect(request.url.host, origin.host);
          expect(request.headers['X-Media-Knowledge'], '1');
          if (request.url.path.endsWith('/complete')) {
            expect(request.bodyBytes, isEmpty);
            return http.Response('', methods.length == 3 ? 503 : 204);
          }
          expect(jsonDecode(utf8.decode(request.bodyBytes)), {
            'title': 'Лекция',
            'bytes': 5,
          });
          return json({'id': id, 'url': link});
        }),
      );
      var progress = 0.0;
      final entry = await api.upload(file, (v) => progress = v);
      expect(progress, 1);
      expect(entry.title, 'Лекция');
      await expectLater(api.complete(entry.id), throwsA(isA<LibraryError>()));
      await api.complete(entry.id);
      expect(methods, ['POST', 'PUT', 'POST', 'POST']);
    },
  );

  test('missing file requests reselection before any network call', () async {
    final dir = await Directory.systemTemp.createTemp('mk-lost-');
    addTearDown(() => dir.delete());
    final selected = File('${dir.path}/clip.mp4');
    await selected.writeAsBytes(bytes);
    final picked = XFile(selected.path);
    expect(await picked.length(), bytes.length);
    await selected.delete();
    final api = LibraryApi(
      origin,
      MockClient((_) async => fail('unexpected request')),
    );
    await expectLater(
      api.upload(picked, (_) {}),
      throwsA(
        isA<LibraryError>().having(
          (e) => e.message,
          'message',
          contains('Выберите файл ещё раз'),
        ),
      ),
    );
  });

  for (final failure in ['POST', 'PUT']) {
    test(
      'distinguish $failure connection errors without exposing links',
      () async {
        final methods = <String>[];
        final api = LibraryApi(
          origin,
          MockClient((request) async {
            methods.add(request.method);
            if (request.method == failure) {
              throw http.ClientException('offline', Uri.parse(link));
            }
            return json({'url': link, 'id': id});
          }),
        );
        await expectLater(
          api.upload(file, (_) {}),
          throwsA(
            isA<LibraryError>().having(
              (e) => e.message,
              'message',
              allOf(
                contains(failure == 'POST' ? 'Tailscale' : 'хранилищ'),
                isNot(contains('Signature')),
              ),
            ),
          ),
        );
        expect(methods, failure == 'POST' ? ['POST'] : ['POST', 'PUT']);
      },
    );
  }

  test('do not upload to an unexpected host or object', () async {
    for (final address in [
      link.replaceFirst('storage.yandexcloud.net', 'evil.example'),
      link.replaceFirst(id, 'e' * 32),
    ]) {
      final api = LibraryApi(
        origin,
        MockClient((request) async {
          expect(request.method, 'POST');
          return json({'id': id, 'url': address});
        }),
      );
      await expectLater(api.upload(file, (_) {}), throwsA(isA<LibraryError>()));
    }
    expect(storageUri(link, videoId: id), isNotNull);
    expect(probeUri(link), isNull);
  });

  test(
    'reject empty files and unsupported formats before creating metadata',
    () async {
      final api = LibraryApi(
        origin,
        MockClient((_) async => fail('unexpected request')),
      );
      for (final f in [
        XFile.fromData(bytes, path: 'test.mov'),
        XFile.fromData(Uint8List(0), path: 'empty.mp4'),
      ]) {
        await expectLater(api.upload(f, (_) {}), throwsA(isA<LibraryError>()));
      }
    },
  );

  testWidgets(
    'folder swipe, cancellation, conflict and safe transfer survive restart',
    (tester) async {
      tester.view.physicalSize = const Size(360, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({
        'chatPins': <String>['library'],
        'chatOrder': <String>['other', 'library'],
      });
      final prefs = await SharedPreferences.getInstance();
      var folder = 'Обучение';
      var calls = 0;
      final client = MockClient((r) async {
        if (r.url.path.endsWith('/move-folder')) {
          expect(r.method, 'POST');
          expect(jsonDecode(utf8.decode(r.bodyBytes)), {
            'from': 'Обучение',
            'to': 'Работа',
            'count': 2,
          });
          if (++calls == 1) return http.Response('', 409);
          folder = 'Работа';
          return http.Response('', 204);
        }
        if (r.url.path.endsWith('/chats')) {
          return json([
            {'id': 'library', 'title': 'Первый', 'folder': folder},
            {'id': 'other', 'title': 'Второй', 'folder': folder},
          ]);
        }
        return json([]);
      });
      Future<void> start() async {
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
      }

      Future<void> tap(Finder f) async {
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      await start();
      await tap(find.text('Настройки'));
      await tap(find.text('Папки'));
      final startX = tester.getTopLeft(find.text('Обучение')).dx;
      await tester.drag(find.text('Обучение'), const Offset(-165, 0));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(find.text('Обучение')).dx, closeTo(startX, 1));
      await tap(find.byTooltip('Удалить'));
      expect(find.text('1 чат'), findsOneWidget);
      final confirm = find.widgetWithText(
        OutlinedButton,
        'Перенести и удалить папку',
      );
      expect(tester.widget<OutlinedButton>(confirm).onPressed, isNull);
      await tap(find.text('Отмена'));
      expect(calls, 0);
      await tap(find.byTooltip('Удалить'));
      await tap(find.text('Работа').last);
      await tap(confirm);
      expect(calls, 1);
      expect(find.text('Обучение'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tap(find.byTooltip('Удалить'));
      await tap(find.text('Работа').last);
      await tap(confirm);
      expect(calls, 2);
      expect(prefs.getStringList('folders'), ['Работа', 'Личное']);
      await tap(find.byTooltip('Действия с папкой: Личное'));
      await tap(find.text('Редактировать'));
      await tester.enterText(find.byType(TextFormField), 'Практика');
      await tap(find.text('Сохранить'));
      await tap(find.byTooltip('Действия с папкой: Практика'));
      await tap(find.text('Удалить'));
      await tap(find.text('Удалить папку'));
      expect(calls, 2);
      await tap(find.byTooltip('Действия с папкой: Работа'));
      await tap(find.text('Удалить'));
      expect(find.textContaining('Сначала создайте'), findsOneWidget);
      expect(confirm, findsNothing);
      await tap(find.text('Отмена'));
      await tester.pumpWidget(const SizedBox());
      await prefs.reload();
      await start();
      expect(prefs.getStringList('folders'), ['Работа']);
      expect(prefs.getStringList('chatPins'), ['library']);
      expect(prefs.getStringList('chatOrder'), ['other', 'library']);
      expect(find.text('Первый'), findsNothing);
      expect(find.text('Второй'), findsOneWidget);
      expect(find.text('Обучение'), findsNothing);
      expect(find.text('Личное'), findsNothing);
    },
  );

  testWidgets('folder drag updates tabs and restores order on restart', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'folders': <String>['Обучение', 'Работа', 'Личное', 'Бачата'],
    });
    final prefs = await SharedPreferences.getInstance();
    final client = MockClient(
      (r) async => json([
        if (r.url.path.endsWith('/chats'))
          {'id': 'class', 'title': 'Уроки', 'folder': 'Бачата'},
      ]),
    );
    Future<void> start() async {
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
    }

    Future<void> tap(String name) async {
      await tester.tap(find.text(name));
      await tester.pumpAndSettle();
    }

    await start();
    await tap('Бачата');
    await tap('Настройки');
    await tap('Папки');
    final grips = find.byType(ReorderableDragStartListener);
    expect(grips, findsNWidgets(4));
    Future<void> move(Finder from, Finder to) async {
      final delta = tester.getCenter(to) - tester.getCenter(from);
      await tester.timedDrag(from, delta, const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
    }

    await move(grips.last, grips.first);
    expect(prefs.getStringList('folders'), [
      'Бачата',
      'Обучение',
      'Работа',
      'Личное',
    ]);
    await move(grips.at(1), grips.last);
    expect(prefs.getStringList('folders'), [
      'Бачата',
      'Работа',
      'Личное',
      'Обучение',
    ]);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Профиль'), findsOneWidget);
    await tap('Чаты');
    expect(find.text('Уроки'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await prefs.reload();
    await start();
    expect(find.text('Уроки'), findsOneWidget);
    expect(
      tester.getCenter(find.text('Бачата')).dx,
      lessThan(tester.getCenter(find.text('Работа')).dx),
    );
  });

  testWidgets(
    'a saved video opens its own player and access errors can be retried',
    (tester) async {
      var listed = false;
      final client = MockClient((request) async {
        if (request.url.path.endsWith('/play')) {
          expect(request.url.path, '/api/v1/videos/$id/play');
          return http.Response('', 503);
        }
        if (!listed) {
          listed = true;
          return http.Response('', 403);
        }
        if (request.url.path.endsWith('/chats')) {
          return json([
            {'id': 'library', 'title': 'Медиатека', 'folder': 'Обучение'},
          ]);
        }
        return json([
          {'id': id, 'title': 'Лекция', 'bytes': 2000000},
        ]);
      });
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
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
      expect(find.textContaining('аккаунт владельца'), findsOneWidget);
      await tester.tap(find.byTooltip('Обновить список'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Настройки'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Материалы без чата'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Лекция'));
      await tester.pumpAndSettle();
      expect(tester.widget<S3Player>(find.byType(S3Player)).videoId, id);
      expect(find.text('Получить новую ссылку'), findsOneWidget);
    },
  );
}
