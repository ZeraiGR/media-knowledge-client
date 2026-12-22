import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:media_knowledge/library.dart';
import 'package:media_knowledge/learning_plan.dart';
import 'package:media_knowledge/library_api.dart' show LibraryApi;
import 'package:media_knowledge/record_links.dart';
import 'package:media_knowledge/invitations.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_knowledge/s3_player.dart';
import 'package:media_knowledge/record_timeline.dart';
import 'package:media_knowledge/fragment_editor.dart';
import 'package:media_knowledge/design.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

class _TestPlayer extends VideoPlayerPlatform {
  Duration position = Duration.zero;
  bool playing = false;
  bool failSeek = false;
  late StreamController<VideoEvent> events;
  int nextId = 0;
  final streams = <int, StreamController<VideoEvent>>{};

  @override
  Future<void> init() async {}
  @override
  Future<int> createWithOptions(VideoCreationOptions options) async {
    position = Duration.zero;
    return ++nextId;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) {
    events = StreamController<VideoEvent>(onCancel: () async {});
    events.add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        duration: const Duration(seconds: 190),
        size: const Size(1280, 720),
      ),
    );
    streams[playerId] = events;
    return events.stream;
  }

  @override
  Widget buildViewWithOptions(VideoViewOptions options) => const SizedBox();
  @override
  Future<void> setVolume(int playerId, double volume) async {}
  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {
    rate = speed;
  }

  double rate = 1;
  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> play(int playerId) async => playing = true;
  @override
  Future<void> pause(int playerId) async => playing = false;
  @override
  Future<void> seekTo(int playerId, Duration target) async {
    if (failSeek) throw PlatformException(code: 'offline');
    position = target;
  }

  @override
  Future<Duration> getPosition(int playerId) async => position;
  @override
  Future<void> dispose(int playerId) async {
    streams.remove(playerId)?.close();
  }
}

