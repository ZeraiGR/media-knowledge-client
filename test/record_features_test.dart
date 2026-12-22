import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:media_knowledge/design.dart';
import 'package:media_knowledge/chat_forms.dart';
import 'package:media_knowledge/library_api.dart';
import 'package:media_knowledge/record_form.dart';
import 'package:media_knowledge/record_links.dart';
import 'package:media_knowledge/record_notes.dart';
import 'package:media_knowledge/transcript_search.dart';
import 'package:media_knowledge/record_tabs.dart';
import 'package:media_knowledge/record_timeline.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final id = 'c' * 32;
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'annotations split the timeline without discarding overlapping clips',
    () async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList('video.annotations.$id', [
        'bad legacy row',
        for (final (start, end) in [
          (2000, 5000),
          (3000, 3500),
          (5000, 9000),
          (0, 1000),
          (0, 0),
        ])
          jsonEncode({
            'ms': start,
            'end': end,
            'tab': 2,
            'name': 'part-$start',
          }),
        jsonEncode({'ms': 2500, 'tab': 1, 'name': 'mark'}),
        jsonEncode({'ms': 500, 'tab': 0, 'name': 'note'}),
      ]);
      final rows = annotations(prefs, id);
      final track = RecordTimeline(rows, 10000);
      expect(rows.where((r) => r['tab'] == 2), hasLength(4));
      expect(track.clips, hasLength(3));
      expect(track.titleAt(1000), isNull);
      expect(track.titleAt(3200), 'part-2000');
      expect(track.titleAt(5000), 'part-5000');
      expect(track.titleAt(9000), isNull);
      expect(track.marks, [2500]);
    },
  );

  test(
    'private links contain only a video ID and optional millisecond offsets',
    () {
      for (final link in [
        RecordLink(id),
        RecordLink(id, start: 4300),
        RecordLink(id, start: 0, end: 3200),
      ]) {
        final parsed = RecordLink.parse(link.toString())!;
        expect(
          (parsed.id, parsed.start, parsed.end),
          (id, link.start, link.end),
        );
        expect(link.toString(), isNot(contains('https')));
      }
      for (final value in [
        'https://video/$id',
        'mediaknowledge://video/other',
        'mediaknowledge://video/$id?start=-2',
        'mediaknowledge://video/$id?start=50&end=50',
        'mediaknowledge://video/$id?start=90&end=80',
        'mediaknowledge://video/$id?url=https://example.org',
      ]) {
        expect(RecordLink.parse(value), isNull);
      }
    },
  );

  test(
    'Search across cues, then replace captions and remove the recording',
    () async {
      final prefs = await SharedPreferences.getInstance();
      final video = VideoEntry(id, 'Введение', 1, chatId: 'one', format: 'mp3');
      final search = TranscriptSearch();
      await prefs.setStringList('video.transcript.$id', [
        'bad json',
        jsonEncode({'ms': 501, 'name': 'Мягкий свет'}),
        jsonEncode({'ms': 2400, 'name': 'падает слева'}),
      ]);
      final hits = search.find(prefs, [video], 'one', 'СВЕТ   падает');
      expect(hits.single.ms, 501);
      expect(hits.single.text, 'Мягкий свет падает слева');
      expect(
        search.find(prefs, [video], 'one', 'падает слева').single.ms,
        2400,
      );
      await prefs.setStringList('video.transcript.$id', [
        jsonEncode({'ms': 4000, 'name': '[Новый] текст'}),
      ]);
      search.invalidate(id);
      expect(search.find(prefs, [video], 'one', 'свет'), isEmpty);
      expect(search.find(prefs, [video], 'one', '[Новый]').single.ms, 4000);
      expect(search.find(prefs, [video], 'two', 'текст'), isEmpty);
      expect(search.find(prefs, [], 'one', 'текст'), isEmpty);
    },
  );

  test('VTT and SRT captions seek to the original time within the recording', () {
    final rows = parseSubtitles(
      'WEBVTT\n\n00:01.100 --> 00:02.300\nТекст\n\n2\n00:00:02,450 --> 00:00:03,000\nДва\nслова\n\n00:12.000 --> 00:15.000\nВне',
      10000,
    );
    expect(rows, [
      {'ms': 1100, 'name': 'Текст'},
      {'ms': 2450, 'name': 'Два слова'},
    ]);
  });

  testWidgets('profile pencil removes a photo only on save', (tester) async {
    final photo = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVQIW2P4//8/AwAI/AL+KDvKAAAAAElFTkSuQmCC',
    );
    Object? result;
    var failedOnce = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                await panel<void>(
                  context,
                  'Профиль',
                  ProfileForm(
                    '',
                    photo,
                    login: 'owner@example.org',
                    onSave: (name, bytes) async {
                      if (!failedOnce) {
                        failedOnce = true;
                        throw StateError('write failed');
                      }
                      result = (name, bytes);
                    },
                  ),
                  bottom: true,
                );
              },
              child: const Text('Открыть'),
            ),
          ),
        ),
      ),
    );
    Future<void> tap(Finder f) async {
      await tester.tap(f);
      await tester.pumpAndSettle();
    }

    await tap(find.text('Открыть'));
    final email = find.text('owner@example.org');
    expect(
      tester.getTopLeft(email).dx,
      tester.getTopLeft(find.byType(TextFormField)).dx,
    );
    expect(
      tester.getTopLeft(email).dy,
      greaterThan(tester.getBottomLeft(find.byType(TextFormField)).dy),
    );
    expect(find.textContaining('синхронизируются'), findsNothing);
    final editPhoto = find.byTooltip('Изменить фото профиля');
    expect(tester.getSize(editPhoto), const Size.square(44));
    expect(
      tester.widget<CircleAvatar>(find.byType(CircleAvatar)).child,
      isNull,
    );
    final badge = find
        .descendant(of: editPhoto, matching: find.byType(Container))
        .last;
    expect(tester.getSize(badge), const Size.square(28));
    expect(
      tester.getBottomRight(badge),
      tester.getBottomRight(find.byType(CircleAvatar)),
    );
    await tap(editPhoto);
    await tap(find.text('Убрать фото'));
    expect(find.byTooltip('Изменить фото профиля'), findsNothing);
    expect(result, isNull);
    await tester.enterText(find.byType(TextField), 'Автор');
    await tester.pump();
    await tap(find.text('Сохранить'));
    expect(find.textContaining('Не удалось сохранить профиль'), findsOneWidget);
    expect(find.text('Автор'), findsOneWidget);
    expect(result, isNull);
    await tap(find.text('Сохранить'));
    expect(result, ('Автор', null));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'tabs open as a sheet at desktop width, cancel is isolated, one remains visible',
    (tester) async {
      final prefs = await SharedPreferences.getInstance();
      await tester.pumpWidget(
        MaterialApp(
          theme: mediaTheme(Brightness.light),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => chooseTabs(context, prefs),
                child: const Text('Настроить'),
              ),
            ),
          ),
        ),
      );
      Future<void> tap(Finder f) async {
        await tester.tap(f);
        await tester.pumpAndSettle();
      }

      await tap(find.text('Настроить'));
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.byType(Dialog), findsNothing);
      await tap(find.byTooltip('Скрыть · Метки'));
      await tap(find.text('Отмена'));
      expect(RecordTabs.load(prefs).visible, [0, 1, 2, 3]);
      await tap(find.text('Настроить'));
      expect(find.byTooltip('Выше · Метки'), findsNothing);
      expect(find.byTooltip('Ниже · Метки'), findsNothing);
      final handles = find.byType(ReorderableDragStartListener);
      await tester.timedDrag(
        handles.at(1),
        tester.getCenter(handles.first) - tester.getCenter(handles.at(1)),
        const Duration(milliseconds: 600),
      );
      await tester.pumpAndSettle();
      for (final name in ['Заметки', 'Фрагменты', 'Транскрипция']) {
        await tap(find.byTooltip('Скрыть · $name'));
      }
      final last = find.byWidgetPredicate(
        (w) => w is IconButton && w.tooltip == "Скрыть · Метки",
      );
      expect(tester.widget<IconButton>(last).onPressed, isNull);
      await tap(find.text('Сохранить'));
      await prefs.reload();
      expect(RecordTabs.load(prefs).visible, [1]);
      expect(RecordTabs.load(prefs).order, [1, 0, 2, 3]);
    },
  );

  testWidgets('pencil saves only metadata without uploading media again', (
    tester,
  ) async {
    final api = LibraryApi(
      Uri.parse('https://example.org'),
      MockClient((request) async {
        expect(request.url.path, '/api/v1/videos/$id');
        expect(request.method, 'POST');
        final body = jsonDecode(utf8.decode(request.bodyBytes)) as Map;
        expect(body, {'title': 'Исправление', 'description': 'Часть 1'});
        return http.Response.bytes(
          utf8.encode(
            jsonEncode({...body, 'bytes': 3, 'chatId': 'chat', 'id': id}),
          ),
          200,
        );
      }),
    );
    VideoEntry? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await editRecording(
                  context,
                  api,
                  VideoEntry(
                    id,
                    'Старое',
                    3,
                    description: 'Часть 1',
                    chatId: 'chat',
                  ),
                );
              },
              child: const Text('Карандаш'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Карандаш'));
    await tester.pumpAndSettle();
    expect(find.text('Часть 1'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'Исправление');
    await tester.pump();
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect(result!.title, 'Исправление');
    expect(result!.chatId, 'chat');
  });
}
