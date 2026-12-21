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
  bool incomplete = false;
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
          if (incomplete) return ok({'revision': revision});
          final value = jsonDecode(utf8.decode(request.bodyBytes));
          if (value['revision'] != revision) {
            return ok({...data, 'revision': revision}, 409);
          }
          data['queue'] = value['queue'];
          data['history'] = value['history'];
          if (value.containsKey('reviews')) data['reviews'] = value['reviews'];
          data['collections'] = value['collections'];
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
    'Offline assessment survives restart, merges once and needs an explicit action',
    () async {
      const key = 'video:part';
      final phone = await device();
      final group = phone.createCollection('Урок', key, phone.clips[key]!);
      await phone.refresh();
      final desktop = await device();
      phone.saveStep(group, key);
      phone.saveStep(group, '');
      await phone.refresh();
      expect(phone.history, isEmpty);
      server.offline = true;
      phone.assess(key, mastered: false);
      phone.assess(key, mastered: false);
      await phone.refresh();
      final restored = LearningPlan(phone.api, phone.prefs);
      expect(restored.today, [key]);
      server.offline = false;
      await restored.refresh();
      await desktop.refresh();
      expect(desktop.today, [key]);
      expect(desktop.history, isEmpty);
      desktop.assess(key, mastered: true);
      desktop.assess(key, mastered: true);
      await desktop.refresh();
      await restored.refresh();
      expect(restored.today, isEmpty);
      expect(restored.history.keys, [key]);
      expect(restored.history[key], isNot(contains('reviewed')));
      expect(restored.collections[group]!.ids, [key]);
    },
  );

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
  test(
    'Collections keep concurrent additions, offline order, and separate queue',
    () async {
      final a = await device();
      final clip = a.clips['video:part']!;
      final id = a.createCollection(' Урок ', 'video:part', clip);
      await a.refresh();
      final b = await device();
      expect(b.collections[id]!.name, 'Урок');
      expect(b.checkName(' урок '), isNotNull);
      expect(b.addClip(id, 'video:part', clip), isFalse);
      server.offline = true;
      b.addClip(id, 'audio:beat', clip);
      await b.refresh();
      expect(b.pending, isTrue);
      final restored = LearningPlan(b.api, b.prefs);
      expect(restored.collections[id]!.ids, ['video:part', 'audio:beat']);
      server.offline = false;
      a.addClip(id, 'video:first', clip);
      await a.refresh();
      await restored.refresh();
      await a.refresh();
      expect(a.collections[id]!.ids.toSet(), {
        'video:part',
        'audio:beat',
        'video:first',
      });
      a.moveClip(id, 'audio:beat', 0);
      a.toggle('video');
      await a.refresh();
      await restored.refresh();
      expect(restored.collections[id]!.ids.first, 'audio:beat');
      restored.removeClip(id, 'video:part');
      await restored.refresh();
      await a.refresh();
      expect(a.collections[id]!.ids, isNot(contains('video:part')));
      expect(a.queue, ['video']);
      expect(a.history, isEmpty);
      expect(a.pending, isFalse);
    },
  );
  testWidgets(
    'Collection at 320 dp retains unavailable links and confirms removal',
    (t) async {
      t.view.physicalSize = const Size(320, 680);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      server.data['collections'] = [
        {
          'id': 'one',
          'name': 'Разминка',
          'clips': ['video:part', 'gone:missing'],
        },
      ];
      SharedPreferences.setMockInitialValues({});
      await t.pumpWidget(server.app(await SharedPreferences.getInstance()));
      await t.pumpAndSettle();
      Future<void> tap(String text) async {
        await t.tap(find.text(text).first);
        await t.pumpAndSettle();
      }

      await tap('Мой план');
      await tap('Подборки');
      expect(find.text('Первый поворот'), findsOneWidget);
      expect(find.text('Фрагмент недоступен'), findsOneWidget);
      await t.tap(find.byTooltip('Убрать из подборки: Первый поворот'));
      await t.pumpAndSettle();
      await tap('Отмена');
      expect(find.text('Первый поворот'), findsOneWidget);
      await t.tap(find.byTooltip('Убрать из подборки: Первый поворот'));
      await t.pumpAndSettle();
      await tap('Убрать');
      expect(find.text('Первый поворот'), findsNothing);
      expect(server.data['queue'], isEmpty);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );
  test(
    'Independent duplicate, concurrent rename and removal never revive a collection',
    () async {
      final a = await device();
      final clip = a.clips['video:part']!;
      final id = a.createCollection('Оригинал', 'video:part', clip);
      await a.refresh();
      final b = await device();
      expect(b.copyCollection(id, ' ОРИГИНАЛ '), isNull);
      final copy = a.copyCollection(id, 'Копия')!;
      a.removeClip(copy, 'video:part');
      a.renameCollection(id, 'Связки');
      await a.refresh();
      expect(a.collections[copy]!.ids, isEmpty);
      expect(a.collections[id]!.ids, ['video:part']);
      b.addClip(id, 'audio:beat', clip);
      await b.refresh();
      expect(b.collections[id]!.name, 'Связки');
      expect(b.collections[id]!.ids.length, 2);
      a.deleteCollection(id);
      await a.refresh();
      b.renameCollection(id, 'Ненужное имя');
      await b.refresh();
      expect(b.collections.keys, [copy]);
      expect(a.clips, contains('video:part'));
    },
  );

  testWidgets('Owner edits collection from menu and confirms deletion', (
    t,
  ) async {
    server.data['collections'] = [
      {
        'id': 'one',
        'name': 'Разминка',
        'clips': ['video:part'],
      },
    ];
    SharedPreferences.setMockInitialValues({});
    await t.pumpWidget(server.app(await SharedPreferences.getInstance()));
    await t.pumpAndSettle();
    Future<void> tap(Finder f) async {
      await t.tap(f.first);
      await t.pumpAndSettle();
    }

    await tap(find.text('Мой план'));
    await tap(find.text('Подборки'));
    await tap(find.byTooltip('Действия с подборкой: Разминка'));
    await tap(find.text('Переименовать'));
    expect(find.text('Разминка'), findsWidgets);
    await t.enterText(find.byType(TextFormField), 'Ритм');
    await t.pump();
    await tap(find.text('Сохранить'));
    await tap(find.byTooltip('Действия с подборкой: Ритм'));
    await tap(find.text('Удалить подборку'));
    await tap(find.text('Отмена'));
    await tap(find.byTooltip('Действия с подборкой: Ритм'));
    await tap(find.text('Удалить подборку'));
    await tap(find.text('Удалить'));
    expect(server.data['collections'], isEmpty);
    expect(server.data['clips'], contains('video:part'));
    await t.pumpWidget(const SizedBox.shrink());
  });
  test(
    'Active clip follows reorder, resumes on another device and clears on removal',
    () async {
      final a = await device();
      final clip = a.clips['video:part']!;
      final id = a.createCollection('Серия', 'video:part', clip);
      a.addClip(id, 'audio:beat', clip);
      await a.refresh();
      final b = await device();
      a.saveStep(id, 'audio:beat');
      await a.refresh();
      b.moveClip(id, 'audio:beat', 0);
      await b.refresh();
      expect(b.collections[id]!.resume, 'audio:beat');
      expect(b.collections[id]!.ids.first, 'audio:beat');
      final restored = LearningPlan(b.api, b.prefs);
      expect(restored.collections[id]!.resume, 'audio:beat');
      b.removeClip(id, 'audio:beat');
      await b.refresh();
      await a.refresh();
      expect(a.collections[id]!.resume, isEmpty);
      a.saveStep(id, 'audio:beat');
      expect(a.pending, isFalse);
    },
  );
  test(
    'Offline session results survive a restart and a concurrent collection reorder',
    () async {
      const video = 'video:part', audio = 'audio:beat';
      server.data['clips'][audio] = {
        'id': 'beat',
        'name': 'Ритм',
        'tab': 2,
        'ms': 1000,
        'end': 4500,
      };
      final phone = await device();
      final group = phone.createCollection(
        'Занятие',
        video,
        phone.clips[video]!,
      );
      phone.addClip(group, audio, phone.clips[audio]!);
      phone.saveStep(group, audio);
      await phone.refresh();
      final desktop = await device();

      server.offline = true;
      phone.saveStep(group, '');
      phone.assess(video, mastered: true);
      phone.assess(audio, mastered: false);
      await phone.refresh();
      final restored = LearningPlan(phone.api, phone.prefs);
      expect(restored.pending, isTrue);
      expect(restored.collections[group]!.resume, isEmpty);

      server.offline = false;
      desktop.moveClip(group, audio, 0);
      await desktop.refresh();
      expect(desktop.collections[group]!.resume, audio);
      await restored.refresh();
      await desktop.refresh();
      for (final plan in [restored, desktop]) {
        expect(plan.pending, isFalse);
        expect(plan.collections[group]!.ids, [audio, video]);
        expect(plan.collections[group]!.resume, isEmpty);
        expect(plan.today, [audio]);
        expect(plan.history.keys, [video]);
      }
    },
  );
  test(
    'Pending edits survive restart, exclude undo and clear only after acknowledgement',
    () async {
      final initial = await device();
      final plan = LearningPlan(
        initial.api,
        initial.prefs,
        titleFor: (id) => id == 'video' ? 'Базовый шаг' : null,
      );
      server.offline = true;
      plan.toggle('post');
      plan.toggle('post');
      plan.toggle('video');
      plan.assess('video:part', mastered: true);
      final id = plan.createCollection(
        'Разминка',
        'video:part',
        plan.clips['video:part']!,
      );
      plan.saveStep(id, 'video:part');
      await plan.refresh();
      final restored = LearningPlan(plan.api, plan.prefs);
      expect(restored.edits.map((e) => e.title), [
        'Базовый шаг',
        'Первый поворот',
        'Разминка',
      ]);
      expect(restored.edits.last.detail, contains('Первый поворот'));
      expect(restored.edits[1].detail, 'Освоено');
      server.offline = false;
      server.gate = Completer<void>();
      final sent = restored.refresh();
      expect(restored.awaitingConfirmation, isTrue);
      expect(restored.syncing, isTrue);
      expect(restored.refresh(), same(sent));
      restored.toggle('audio');
      expect(restored.edits.length, 4);
      server.gate!.complete();
      await sent;
      expect(restored.edits, isEmpty);
      expect(restored.syncing, isFalse);
      expect(restored.awaitingConfirmation, isFalse);
      expect(LearningPlan(plan.api, plan.prefs).edits, isEmpty);
      final second = await device();
      expect(second.queue, ['video', 'audio']);
      expect(second.history.keys, ['video:part']);
      expect(second.collections[id]?.resume, 'video:part');
    },
  );

  test(
    'Waiting for annotation upload, reorder, rename, delete and resume are distinct',
    () async {
      final plan = await device();
      const key = 'video:part';
      final id = plan.createCollection('Шаги', key, plan.clips[key]!);
      plan.toggle('video');
      plan.toggle('audio');
      await plan.refresh();
      await plan.prefs.setString('study.notes.video', '{"base":[]}');
      plan.move('audio', 'video');
      plan.renameCollection(id, 'Повороты');
      plan.saveStep(id, key);
      await plan.refresh();
      expect(plan.waitingForNotes, isTrue);
      expect(plan.edits.map((e) => e.title), ['Очередь', 'Повороты']);
      expect(plan.edits.last.detail, contains('Шаги'));
      expect(plan.edits.last.detail, contains('Первый поворот'));
      await plan.prefs.remove('study.notes.video');
      await plan.refresh();
      expect(plan.edits, isEmpty);
      server.offline = true;
      plan.deleteCollection(id);
      await plan.refresh();
      expect(plan.edits.single, (
        title: 'Повороты',
        detail: 'Подборка удалена',
      ));
    },
  );

  testWidgets(
    'Schedule a clip from history and stop it without losing history',
    (t) async {
      t.view.physicalSize = const Size(320, 690);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      server.data['history'] = {
        'video:part': {'completed': 100},
      };
      SharedPreferences.setMockInitialValues({});
      await t.pumpWidget(server.app(await SharedPreferences.getInstance()));
      await t.pumpAndSettle();
      Future<void> tap(String label) async {
        final item = find.text(label).first;
        await t.ensureVisible(item);
        await t.pumpAndSettle();
        await t.tap(item);
        await t.pumpAndSettle();
      }

      await tap('Мой план');
      await tap('Пройденные');
      await tap('Интервалы');
      expect(find.text('через 10 мин'), findsOneWidget);
      await tap('Вспомнил');
      expect(find.text('Следующее повторение'), findsOneWidget);
      expect(find.text('Вспомнил'), findsNothing);
      await tap('Готово');
      await t.pump(const Duration(seconds: 1));
      await tap('Обучение');
      expect(server.data['reviews']['video:part']['days'], 1);
      expect(find.text('В ручной очереди пока нет материалов'), findsOneWidget);
      await tap('По расписанию · 1');
      await tap('Первый поворот');
      await tap('Отключить повторения');
      await t.pump(const Duration(seconds: 1));
      await t.pumpAndSettle();
      expect(server.data['reviews'], isEmpty);
      expect(server.data['history'], contains('video:part'));
      expect(find.text('По расписанию · 1'), findsNothing);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'Offline plan details retry at 320dp stays open until confirmed',
    (t) async {
      t.view.physicalSize = const Size(320, 690);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      server.data['queue'] = ['video:part'];
      SharedPreferences.setMockInitialValues({});
      await t.pumpWidget(server.app(await SharedPreferences.getInstance()));
      await t.pumpAndSettle();
      Future<void> tap(String label) async {
        await t.tap(find.text(label).first);
        await t.pumpAndSettle();
      }

      await tap('Мой план');
      server.offline = true;
      await tap('Отметить пройденным');
      await tap('Изменения ждут отправки');
      expect(find.text('Освоено'), findsOneWidget);
      expect(find.text('Первый поворот'), findsOneWidget);
      await tap('Повторить отправку');
      expect(find.text('Повторить отправку'), findsOneWidget);
      expect(find.textContaining('Сервер не подтвердил'), findsOneWidget);
      server.offline = false;
      server.gate = Completer<void>();
      await tap('Повторить отправку');
      expect(find.text('Ждём подтверждения сервера.'), findsOneWidget);
      expect(find.text('Освоено'), findsOneWidget);
      server.gate!.complete();
      await t.pumpAndSettle();
      expect(find.text('План синхронизирован.'), findsOneWidget);
      await tap('Готово');
      expect(find.text('Изменения ждут отправки'), findsNothing);
      expect(server.data['history'], contains('video:part'));
    },
  );

  test('A revision without a plan cannot acknowledge a local edit', () async {
    final plan = await device();
    server.incomplete = true;
    plan.toggle('audio');
    await plan.refresh();
    expect(plan.awaitingConfirmation, isTrue);
    expect(plan.edits.single.detail, 'Добавлено в очередь');
    server.incomplete = false;
    await plan.refresh();
    expect(plan.awaitingConfirmation, isFalse);
  });
  test('SM-2 schedule adapts to recall and resets after a miss', () {
    final start = DateTime.utc(2026, 1, 1);
    final first = nextReview(null, 4, start);
    expect(first.days, 1);
    final second = nextReview(first, 4, start.add(const Duration(days: 1)));
    expect(second.days, 6);
    final third = nextReview(second, 4, start.add(const Duration(days: 7)));
    expect(third.days, 15);
    final hard = nextReview(first, 3, start);
    final easy = nextReview(first, 5, start);
    expect(nextReview(hard, 4, start).days, 15);
    expect(nextReview(easy, 4, start).days, 16);
    final missed = nextReview(third, 1, start);
    expect(missed.due - missed.answered, 600000);
    expect(nextReview(missed, 4, start).days, 1);
    expect(() => nextReview(null, 6, start), throwsArgumentError);
  });

  test(
    'Offline dates survive restart, races, manual replays, opt out and deletion',
    () async {
      const key = 'video:part';
      final phone = await device();
      phone.assess(key, mastered: true);
      await phone.refresh();
      expect(phone.reviews, isEmpty);
      final desktop = await device();
      server.offline = true;
      final now = DateTime.now();
      phone.rateReview(key, 1, at: now);
      await phone.refresh();
      expect(phone.edits.single.detail, 'Назначено повторение');
      final restored = LearningPlan(phone.api, phone.prefs);
      expect(restored.reviews[key]?.days, 0);
      restored.rateReview(key, 4, at: now);
      expect(restored.reviews[key]?.days, 0);
      server.offline = false;
      await restored.refresh();
      await desktop.refresh();
      expect(desktop.reviews, restored.reviews);
      server.offline = true;
      final due = now.add(const Duration(minutes: 10));
      desktop.rateReview(key, 4, at: due);
      restored.rateReview(key, 5, at: due);
      await desktop.refresh();
      await restored.refresh();
      server.offline = false;
      await desktop.refresh();
      await restored.refresh();
      expect(desktop.reviews, restored.reviews);
      expect(restored.reviews[key]?.days, 1);
      restored.stopReview(key);
      await restored.refresh();
      await desktop.refresh();
      expect(desktop.reviews, isEmpty);
      expect(desktop.history, contains(key));
      desktop.rateReview(key, 4);
      await desktop.refresh();
      desktop.forget({'video'});
      await desktop.refresh();
      expect(desktop.reviews, isEmpty);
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
