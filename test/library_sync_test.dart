import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:media_knowledge/library.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const room = {'id': 'one', 'title': 'Курс', 'folder': 'Обучение'};
  const home = {'id': 'library', 'title': 'Медиатека', 'folder': 'Обучение'};
  const post = {
    'id': 'p',
    'title': 'Итоги',
    'format': 'post',
    'chatId': 'one',
    'bytes': 0,
  };
  const audio = {
    'id': 'a',
    'title': 'Звук',
    'format': 'mp3',
    'chatId': 'one',
    'bytes': 32,
  };
  late List<Map<String, String>> rooms;
  late List<Map<String, Object>> entries;
  late List<http.Request> writes;
  var offline = false;
  var conflict = false;
  Completer<void>? gate;
  var calls = 0;
  setUp(() {
    SharedPreferences.setMockInitialValues({
      'plannedVideos': <String>['a', 'other'],
    });
    rooms = [room, home];
    entries = [post, audio];
    writes = [];
    offline = false;
    conflict = false;
    gate = null;
    calls = 0;
  });
  Future<void> start(WidgetTester t, {bool pair = false}) async {
    t.view.physicalSize = Size(pair ? 780 : 390, 844);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final client = MockClient((req) async {
      final path = req.url.path;
      if (req.method == 'GET') {
        calls++;
        if (offline) return http.Response('', 503);
        final data = jsonEncode(path.endsWith('/chats') ? rooms : entries);
        if (path.endsWith('/videos') && gate != null) await gate!.future;
        return http.Response.bytes(utf8.encode(data), 200);
      }
      writes.add(req);
      if (conflict) return http.Response('', 409);
      if (path.endsWith('/clear')) {
        entries = [];
      } else if (path.endsWith('/one/remove')) {
        rooms = [home];
        entries = entries
            .map((item) => {...item, 'chatId': 'library'})
            .toList();
      } else {
        entries.removeWhere((e) => path.endsWith('/${e['id']}/remove'));
      }
      return http.Response('', 204);
    });
    final prefs = await SharedPreferences.getInstance();
    Widget app() => MaterialApp(
      home: VideoLibrary(
        origin: Uri.parse('https://example.org'),
        client: client,
        prefs: prefs,
        onAbout: () {},
        onConnect: () {},
        toggleTheme: () {},
        updateAvailable: false,
      ),
    );
    await t.pumpWidget(
      pair
          ? Row(
              textDirection: TextDirection.ltr,
              children: [
                Expanded(child: app()),
                Expanded(child: app()),
              ],
            )
          : app(),
    );
    await t.pumpAndSettle();
    await t.tap(find.text('Курс').first);
    await t.pumpAndSettle();
    if (pair) await t.tap(find.text('Курс').last);
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, Finder f) async {
    await t.tap(f);
    await t.pumpAndSettle();
  }

  Future<void> menu(WidgetTester t, String label, String action) async {
    await tap(t, find.byTooltip(label));
    await tap(t, find.text(action));
    expect(find.text('$action?'), findsOneWidget);
  }

  testWidgets(
    'Only user chats are shown and removed content stays accessible',
    (t) async {
      rooms = [
        room,
        {...home, 'title': 'Скрытый', 'folder': 'Служебное'},
      ];
      await start(t);
      expect(find.text('Служебное'), findsNothing);
      await t.enterText(find.byType(TextField).first, 'скрытый');
      await t.pumpAndSettle();
      expect(find.text('Скрытый'), findsNothing);
      await t.enterText(find.byType(TextField).first, '');
      await t.pumpAndSettle();
      await tap(t, find.text('Курс'));
      await menu(t, 'Меню чата', 'Удалить чат');
      expect(find.textContaining('Скрытый'), findsNothing);
      await tap(t, find.text('Удалить чат'));
      await tap(t, find.text('Настройки'));
      await tap(t, find.text('Материалы без чата'));
      expect(find.text('Итоги'), findsOneWidget);
      expect(find.text('Звук'), findsOneWidget);
      expect(find.byTooltip('Меню чата'), findsNothing);
      expect(find.text('Добавить'), findsNothing);
      entries = [];
      await t.pump(const Duration(seconds: 8));
      await t.pumpAndSettle();
      expect(find.text('Материалы без чата'), findsNothing);
      expect(find.text('Создать чат'), findsOneWidget);
    },
  );

  Future<void> tick(WidgetTester t) async {
    await t.pump(const Duration(seconds: 8));
    await t.pumpAndSettle();
  }

  testWidgets('Cancel or delete one post and one audio recording', (t) async {
    await start(t);
    await menu(t, 'Меню поста', 'Удалить пост');
    await tap(t, find.text('Отмена'));
    expect(writes, isEmpty);
    await menu(t, 'Меню поста', 'Удалить пост');
    await tap(t, find.text('Удалить пост'));
    expect(find.text('Итоги'), findsNothing);
    expect(find.text('Звук'), findsOneWidget);
    await menu(t, 'Меню записи', 'Удалить запись');
    await tap(t, find.text('Удалить запись'));
    expect(find.textContaining('Здесь пока нет записей'), findsOneWidget);
    expect(writes.map((w) => w.url.path), [
      '/api/v1/chats/one/materials/posts/p/remove',
      '/api/v1/chats/one/materials/videos/a/remove',
    ]);
    expect(
      (await SharedPreferences.getInstance()).getStringList('plannedVideos'),
      ['other'],
    );
  });

  testWidgets(
    'Clear sends full snapshot despite search and refuses stale confirmation',
    (t) async {
      await start(t);
      await t.enterText(find.byType(TextField), 'Звук');
      await t.pump();
      await menu(t, 'Меню чата', 'Очистить чат');
      expect(find.textContaining('материалов — 2'), findsOneWidget);
      conflict = true;
      await tap(t, find.text('Очистить чат'));
      expect(find.textContaining('Содержимое чата изменилось'), findsOneWidget);
      expect(find.text('Звук'), findsWidgets);
      expect(jsonDecode(writes.single.body), {
        'posts': ['p'],
        'videos': ['a'],
      });
      conflict = false;
      await menu(t, 'Меню чата', 'Очистить чат');
      await tap(t, find.text('Очистить чат'));
      expect(find.text('Курс'), findsOneWidget);
      expect(find.textContaining('Здесь пока нет записей'), findsOneWidget);
      await menu(t, 'Меню чата', 'Удалить чат');
      await tap(t, find.text('Удалить чат'));
      expect(find.text('Курс'), findsNothing);
      expect(find.text('Медиатека'), findsNothing);
      await tap(t, find.text('Настройки'));
      expect(find.text('Материалы без чата'), findsNothing);
    },
  );

  testWidgets(
    'Remote edits, network loss and resume preserve query and last good feed',
    (t) async {
      await start(t);
      await t.enterText(find.byType(TextField), 'Итог');
      entries = [
        {...post, 'title': 'Итоги недели'},
      ];
      rooms = [
        {...room, 'title': 'Уроки'},
        home,
      ];
      await tick(t);
      expect(find.text('Итог'), findsOneWidget);
      expect(find.text('Итоги недели'), findsOneWidget);
      expect(find.text('Уроки'), findsOneWidget);
      offline = true;
      await tick(t);
      expect(find.text('Итоги недели'), findsOneWidget);
      offline = false;
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      final before = calls;
      rooms = [home];
      entries = [];
      await tick(t);
      expect(calls, before);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      expect(find.text('Медиатека'), findsNothing);
      expect(find.text('Создать чат'), findsOneWidget);
      expect(find.text('Итоги недели'), findsNothing);
      expect(writes, isEmpty);
    },
  );

  testWidgets(
    'A slow poll cannot restore a deleted item or overlap another poll',
    (t) async {
      await start(t);
      gate = Completer<void>();
      await tick(t);
      final before = calls;
      await tick(t);
      expect(calls, before);
      await menu(t, 'Меню поста', 'Удалить пост');
      await tap(t, find.text('Удалить пост'));
      gate!.complete();
      await t.pumpAndSettle();
      expect(find.text('Итоги'), findsNothing);
      expect(find.text('Звук'), findsOneWidget);
    },
  );

  testWidgets(
    'Two clients see a removal without navigating or manually refreshing',
    (t) async {
      await start(t, pair: true);
      expect(find.text('Итоги'), findsNWidgets(2));
      await tap(t, find.byTooltip('Меню поста').first);
      await tap(t, find.text('Удалить пост'));
      await tap(t, find.text('Удалить пост'));
      expect(find.text('Итоги'), findsOneWidget);
      await tick(t);
      expect(find.text('Итоги'), findsNothing);
      expect(find.text('Звук'), findsNWidgets(2));
      expect(writes, hasLength(1));
      entries.add({...post, 'id': 'p2', 'title': 'Новый пост'});
      await tick(t);
      expect(find.text('Новый пост'), findsNWidgets(2));
      await tap(t, find.byTooltip('Меню чата').last);
      await tap(t, find.text('Очистить чат'));
      await tap(t, find.text('Очистить чат'));
      await tick(t);
      expect(find.textContaining('Здесь пока нет записей'), findsNWidgets(2));
      expect(find.text('Курс'), findsNWidgets(2));
    },
  );
}
