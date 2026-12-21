import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:media_knowledge/library.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const id = 'aa0000000000000000000000000000bb';
  const origin = 'https://example.org';
  const planKey = 'plan.v1.$origin';
  const notesKey = 'video.annotations.$id';
  const title = 'Длинное название записи для проверки переноса строки';
  final plan = jsonEncode({
    'base': {},
    'clips': {'$id:a': {}, '$id:b': {}, 'other:c': {}},
    'collections': [
      {
        'id': '1',
        'name': 'Разминка',
        'clips': ['$id:a', '$id:b'],
        'resume': '$id:b',
      },
      {
        'id': '2',
        'name': 'Практика',
        'clips': ['other:c', '$id:a'],
      },
      {
        'id': '3',
        'name': 'Другая',
        'clips': ['other:c', '$id:missing'],
      },
    ],
  });

  for (final complete in [true, false]) {
    testWidgets('Remove only the local copy (complete: $complete)', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 640);
      addTearDown(tester.view.reset);
      final root = Directory.systemTemp.createTempSync('mk-removal-');
      addTearDown(() => root.deleteSync(recursive: true));
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (_) async => root.path,
      );
      final scope = base64Url.encode(utf8.encode(origin));
      final dir = Directory('${root.path}/downloads/$scope')
        ..createSync(recursive: true);
      final path = '${dir.path}/$id.mp4';
      final metadata = File('$path.json')
        ..writeAsStringSync(
          jsonEncode({'id': id, 'title': title, 'bytes': 4096}),
        );
      final file = File(complete ? path : '$path.part')
        ..writeAsBytesSync(Uint8List(complete ? 4096 : 1024));
      SharedPreferences.setMockInitialValues({
        planKey: plan,
        notesKey: '[{"ms":12}]',
      });
      final prefs = await SharedPreferences.getInstance();
      final requests = <String>[];
      final client = MockClient((request) async {
        requests.add(request.method);
        return http.Response('', 503);
      });
      await tester.pumpWidget(
        MaterialApp(
          home: VideoLibrary(
            origin: Uri.parse(origin),
            client: client,
            prefs: prefs,
            onConnect: () {},
            onAbout: () {},
            toggleTheme: () {},
            updateAvailable: false,
          ),
        ),
      );
      // Real file operations finish outside the widget test's simulated clock.
      Future<void> waitForFiles(bool Function() done) async {
        for (var i = 0; i < 100 && !done(); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();
      }

      await waitForFiles(() => find.text('Скачанные').evaluate().isNotEmpty);
      requests.clear();
      Future<void> tap(Finder finder) async {
        await tester.ensureVisible(finder);
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      await tap(find.text('Скачанные'));
      final remove = find.byTooltip('Удалить с устройства');
      await tap(remove);
      final text = tester.widget<Text>(find.textContaining('«$title»')).data!;
      expect(text, contains(complete ? '4.0 КиБ' : '1.0 КиБ'));
      if (complete) {
        expect('Разминка'.allMatches(text), hasLength(1));
        expect(text, contains('Практика'));
        expect(text, isNot(contains('Другая')));
      } else {
        expect(text, contains('заново'));
        expect(text, isNot(contains('понадобится сеть')));
      }
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(file.existsSync(), isTrue);
      await tap(remove);
      await tap(find.text('Отмена'));
      expect(file.existsSync(), isTrue);
      await tap(remove);
      await tap(find.text('Удалить'));
      await waitForFiles(() => remove.evaluate().isEmpty);
      expect(file.existsSync(), isFalse);
      expect(metadata.existsSync(), isFalse);
      expect(requests, isEmpty);
      expect(remove, findsNothing);
      expect(prefs.getString(planKey), plan);
      expect(prefs.getString(notesKey), '[{"ms":12}]');
    });
  }
}
