import 'package:flutter_test/flutter_test.dart';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:media_knowledge/design.dart';
import 'package:media_knowledge/library.dart';
import 'package:media_knowledge/library_api.dart';
import 'package:media_knowledge/learning_plan.dart';
import 'package:shared_preferences/shared_preferences.dart';

final origin = Uri.parse('https://example.org');

class Server {
  int revision = 0;
  bool offline = false;
  Completer<void>? gate;
  final data = <String, dynamic>{
    'queue': <String>[],
    'history': {},
    'clips': {
      'video:part': {
        'id': 'part',
        'name': 'Первый поворот',
        'tab': 2,
        'ms': 26000,
        'end': 50000,
      },
    },
  };
  late final client = MockClient((request) async {
    if (offline) return http.Response('', 503);
    http.Response ok(Object value, [int code = 200]) =>
        http.Response.bytes(utf8.encode(jsonEncode(value)), code);
    switch (request.url.path) {
      case '/api/v1/chats':
        return ok([
          {'id': 'dance', 'folder': 'Обучение', 'title': 'Бачата'},
        ]);
      case '/api/v1/videos':
        return ok([
          {
            'id': 'video',
            'chatId': 'dance',
            'bytes': 42,
            'title': 'Базовый шаг',
          },
          {
            'id': 'audio',
            'chatId': 'dance',
            'format': 'mp3',
            'bytes': 123,
            'title': 'Ритм и паузы',
          },
          {
            'id': 'post',
            'chatId': 'dance',
            'format': 'post',
            'bytes': 0,
            'title': 'Разбор занятия',
          },
        ]);
      case '/api/v1/plan':
        if (request.method == 'POST') {
          await gate?.future;
          final value = jsonDecode(utf8.decode(request.bodyBytes));
          if (value['revision'] != revision) {
            return ok({...data, 'revision': revision}, 409);
          }
          data['queue'] = value['queue'];
          data['history'] = value['history'];
          revision++;
        } else if (request.url.queryParameters['since'] == '$revision') {
          return ok({'revision': revision});
        }
        return ok({...data, 'revision': revision});
      default:
        return http.Response('', 404);
    }
  });
  Widget app(SharedPreferences prefs) => MaterialApp(
    theme: mediaTheme(Brightness.light),
    home: VideoLibrary(
      origin: origin,
      client: client,
      prefs: prefs,
      onConnect: () {},
      onAbout: () {},
      toggleTheme: () {},
      updateAvailable: false,
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Server server;
  setUp(() {
    server = Server();
  });
  Future<LearningPlan> device([Map<String, Object> initial = const {}]) async {
    SharedPreferences.setMockInitialValues(initial);
    final plan = LearningPlan(
      LibraryApi(origin, server.client),
      await SharedPreferences.getInstance(),
    );
    await plan.refresh();
    return plan;
  }

  test(
    'Migration merges with remote history once and stays scoped to the origin',
    () async {
      server.data['history'] = {
        'video': {'completed': 42},
      };
      final plan = await device({
        'plannedVideos': <String>['video', 'post'],
        'completed.audio': 100,
      });
      expect(plan.queue, ['post']);
      expect(plan.last('audio'), 100);
      expect(plan.last('video'), 42);
      final other = LearningPlan(
        LibraryApi(Uri.parse('https://other.example.org'), server.client),
        plan.prefs,
      );
      expect(other.queue, isEmpty);
      expect(other.history, isEmpty);
      plan.toggle('post');
      await plan.refresh();
      expect(LearningPlan(plan.api, plan.prefs).queue, isEmpty);
    },
  );
  test(
    'Offline completion survives restart and merges with concurrent additions and sorting',
    () async {
      server.data['queue'] = ['video', 'post', 'audio'];
      final a = await device(), b = await device();
      server.offline = true;
      a.complete('video');
      await a.refresh();
      expect(a.failed, isTrue);
      final restored = LearningPlan(a.api, a.prefs);
      expect(restored.queue, ['post', 'audio']);
      server.offline = false;
      b.toggle('video:part');
      b.move('audio', 'post');
      await b.refresh();
      await restored.refresh();
      await b.refresh();
      expect(restored.queue, ['audio', 'post', 'video:part']);
      expect(b.queue, restored.queue);
      final first = b.last('video');
      expect(first, greaterThan(0));
      b.toggle('video');
      await b.refresh();
      b.complete('video');
      await b.refresh();
      await restored.refresh();
      expect(restored.history['video']?['completed'], first);
      expect(
        restored.history['video']?['reviewed'],
        greaterThanOrEqualTo(first),
      );
      expect(restored.pending, isFalse);
    },
  );
  test('An edit while the first write is in flight is preserved', () async {
    final plan = await device();
    server.gate = Completer<void>();
    plan.toggle('audio');
    plan.toggle('post');
    plan.complete('audio');
    server.gate!.complete();
    await plan.refresh();
    expect(server.data['queue'], ['post']);
    expect(server.data['history'], contains('audio'));
    expect(plan.pending, isFalse);
  });
  test(
    'Clip waits for annotation upload and disappears on parent removal',
    () async {
      final plan = await device();
      await plan.prefs.setString('study.notes.video', '{"base":[]}');
      plan.toggle('video:part');
      await plan.refresh();
      expect(plan.pending, isTrue);
      expect(server.revision, 0);
      await plan.prefs.remove('study.notes.video');
      await plan.refresh();
      expect(server.data['queue'], ['video:part']);
      plan.complete('video:part');
      await plan.refresh();
      plan.forget({'video'});
      server.data['clips'] = {};
      await plan.refresh();
      expect(plan.history, isEmpty);
      expect(plan.clips, isEmpty);
    },
  );
  testWidgets(
    'Android catalog, queue, separate clip, completion and review at 360dp',
    (t) async {
      t.view.physicalSize = const Size(360, 740);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      SharedPreferences.setMockInitialValues({});
      await t.pumpWidget(server.app(await SharedPreferences.getInstance()));
      await t.pumpAndSettle();
      Future<void> tap(String text) async {
        await t.tap(find.text(text).first);
        await t.pumpAndSettle();
      }

      await tap('Мой план');
      await tap('Составить план');
      await tap('Первый поворот');
      await tap('Базовый шаг');
      await tap('Ритм и паузы');
      await tap('Разбор занятия');
      await tap('Очередь');
      expect(server.data['queue'], ['video:part', 'video', 'audio', 'post']);
      await t.tap(find.byTooltip('Назад'));
      await t.pumpAndSettle();
      expect(find.text('Первый поворот'), findsOneWidget);
      await tap('Посмотреть очередь');
      expect(find.text('Первый поворот'), findsNothing);
      await t.binding.handlePopRoute();
      await t.pumpAndSettle();
      await tap('Отметить пройденным');
      expect(find.text('Базовый шаг'), findsOneWidget);
      await tap('Пройденные');
      expect(
        find.textContaining(RegExp(r'Пройдено · \d\d\.\d\d\.\d{4}')),
        findsOneWidget,
      );
      await tap('На повторение');
      expect(server.data['queue'], ['video', 'audio', 'post', 'video:part']);
      await tap('Обучение');
      await tap('Отметить пройденным');
      await tap('Отметить пройденным');
      await tap('Отметить пройденным');
      await tap('Отметить повторение');
      expect(server.data['queue'], isEmpty);
      expect(server.data['history']['video:part']['reviewed'], isNotNull);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
