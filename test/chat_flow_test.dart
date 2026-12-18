import 'dart:convert';
import 'dart:typed_data';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:media_knowledge/main.dart';
import 'package:media_knowledge/s3_player.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

class Picker extends FileSelectorPlatform {
  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => XFile.fromData(Uint8List.fromList([7, 8, 9]), path: 'Урок.mp4');
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({
      'dark': true,
      'serverUrl': 'https://example.org',
    });
    PackageInfo.setMockInitialValues(
      appName: 'Media Knowledge',
      packageName: 'test',
      version: '0.1.6',
      buildNumber: '7',
      buildSignature: '',
    );
    final old = FileSelectorPlatform.instance;
    FileSelectorPlatform.instance = Picker();
    addTearDown(() => FileSelectorPlatform.instance = old);
  });
  testWidgets(
    'Open settings, create chat, attach, confirm and play its recording',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final id = 'c' * 32;
      final url =
          'https://storage.yandexcloud.net/example/videos/$id.mp4?X-Amz-Signature=${'d' * 64}';
      var puts = 0, completions = 0;
      var played = false;
      final calls = <String>[];
      http.Response json(Object v) =>
          http.Response.bytes(utf8.encode(jsonEncode(v)), 200);
      final client = MockClient((request) async {
        if (request.url.host == 'api.github.com') return http.Response('', 404);
        calls.add(request.url.path);
        if (request.url.path == '/api/v1/chats') {
          if (request.method == 'GET') {
            return json([
              {'title': 'Медиатека', 'id': 'library', 'folder': 'Обучение'},
            ]);
          }
          return json({
            ...jsonDecode(utf8.decode(request.bodyBytes)) as Map,
            'id': 'new',
          });
        }
        if (request.url.path == '/api/v1/videos') {
          if (request.method == 'GET') return json([]);
          expect(jsonDecode(utf8.decode(request.bodyBytes)), {
            'title': 'Урок',
            'bytes': 3,
            'description': 'Первый урок',
            'chatId': 'new',
          });
          return json({'url': url, 'id': id});
        }
        if (request.method == 'PUT') {
          puts++;
          expect(request.url.toString(), url);
          return http.Response('', 200);
        }
        if (request.url.path.endsWith('/complete')) {
          return http.Response('', ++completions == 1 ? 503 : 204);
        }
        if (request.url.path.endsWith('/play')) {
          played = true;
          return http.Response('', 503);
        }
        throw StateError('Unexpected URL');
      });
      await tester.pumpWidget(MediaKnowledgeApp(client: client));
      await tester.pumpAndSettle();
      Future<void> tap(String text) async {
        await tester.tap(find.text(text));
        await tester.pumpAndSettle();
      }

      expect(find.text('Медиатека'), findsOneWidget);
      expect(find.text('Адрес сервера'), findsNothing);
      await tap('Настройки');
      expect(find.text('Адрес сервера'), findsNothing);
      expect(find.text('Светлая тема'), findsOneWidget);
      await tap('О приложении и обновления');
      expect(find.text('Версия 0.1.6 · сборка 7'), findsOneWidget);
      await tester.tap(find.byTooltip('Закрыть'));
      await tester.pumpAndSettle();
      await tap('Светлая тема');
      expect((await SharedPreferences.getInstance()).getBool('dark'), isFalse);
      await tap('Тёмная тема');
      await tap('Чаты');
      await tap('Создать чат');
      await tester.enterText(find.byType(TextField).last, 'Курс фотографии');
      await tester.pump();
      await tap('Создать');
      await tap('Добавить');
      await tap('Добавить запись');
      await tap('Выбрать файл');
      await tester.enterText(find.byType(TextField).last, 'Первый урок');
      await tester.pump();
      await tap('Сохранить');
      await tap('Повторить подтверждение');
      expect(puts, 1);
      expect(completions, 2);
      expect(find.text('Первый урок'), findsOneWidget);
      await tap('Урок');
      expect(played, isTrue);
      expect(tester.widget<S3Player>(find.byType(S3Player)).videoId, id);
      expect(calls.where((path) => path.endsWith('/chats')), hasLength(2));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