void main() {
  const id = '78563dc4-c86c-4321-9657-7ac7a0945f75';
  const base = 'https://storage.yandexcloud.net/example/infra-probe/$id.bin';
  final signed = '$base?X-Amz-Signature=${'a' * 64}&X-Amz-Expires=120';

  late _TestPlayer player;
  setUp(() {
    final previous = VideoPlayerPlatform.instance;
    addTearDown(() => VideoPlayerPlatform.instance = previous);
    player = _TestPlayer();
    VideoPlayerPlatform.instance = player;
    SharedPreferences.setMockInitialValues({});
  });

  SessionClip localClip(
    String id,
    int start,
    int end, {
    String format = 'mp4',
  }) => SessionClip(
    id,
    RecordLink(id, start: start, end: end),
    id,
    () => throw StateError('unexpected network'),
    format: format,
    localFile: File('test.$format'),
  );
  Future<void> startLesson(WidgetTester t, List<SessionClip> items) async {
    await t.pumpWidget(
      MaterialApp(
        home: CollectionPlayer(title: 'Урок', items: items),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 200));
  }

  Future<void> reach(WidgetTester t, int ms) async {
    player.position = Duration(milliseconds: ms);
    await t.pump(const Duration(milliseconds: 300));
    await t.pump();
    await t.pump(const Duration(milliseconds: 200));
  }

  testWidgets(
    'Practice keeps mirror speed and fullscreen while changing clips',
    (t) async {
      await startLesson(t, [
        localClip('A', 3000, 6000),
        localClip('B', 8000, 16000),
      ]);
      await t.tap(find.byTooltip('Скорость занятия'));
      await t.pumpAndSettle();
      await t.tap(find.text('0,75×'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('Отразить видео'));
      await t.tap(find.byTooltip('На весь экран'));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('practice-surface')));
      await t.pump();
      expect(find.byTooltip('Убрать отражение'), findsNothing);
      await t.tap(find.byKey(const ValueKey('practice-surface')));
      await t.pump();
      player.rate = 1;
      await reach(t, 6100);
      expect(player.rate, 0.75);
      expect(find.byTooltip('Убрать отражение'), findsOneWidget);
      expect(find.byTooltip('Выйти из полноэкранного режима'), findsOneWidget);
      await t.binding.handlePopRoute();
      await t.pump();
      expect(find.byTooltip('На весь экран'), findsOneWidget);
    },
  );

  testWidgets(
    'Narrow practice layout fits the title and keeps pause when the sheet closes',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 690);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      const title = 'Поворот в паре и смена направления';
      await startLesson(t, [localClip(title, 3000, 6000)]);
      expect(t.getSize(find.text(title)).width, greaterThan(180));
      await t.tap(find.byTooltip('Пауза'));
      await t.pump();
      await t.tap(find.text('Повторы'));
      await t.pumpAndSettle();
      await t.tap(find.text('3'));
      await t.pumpAndSettle();
      await t.tap(find.byTooltip('Закрыть'));
      await t.pumpAndSettle();
      expect(player.playing, isFalse);
      expect(find.text('Проход 1 из 3'), findsNothing);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'Finishing offline keeps the primary button fixed while grading on a narrow phone',
    (t) async {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 690);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      const key = 'video:part';
      final plan = LearningPlan(
        LibraryApi(
          Uri.https('example.org'),
          MockClient((_) async => http.Response('', 503)),
        ),
        await SharedPreferences.getInstance(),
      );
      plan.clips[key] = {
        'ms': 3000,
        'end': 6000,
        'name': 'Поворот',
        'id': 'part',
        'tab': 2,
      };
      addTearDown(plan.dispose);
      await t.pumpWidget(
        MaterialApp(
          theme: mediaTheme(Brightness.dark),
          home: CollectionPlayer(
            title: 'Свет и звук',
            items: [localClip(key, 3000, 6000)],
            plan: plan,
          ),
        ),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));
      await reach(t, 6100);
      await t.pumpAndSettle();
      expect(plan.history, isEmpty);
      final done = find.text('Готово');
      final before = t.getCenter(done);
      await t.tap(find.text('Повторить'));
      await t.pumpAndSettle();
      expect(plan.today, [key]);
      expect(find.textContaining('Ждём синхронизации'), findsOneWidget);
      expect(t.getCenter(done), before);
      await t.tap(find.text('Освоено'));
      await t.pumpAndSettle();
      expect(plan.today, isEmpty);
      expect(plan.history.keys, [key]);
      expect(t.getCenter(done), before);
      expect(t.takeException(), isNull);
    },
  );

  for (final cancel in [false, true]) {
    testWidgets('Three passes and a five second break, cancel=$cancel', (
      t,
    ) async {
      await startLesson(t, [
        localClip('A', 3000, 6000),
        localClip('B', 8000, 16000),
      ]);
      await t.tap(find.byTooltip('Повторы фрагмента'));
      await t.pumpAndSettle();
      expect(player.playing, isFalse);
      for (final choice in ['3', '5 с', 'Применить']) {
        await t.tap(find.text(choice));
        await t.pumpAndSettle();
      }
      expect(player.playing, isTrue);
      for (var i = 1; i <= 2; i++) {
        await reach(t, 6100);
        expect(player.playing, isFalse);
        expect(find.text('Повтор через 5 с'), findsOneWidget);
        if (cancel) {
          await t.tap(find.text('Отменить повтор'));
          await t.pump(const Duration(seconds: 6));
          expect(player.playing, isFalse);
          expect(find.text('Отменить повтор'), findsNothing);
          return;
        }
        await t.pump(const Duration(seconds: 5));
        await t.pump();
        expect(player.position.inMilliseconds, 3000);
        expect(player.playing, isTrue);
      }
      await reach(t, 6100);
      expect(player.position.inMilliseconds, 8000);
    });
  }

  testWidgets(
    'A video and audio collection crosses a clip boundary once and ends at EOF',
    (t) async {
      await startLesson(t, [
        localClip('Видео', 3000, 6000),
        localClip('Звук', 8000, 190000, format: 'mp3'),
      ]);
      expect(player.position.inMilliseconds, 3000);
      expect(player.playing, isTrue);
      await reach(t, 6100);
      expect(find.text('Фрагмент 2 из 2'), findsOneWidget);
      expect(player.position.inMilliseconds, 8000);
      expect(player.playing, isTrue);
      player.events.add(VideoEvent(eventType: VideoEventType.completed));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text('Занятие завершено'), findsOneWidget);
      expect(player.playing, isFalse);
      await t.tap(find.byTooltip('Начать сначала'));
      await t.pump();
      await t.pump();
      expect(player.position.inMilliseconds, 3000);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'Pause does not advance, manual navigation starts from clip bounds',
    (t) async {
      await startLesson(t, [
        localClip('A', 3000, 6000),
        localClip('B', 8000, 16000),
      ]);
      await t.tap(find.byTooltip('Пауза'));
      await t.pump();
      await reach(t, 6500);
      expect(find.text('Фрагмент 1 из 2'), findsOneWidget);
      await t.tap(find.byTooltip('Следующий фрагмент'));
      await t.pump();
      await t.pump();
      expect(player.position.inMilliseconds, 8000);
      await t.tap(find.byTooltip('Предыдущий фрагмент'));
      await t.pump();
      await t.pump();
      expect(player.position.inMilliseconds, 3000);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'Resume starts from the saved clip and completion clears that step',
    (t) async {
      final events = <String>[];
      await t.pumpWidget(
        MaterialApp(
          home: CollectionPlayer(
            title: 'Занятие',
            items: [localClip('A', 3000, 6000), localClip('B', 8000, 16000)],
            startIndex: 1,
            onStep: events.add,
          ),
        ),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 200));
      expect(player.position.inMilliseconds, 8000);
      expect(events, ['B']);
      await reach(t, 16200);
      expect(events, ['B', '']);
      await t.pumpWidget(const SizedBox.shrink());
    },
  );

  for (final size in [1, 2]) {
    testWidgets(
      'Repeat whole collection of $size and stop after disabling it',
      (t) async {
        t.view.physicalSize = const Size(320, 680);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        final steps = <String>[];
        await t.pumpWidget(
          MaterialApp(
            home: CollectionPlayer(
              title: 'Урок',
              items: [
                localClip('A', 3000, 6000),
                if (size == 2) localClip('B', 8000, 16000, format: 'mp3'),
              ],
              onStep: steps.add,
            ),
          ),
        );
        await t.pump();
        await t.pump(const Duration(milliseconds: 200));
        await t.tap(find.byTooltip('Повторять занятие по кругу'));
        await t.pump();
        await reach(t, 6100);
        if (size == 2) await reach(t, 16100);
        expect(steps, ['A', if (size == 2) 'B', 'A']);
        expect(player.position.inMilliseconds, 3000);
        expect(player.playing, isTrue);
        await t.tap(find.byTooltip('Пауза'));
        await t.pump();
        await t.tap(find.byTooltip('Выключить повтор занятия'));
        await t.pump();
        expect(player.playing, isFalse);
        expect(player.position.inMilliseconds, 3000);
        await t.tap(find.byTooltip('Воспроизвести'));
        await t.pump();
        await reach(t, 6100);
        if (size == 2) await reach(t, 16100);
        expect(find.text('Занятие завершено'), findsOneWidget);
        expect(steps.last, isEmpty);
        expect(player.playing, isFalse);
        await t.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final global in [false, true]) {
    testWidgets(
      global
          ? 'Search across folders opens the exact cue and returns to updated results'
          : 'A chat subtitle hit opens the exact cue before the saved position',
      (tester) async {
        final mobile = defaultTargetPlatform == TargetPlatform.android;
        tester.view.physicalSize = mobile
            ? const Size(390, 844)
            : const Size(1440, 910);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final id = 'c' * 32;
        final otherId = 'd' * 32;
        final url =
            'https://storage.yandexcloud.net/example/videos/$id.mp4?X-Amz-Signature=${'b' * 64}';
        SharedPreferences.setMockInitialValues({
          'workspace.account.https://example.org': jsonEncode({
            'role': 'owner',
            'login': 'owner@example.org',
            'id': '00000000-0000-0000-0000-000000000001',
          }),
          'video.transcript.$id': [
            jsonEncode({'ms': 12450, 'name': 'Жёсткий свет'}),
          ],
          'video.transcript.$otherId': [
            jsonEncode({'ms': 35600, 'name': 'Жёсткий свет из другого чата'}),
          ],
        });
        var revision = 1;
        final prefs = await SharedPreferences.getInstance();
        http.Response json(Object v) =>
            http.Response.bytes(utf8.encode(jsonEncode(v)), 200);
        final client = MockClient((req) async {
          if (req.url.path.endsWith('/chats')) {
            return json([
              {'id': 'one', 'title': 'Курс фотографии', 'folder': 'Обучение'},
              {'id': 'two', 'title': 'Практика', 'folder': 'Работа'},
            ]);
          }
          if (req.url.path.endsWith('/videos')) {
            return json([
              {
                'id': id,
                'chatId': 'one',
                'title': 'Введение',
                'bytes': 120,
                'transcriptVersion': revision,
              },
              {'id': otherId, 'chatId': 'two', 'title': 'Другой', 'bytes': 100},
            ]);
          }
          if (req.url.path.endsWith('/transcript')) {
            if (req.method == 'POST') return json({'version': 1});
            return json({
              'version': revision,
              'items': [
                {'ms': 12450, 'name': 'Жёсткий свет сбоку'},
              ],
            });
          }
          if (req.url.path.endsWith('/position')) {
            return json({'version': 2, 'ms': 89000, 'op': 'a' * 32});
          }
          if (req.url.path.endsWith('/annotations')) {
            return json({'version': 0, 'items': []});
          }
          if (req.url.path.endsWith('/play')) {
            return json({
              'url': req.url.path.contains(otherId)
                  ? url.replaceFirst(id, otherId)
                  : url,
            });
          }
          return http.Response('', 404);
        });
        await tester.pumpWidget(
          MaterialApp(
            theme: mediaTheme(Brightness.light),
            home: VideoLibrary(
              origin: Uri.parse('https://example.org'),
              client: client,
              prefs: prefs,
              onConnect: () {},
              onAbout: () {},
              toggleTheme: () {},
              updateAvailable: false,
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (global && !mobile) {
          if (defaultTargetPlatform == TargetPlatform.windows) {
            await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
            await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
            await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
            await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
            await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
          } else {
            await tester.tap(find.byTooltip('Поиск по всем чатам'));
          }
          await tester.pumpAndSettle();
          expect(
            tester
                .widget<TextField>(find.byType(TextField))
                .focusNode!
                .hasFocus,
            isTrue,
          );
        }
        if (mobile && !global) {
          await tester.tap(find.text('Курс фотографии').first);
          await tester.pumpAndSettle();
        }
        await tester.enterText(find.byType(TextField).last, '  ЖЕСТКИЙ  свет ');
        await tester.pumpAndSettle();
        expect(
          find.text('Жёсткий свет из другого чата'),
          global ? findsOneWidget : findsNothing,
        );
        expect(
          find.textContaining(
            global
                ? 'Курс фотографии · Введение · 0:12,45'
                : 'Транскрипция · Введение',
          ),
          findsOneWidget,
        );
        if (global) {
          expect(find.text('Практика · Другой · 0:35,6'), findsOneWidget);
        }
        expect(find.text('Жёсткий свет'), findsOneWidget);
        // A correction on another device should update the open search in place.
        revision++;
        await tester.pump(const Duration(seconds: 8));
        await tester.pumpAndSettle();
        expect(find.text('Жёсткий свет'), findsNothing);
        await tester.tap(find.text('Жёсткий свет сбоку'));
        await tester.pumpAndSettle();
        expect(player.position, const Duration(milliseconds: 12450));
        expect(player.playing, isTrue);
        if (global) {
          await tester.tap(find.byTooltip('Закрыть').first);
          await tester.pumpAndSettle();
          expect(find.byType(S3Player), findsNothing);
          expect(find.text('Жёсткий свет сбоку'), findsOneWidget);
          expect(find.text('Практика · Другой · 0:35,6'), findsOneWidget);
          await tester.tap(find.text('Жёсткий свет из другого чата'));
          await tester.pumpAndSettle();
          expect(
            tester.widget<S3Player>(find.byType(S3Player)).videoId,
            otherId,
          );
          expect(player.position, const Duration(milliseconds: 35600));
          await tester.tap(find.byTooltip('Закрыть').first);
          await tester.pumpAndSettle();
          await tester.tap(find.byTooltip('Очистить поиск'));
          await tester.pumpAndSettle();
          expect(find.text('Жёсткий свет сбоку'), findsNothing);
        }
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.macOS,
        TargetPlatform.windows,
      }),
    );
  }
  testWidgets(
    'desktop keeps a single player across drag, keyboard and window changes',
    (tester) async {
      final platform = defaultTargetPlatform;
      final modifierKey = platform == TargetPlatform.windows
          ? LogicalKeyboardKey.controlLeft
          : LogicalKeyboardKey.metaLeft;
      tester.view.physicalSize = const Size(1440, 910);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final videoId = 'c' * 32;
      final signature = 'b' * 64;
      final url =
          'https://storage.yandexcloud.net/example/videos/$videoId.mp4?X-Amz-Signature=$signature';
      SharedPreferences.setMockInitialValues({
        'video.positionMs.$videoId.mp4': 110000,
      });
      final prefs = await SharedPreferences.getInstance();
      int? sentMs;
      http.Response json(Object v) =>
          http.Response.bytes(utf8.encode(jsonEncode(v)), 200);
      final client = MockClient((req) async {
        if (req.url.path.endsWith('/chats')) {
          return json([
            {'id': 'photo', 'title': 'Курс фотографии', 'folder': 'Обучение'},
            {'id': 'other', 'title': 'Звук и ритм', 'folder': 'Обучение'},
          ]);
        }
        if (req.url.path.endsWith('/position')) {
          if (req.method == 'GET') {
            return json({'version': 2, 'ms': 89000, 'op': 'a' * 32});
          }
          final body = jsonDecode(utf8.decode(req.bodyBytes));
          if (body['version'] == 0) {
            return http.Response(
              jsonEncode({'version': 2, 'ms': 89000, 'op': 'a' * 32}),
              409,
            );
          }
          sentMs = body['ms'];
          return json({...body as Map, 'version': body['version'] + 1});
        }
        if (req.url.path.endsWith('/annotations')) {
          return json({'version': 0, 'items': []});
        }
        if (req.url.path.endsWith('/videos')) {
          return json([
            {
              'id': videoId,
              'chatId': 'photo',
              'title': 'Мягкий и жёсткий свет',
              'description': 'Урок о свете',
              'bytes': 123,
            },
          ]);
        }
        return json({'url': url});
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: mediaTheme(Brightness.light),
          home: VideoLibrary(
            origin: Uri.parse('https://example.org'),
            client: client,
            prefs: prefs,
            onConnect: () {},
            onAbout: () {},
            toggleTheme: () {},
            updateAvailable: false,
            version: '0.1.9',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Курс фотографии'), findsNWidgets(2));
      await tester.tap(find.text('В план'));
      await tester.pumpAndSettle();
      expect(prefs.getStringList('plannedVideos'), [videoId]);
      await tester.tap(find.text('Мой план'));
      await tester.pumpAndSettle();
      expect(find.text('Открыть материал'), findsOneWidget);
      await tester.tap(find.text('Отметить пройденным'));
      await tester.pumpAndSettle();
      expect(prefs.getStringList('plannedVideos'), isEmpty);
      await tester.tap(find.text('Пройденные'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('На повторение'));
      await tester.pumpAndSettle();
      expect(prefs.getStringList('plannedVideos'), [videoId]);
      await tester.tap(find.text('Обучение').first);
      await tester.pumpAndSettle();
      await tester.timedDrag(
        find.text('Звук и ритм'),
        const Offset(0, -63),
        const Duration(milliseconds: 600),
      );
      await tester.pumpAndSettle();
      expect(prefs.getStringList('chatOrder'), ['other', 'photo']);
      await tester.tap(find.text('Звук и ритм'));
      await tester.pumpAndSettle();
      expect(find.text('В этом чате пока нет записей'), findsOneWidget);
      await tester.tap(find.text('Курс фотографии'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(VideoCover));
      await tester.pumpAndSettle();
      expect(find.text('01:29'), findsOneWidget);
      final original = player.events;
      final dock = find.byType(S3Player);
      double width() => tester.getSize(dock).width;
      expect(width(), closeTo(520, 1));
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump();
      expect(player.playing, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(player.position, const Duration(seconds: 99));
      expect(sentMs, 99000);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.pumpAndSettle();
      expect(width(), 1440);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(width(), closeTo(520, 1));
      final handle = find.byKey(const ValueKey('resize-player'));
      await tester.drag(handle, const Offset(-180, 0));
      await tester.pumpAndSettle();
      expect(width(), greaterThan(620));
      await tester.sendKeyEvent(LogicalKeyboardKey.home);
      await tester.pumpAndSettle();
      expect(width(), closeTo(360, 1));
      await tester.sendKeyEvent(LogicalKeyboardKey.end);
      await tester.pumpAndSettle();
      expect(width(), closeTo(1068, 1));
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(prefs.getDouble('playerPanelWidth'), 520);
      tester.view.physicalSize = const Size(760, 540);
      await tester.pumpAndSettle();
      expect(width(), closeTo(450, 1));
      expect(player.events, same(original));
      await tester.tap(find.byTooltip('Закрыть'));
      await tester.pumpAndSettle();
      expect(dock, findsNothing);
      await tester.sendKeyDownEvent(modifierKey);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(modifierKey);
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
        isTrue,
      );
      await tester.enterText(find.byType(TextField), 'Другое');
      await tester.pumpAndSettle();
      expect(find.text('Записи не найдены'), findsOneWidget);
      await tester.sendKeyDownEvent(modifierKey);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyO);
      await tester.sendKeyUpEvent(modifierKey);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(Dialog, 'Добавить запись'), findsOneWidget);
      await tester.tap(find.byTooltip('Назад'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byTooltip(
          platform == TargetPlatform.windows
              ? 'Настройки  Ctrl+,'
              : 'Настройки  ⌘,',
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Папки'));
      await tester.pumpAndSettle();
      expect(find.byType(ReorderableListView), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.macOS,
      TargetPlatform.windows,
    }),
  );

  testWidgets(
    'a chat recording restores its position and accepts a timed note on a small phone',
    (tester) async {
      tester.view.physicalSize = const Size(320, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final videoId = 'a' * 32;
      final url =
          'https://storage.yandexcloud.net/example/videos/$videoId.mp4?X-Amz-Signature=${'b' * 64}';
      SharedPreferences.setMockInitialValues({
        'video.positionMs.$videoId.mp4': 89000,
      });
      await tester.pumpWidget(
        MaterialApp(
          home: S3Player(videoId: videoId, requestLink: () async => url),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('01:29'), findsOneWidget);
      expect(player.playing, isFalse);
      await tester.tap(find.byTooltip('Добавить'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Деталь урока');
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(find.text('Деталь урока'), findsOneWidget);
      expect(find.text('1:29'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('A revoked chat removes the active reader player', (
    tester,
  ) async {
    const server = 'https://demo.tail.ts.net';
    final chat = 'a' * 32;
    final id = 'b' * 32;
    final url =
        'https://storage.yandexcloud.net/example/videos/$id.mp4?X-Amz-Signature=${'b' * 64}';
    var allowed = true;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('reader.lastServer', server);
    final client = MockClient((request) async {
      final path = request.url.path;
      const base = '/api/v1/reader/chats';
      if (path == base) {
        return http.Response(
          jsonEncode(
            allowed
                ? [
                    {'chatId': chat, 'title': 'Class', 'grantId': 'first'},
                  ]
                : [],
          ),
          200,
        );
      }
      if (path == '$base/$chat') {
        return http.Response(
          jsonEncode({
            'title': 'Class',
            'grantId': 'first',
            'videos': [
              {'id': id, 'title': 'Lesson', 'description': '', 'format': 'mp4'},
            ],
            'posts': [],
          }),
          200,
        );
      }
      if (path == '/api/v1/reader/grants/first/videos/$id/position') {
        return http.Response('{"version":0,"ms":0,"op":""}', 200);
      }
      if (path == '/api/v1/reader/grants/first/videos/$id/annotations') {
        return http.Response(
          jsonEncode({
            'version': 1,
            'items': [
              {'id': 'a' * 32, 'tab': 0, 'name': 'My private note', 'ms': 2000},
            ],
          }),
          200,
        );
      }
      if (path == '$base/$chat/videos/$id/play') {
        return http.Response(jsonEncode({'url': url}), 200);
      }
      return http.Response('', 403);
    });
    await tester.pumpWidget(MaterialApp(home: ReaderAccess(client, prefs)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Class'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Lesson'));
    await tester.pumpAndSettle();
    expect(player.playing, isTrue);
    expect(find.byType(S3Player), findsOneWidget);
    expect(find.text('My private note'), findsOneWidget);
    expect(find.byTooltip('Действия с записью'), findsNothing);
    await tester.tap(find.byTooltip('Добавить'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    allowed = false;
    await tester.pump(const Duration(seconds: 16));
    await tester.pumpAndSettle();
    expect(find.byType(S3Player), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(find.text('Доступ к чату закрыт.'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Reader playback ignores and preserves the owner position', (
    tester,
  ) async {
    final id = 'a' * 32;
    final key = 'video.positionMs.$id.mp4';
    SharedPreferences.setMockInitialValues({key: 89000});
    final url =
        'https://storage.yandexcloud.net/example/videos/$id.mp4?X-Amz-Signature=${'b' * 64}';
    await tester.pumpWidget(
      MaterialApp(
        home: S3Player(
          readOnly: true,
          videoId: id,
          requestLink: () async => url,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(player.position, Duration.zero);
    expect(player.playing, isTrue);
    expect(find.byTooltip('Добавить'), findsNothing);
    player.position = const Duration(seconds: 8);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    expect((await SharedPreferences.getInstance()).getInt(key), 89000);
  });

  testWidgets(
    'A downloaded recording opens without a signed URL and resumes at its original position',
    (tester) async {
      final videoId = 'a' * 32;
      SharedPreferences.setMockInitialValues({
        'video.positionMs.$videoId.mp4': 89000,
      });
      var signed = false;
      await tester.pumpWidget(
        MaterialApp(
          home: S3Player(
            videoId: videoId,
            localFile: File('/tmp/$videoId.mp4'),
            requestLink: () async {
              signed = true;
              throw const SocketException('offline');
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(signed, isFalse);
      expect(find.text('01:29'), findsOneWidget);
      expect(player.position, const Duration(seconds: 89));
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'full screen preserves one stream, position and pause across rotation and back',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final videoId = 'c' * 32;
      final url =
          'https://storage.yandexcloud.net/example/videos/$videoId.mp4?X-Amz-Signature=${'b' * 64}';
      SharedPreferences.setMockInitialValues({
        'video.positionMs.$videoId.mp4': 89000,
      });
      var requests = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: S3Player(
            videoId: videoId,
            requestLink: () async {
              requests++;
              return url;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(String label) async {
        await tester.tap(find.byTooltip(label));
        await tester.pumpAndSettle();
      }

      await tap('На весь экран');
      expect(find.byTooltip('Добавить'), findsNothing);
      tester.view.physicalSize = const Size(844, 390);
      await tester.pumpAndSettle();
      expect(player.position.inSeconds, 89);
      expect(player.playing, isFalse);
      await tap('Вперёд на 10 секунд');
      expect(player.position.inSeconds, 99);
      await tap('Назад на 10 секунд');
      expect(player.position.inSeconds, 89);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byTooltip('На весь экран'), findsOneWidget);
      await tap('Воспроизвести');
      await tap('На весь экран');
      await tap('Свернуть');
      expect(player.playing, isTrue);
      expect(requests, 1);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('tapping empty video toggles controls without changing playback', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final id = 'a' * 32;
    final url =
        'https://storage.yandexcloud.net/example/videos/$id.mp4?X-Amz-Signature=${'b' * 64}';
    await tester.pumpWidget(
      MaterialApp(
        home: S3Player(videoId: id, requestLink: () async => url),
      ),
    );
    await tester.pumpAndSettle();
    final slider = find.byType(Slider);
    final blank =
        tester.getTopLeft(find.byType(VideoPlayer)) + const Offset(50, 60);
    await tester.tapAt(blank);
    await tester.pump();
    expect(slider, findsNothing);
    await tester.tapAt(blank);
    await tester.pump();
    await tester.tap(find.byTooltip('На весь экран'));
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(844, 390);
    await tester.pumpAndSettle();
    const point = Offset(160, 150);
    await tester.tapAt(point);
    await tester.pump();
    expect(find.byTooltip('Свернуть'), findsNothing);
    expect(slider, findsNothing);
    expect(player.playing, isTrue);
    await tester.tapAt(point);
    await tester.pump();
    expect(find.byTooltip('Свернуть'), findsOneWidget);
    await tester.tap(find.byTooltip('Вперёд на 10 секунд'));
    await tester.pumpAndSettle();
    expect(player.position.inSeconds, 10);
    expect(slider, findsOneWidget);
    await tester.drag(slider, const Offset(80, 0));
    await tester.pumpAndSettle();
    final afterSeek = player.position;
    expect(afterSeek.inSeconds, greaterThan(10));
    expect(slider, findsOneWidget);
    await tester.pump(const Duration(seconds: 3));
    expect(slider, findsNothing);
    await tester.tapAt(point);
    await tester.pump();
    await tester.tap(find.byTooltip('Пауза'));
    await tester.pumpAndSettle();
    expect(player.playing, isFalse);
    await tester.tapAt(point);
    await tester.pump();
    expect(slider, findsNothing);
    await tester.tapAt(point);
    await tester.pump(const Duration(seconds: 4));
    expect(slider, findsOneWidget);
    expect(player.playing, isFalse);
    expect(player.position, afterSeek);
    await tester.pumpWidget(const SizedBox());
  });

  for (final format in ['mp4', 'mp3']) {
    testWidgets(
      'repeat a $format clip, keep pause, cancel without seeking and stop at EOF',
      (tester) async {
        tester.view.physicalSize = const Size(320, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final id = 'c' * 32;
        final url =
            'https://storage.yandexcloud.net/example/videos/$id.$format?X-Amz-Signature=${'b' * 64}';
        SharedPreferences.setMockInitialValues({
          'video.annotations.$id': [
            jsonEncode({'ms': 3250, 'end': 8000, 'name': 'Шаг', 'tab': 2}),
            jsonEncode({
              'ms': 186000,
              'end': 190000,
              'name': 'Финал',
              'tab': 2,
            }),
          ],
        });
        await tester.pumpWidget(
          MaterialApp(
            theme: mediaTheme(Brightness.light),
            home: S3Player(
              videoId: id,
              format: format,
              requestLink: () async => url,
            ),
          ),
        );
        await tester.pumpAndSettle();
        Future<void> tap(Finder item) async {
          await tester.ensureVisible(item);
          await tester.pumpAndSettle();
          await tester.tap(item);
          await tester.pumpAndSettle();
        }

        Future<void> advance(int ms) async {
          player.position = Duration(milliseconds: ms);
          await tester.pump(const Duration(milliseconds: 200));
          await tester.pumpAndSettle();
        }

        Future<void> repeat(String title) async {
          await tap(find.byTooltip('Действия с фрагментом: $title'));
          await tap(find.text('Повторять по кругу'));
        }

        await tap(find.text('Фрагменты').last);
        await repeat('Шаг');
        expect(player.position.inMilliseconds, 3250);
        expect(player.playing, isTrue);
        await advance(8100);
        expect(player.position.inMilliseconds, 3250);
        await tap(find.byTooltip('Пауза'));
        expect(player.playing, isFalse);
        await tester.pump(const Duration(seconds: 1));
        expect(player.playing, isFalse);
        await tap(find.byTooltip('Воспроизвести'));
        await tap(find.byTooltip('На весь экран'));
        await advance(8020);
        expect(player.position.inMilliseconds, 3250);
        await advance(5450);
        await tap(find.byTooltip('Выключить повтор'));
        expect(player.position.inMilliseconds, 5450);
        await advance(8200);
        expect(player.position.inMilliseconds, 8200);
        expect(player.playing, isTrue);
        await tap(find.byTooltip('Свернуть'));
        await repeat('Финал');
        player.events.add(VideoEvent(eventType: VideoEventType.completed));
        await tester.pumpAndSettle();
        expect(player.position.inMilliseconds, 186000);
        expect(player.playing, isTrue);
        await tap(find.text('Шаг').last);
        expect(find.byTooltip('Выключить повтор'), findsNothing);
        await advance(8050);
        expect(player.position.inMilliseconds, 8000);
        expect(player.playing, isFalse);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  test('clip times include fractional seconds and hours', () {
    for (final ms in [0, 1, 123, 7400, 59999, 3600000, 6800800]) {
      expect(parseClipTime(clipTime(ms)), ms);
    }
    expect(parseClipTime('1:02.5'), 62500);
    expect(parseClipTime('1:60'), isNull);
    expect(parseClipTime('1:01:90'), isNull);
    expect(parseClipTime('-1'), isNull);
    expect(parseClipTime(''), isNull);
  });

  testWidgets(
    'edit and move a clip, keep draft and preview only the selected interval',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final videoId = 'a' * 32;
      final url =
          'https://storage.yandexcloud.net/example/videos/$videoId.mp4?X-Amz-Signature=${'b' * 64}';
      SharedPreferences.setMockInitialValues({
        'video.positionMs.$videoId.mp4': 89000,
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: mediaTheme(Brightness.light),
          home: S3Player(videoId: videoId, requestLink: () async => url),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(Finder f) async {
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      await tester.ensureVisible(find.textContaining('Фрагменты'));
      await tester.pumpAndSettle();
      await tap(find.textContaining('Фрагменты'));
      await tap(find.byTooltip('Добавить'));
      expect(find.text('Новый фрагмент'), findsOneWidget);
      final fields = find.byType(TextField);
      Future<void> fill(int index, String s) async {
        await tester.enterText(fields.at(index), s);
        await tester.pumpAndSettle();
      }

      await fill(0, '0:30');
      await fill(1, '0:20');
      expect(find.text('Конец должен быть позже начала.'), findsOneWidget);
      await fill(1, '1:10');
      await fill(2, 'Движение');
      final strip = find.byKey(const ValueKey('clip-strip'));
      final box = tester.getRect(strip);
      await tester.dragFrom(
        Offset(box.left + 20 + (box.width - 40) * 50 / 190, box.center.dy),
        const Offset(300, 0),
      );
      await tester.pumpAndSettle();
      expect(find.text('2:30'), findsOneWidget);
      expect(find.text('0:40'), findsOneWidget);
      await tester.drag(
        find.byKey(const ValueKey('clip-move')),
        const Offset(-350, 0),
      );
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(fields.first).controller!.text, '0:00');
      expect(tester.widget<TextField>(fields.at(1)).controller!.text, '0:40');
      await fill(0, '0:03');
      await fill(1, '0:08');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Закрыть без сохранения?'), findsOneWidget);
      await tap(find.text('Продолжить редактирование'));
      expect(find.text('Движение'), findsOneWidget);
      await tap(find.text('Просмотр'));
      expect(player.position.inSeconds, 3);
      expect(player.playing, isTrue);
      player.position = const Duration(milliseconds: 8100);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();
      expect(player.position.inMilliseconds, 8000);
      expect(player.playing, isFalse);
      await tap(find.text('Сохранить'));
      expect(player.position.inSeconds, 89);
      expect(find.text('0:03–0:08'), findsOneWidget);
      ChapterTrack track() =>
          SliderTheme.of(tester.element(find.byType(Slider))).trackShape!
              as ChapterTrack;
      expect(track().timeline.titleAt(4000), 'Движение');
      await tap(find.byTooltip('Действия с фрагментом: Движение'));
      await tap(find.text('Поделиться'));
      final fragmentUrl = 'mediaknowledge://video/$videoId?start=3000&end=8000';
      expect(find.text(fragmentUrl), findsNothing);
      expect(find.textContaining('Tailscale'), findsNothing);
      expect(find.byTooltip('Предпросмотр'), findsOneWidget);
      final messenger = tester.binding.defaultBinaryMessenger;
      String? copied, shared;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = call.arguments['text'];
        return null;
      });
      messenger.setMockMethodCallHandler(linkChannel, (call) async {
        if (call.method == 'share') shared = call.arguments;
        return null;
      });
      await tap(find.text('Копировать'));
      expect(copied, fragmentUrl);
      expect(find.text('Ссылка скопирована'), findsOneWidget);
      await tap(find.widgetWithText(FilledButton, 'Поделиться'));
      expect(shared, fragmentUrl);
      await tap(find.byTooltip('Закрыть').last);
      await tap(find.byTooltip('Действия с фрагментом: Движение'));
      await tap(find.text('Редактировать'));
      await fill(2, 'Не сохранять правки');
      await tap(find.byTooltip('Закрыть').last);
      await tap(find.text('Не сохранять'));
      expect(find.text('Движение'), findsOneWidget);
      await tap(find.byTooltip('Действия с фрагментом: Движение'));
      await tap(find.text('Удалить фрагмент'));
      expect(find.text('Удалить фрагмент?'), findsOneWidget);
      await tap(find.text('Отмена'));
      expect(track().timeline.titleAt(4000), 'Движение');
      await tap(find.byTooltip('На весь экран'));
      expect(track().timeline.titleAt(4000), 'Движение');
      await tap(find.byTooltip('Фрагменты'));
      await tap(find.text('Движение'));
      expect(player.position.inSeconds, 3);
      expect(player.playing, isTrue);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'a stream error refreshes once at the last frame, then awaits retry',
    (tester) async {
      var requests = 0;
      Future<String> link() async {
        requests++;
        return signed.replaceFirst('a' * 64, requests.toString() * 64);
      }

      await tester.pumpWidget(MaterialApp(home: S3Player(requestLink: link)));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Пауза'), findsOneWidget);
      player.position = const Duration(milliseconds: 18800);
      await tester.pump(const Duration(milliseconds: 100));
      player.position = const Duration(milliseconds: 19300);
      await tester.pump(const Duration(milliseconds: 100));
      player.events.addError(
        PlatformException(code: 'network', message: signed),
      );
      await tester.pumpAndSettle();
      expect(requests, 2);
      expect(player.position.inMilliseconds, 19300);
      expect(player.playing, isTrue);
      player.events.addError(
        PlatformException(code: 'network', message: signed),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('00:19'), findsOneWidget);
      expect(find.textContaining('X-Amz'), findsNothing);
      await tester.pump(const Duration(seconds: 30));
      expect(requests, 2);
      await tester.tap(find.text('Получить новую ссылку'));
      await tester.pumpAndSettle();
      expect(requests, 3);
      expect(player.position.inMilliseconds, 19300);
      expect(player.playing, isTrue);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('a renewed link cannot switch the video or unpause it', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      progressKey(probeUri(signed)!): 89000,
    });
    var requests = 0;
    Future<String> link() async =>
        ++requests == 2 ? signed.replaceFirst(id, '0' * 36) : signed;
    await tester.pumpWidget(MaterialApp(home: S3Player(requestLink: link)));
    await tester.pumpAndSettle();
    player.events.addError(PlatformException(code: 'expired', message: '403'));
    await tester.pumpAndSettle();
    expect(find.textContaining('01:29'), findsOneWidget);
    await tester.tap(find.text('Получить новую ссылку'));
    await tester.pumpAndSettle();
    expect(player.position.inMilliseconds, 89000);
    expect(player.playing, isFalse);
    expect(requests, 3);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a stall triggers recovery but deliberate pause does not', (
    tester,
  ) async {
    var requests = 0;
    Future<String> link() async => ++requests == 2 ? '' : signed;
    await tester.pumpWidget(MaterialApp(home: S3Player(requestLink: link)));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Пауза'), findsOneWidget);
    player.position = const Duration(seconds: 12);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(seconds: 13));
    await tester.pumpAndSettle();
    expect(requests, 2);
    expect(find.textContaining('00:12'), findsOneWidget);
    await tester.tap(find.text('Получить новую ссылку'));
    await tester.pumpAndSettle();
    expect(player.position.inSeconds, 12);
    await tester.tap(find.byTooltip('Пауза'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 30));
    expect(requests, 3);
    expect(player.playing, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'a failed manual seek keeps the target until a fresh link arrives',
    (tester) async {
      SharedPreferences.setMockInitialValues({
        progressKey(probeUri(signed)!): 89000,
      });
      await tester.pumpWidget(const MaterialApp(home: S3Player()));
      await tester.enterText(find.byType(TextField), signed);
      await tester.tap(find.text('Воспроизвести'));
      await tester.pumpAndSettle();
      player.failSeek = true;
      tester.widget<Slider>(find.byType(Slider)).onChangeEnd!(165000);
      await tester.pumpAndSettle();
      expect(find.textContaining('02:45'), findsOneWidget);
      player.failSeek = false;
      await tester.enterText(
        find.byType(TextField),
        signed.replaceFirst('a' * 64, 'b' * 64),
      );
      await tester.tap(find.text('Воспроизвести'));
      await tester.pumpAndSettle();
      expect(player.position, const Duration(seconds: 165));
      expect(player.playing, isFalse);
      await tester.pumpWidget(const SizedBox());
    },
  );

  test('only HTTPS probe links for the storage endpoint are accepted', () {
    expect(probeUri(' $signed ').toString(), signed);
    for (final input in [
      'not a URL',
      base,
      signed.replaceFirst('https:', 'http:'),
      signed.replaceFirst('storage.', 'user:pass@storage.'),
      signed.replaceFirst('.net/', '.net.example.org/'),
      signed.replaceFirst('.net/', '.net:123/'),
      signed.replaceFirst('infra-probe', 'originals'),
      signed.replaceFirst(id, 'other'),
      '$signed#fragment',
    ]) {
      expect(probeUri(input), isNull);
    }
  });

  test('a new signature resumes the same object without storing the URL', () {
    final key = progressKey(probeUri(signed)!);
    final renewed = signed.replaceFirst('a' * 64, 'b' * 64);
    expect(progressKey(probeUri(renewed)!), key);
    expect(key, 'probe.positionMs.$id.bin');
    expect(
      progressKey(probeUri(signed.replaceFirst(id, '0' * 36))!),
      isNot(key),
    );
  });

  test('only a position inside the video is restored', () {
    const length = Duration(seconds: 190);
    for (final ms in [null, -10, 0, 190000, 300000]) {
      expect(resumePoint(ms, length), Duration.zero);
    }
    expect(resumePoint(90000, length), const Duration(seconds: 90));
  });

  testWidgets('reopening stays paused at 01:29 until Play is pressed', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      progressKey(probeUri(signed)!): 89000,
    });
    await tester.pumpWidget(const MaterialApp(home: S3Player()));
    await tester.enterText(find.byType(TextField), signed);
    await tester.tap(find.text('Воспроизвести'));
    await tester.pumpAndSettle();
    expect(player.position, const Duration(seconds: 89));
    expect(player.playing, isFalse);
    player.events.add(VideoEvent(eventType: VideoEventType.bufferingStart));
    await tester.pump();
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await tester.pump(const Duration(seconds: 21));
    expect(find.text('01:29'), findsOneWidget);
    await tester.tap(find.byTooltip('Воспроизвести'));
    await tester.pump();
    expect(player.playing, isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('invalid source remains masked and can be corrected', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: S3Player()));
    final field = find.byType(TextField);
    expect(tester.widget<TextField>(field).obscureText, isTrue);
    await tester.enterText(field, 'invalid');
    await tester.tap(find.text('Воспроизвести'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Нужна временная ссылка'), findsOneWidget);
    expect(tester.widget<TextField>(field).controller!.text, 'invalid');
    expect(find.byType(Slider), findsNothing);
  });
}
