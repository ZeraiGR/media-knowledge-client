import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_knowledge/local_speech.dart';
import 'package:media_knowledge/record_notes.dart';
import 'package:media_knowledge/record_timeline.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Speech extends LocalSpeech {
  final done = Completer<List<Annotation>>();
  @override
  Future<List<Annotation>> run(
    String file,
    int duration,
    Future<bool> Function() confirm,
    void Function(double) download,
    void Function(double) progress,
  ) async {
    if (!await confirm()) {
      cancel();
      throw const FormatException();
    }
    download(1);
    progress(.5);
    return done.future;
  }
}

void main() {
  test(
    'Reject an invalid cached model and allow declining the download',
    () async {
      final dir = await Directory.systemTemp.createTemp('mk-model-');
      addTearDown(() => dir.delete(recursive: true));
      final weights = await File(
        '${dir.path}/whisper-base.bin',
      ).writeAsString('invalid');
      final task = LocalSpeech.forTest('no-worker', () async => dir);
      var asked = false;
      await expectLater(
        task.run(
          'lesson.mp4',
          40000,
          () async {
            asked = true;
            return false;
          },
          (_) {},
          (_) {},
        ),
        throwsFormatException,
      );
      expect(asked, isTrue);
      expect(task.cancelled, isTrue);
      expect(await weights.readAsString(), 'invalid');
    },
  );
  test('Worker supports macOS 13.3 and newer', () {
    expect(
      LocalSpeech.supportedVersion('Version 13.2.1 (Build 22D68)'),
      isFalse,
    );
    expect(LocalSpeech.supportedVersion('Version 13.3 (Build 22E252)'), isTrue);
    expect(LocalSpeech.supportedVersion('Version 26.0.1'), isTrue);
    expect(LocalSpeech.supportedVersion('unknown'), isFalse);
  });

  test(
    'Read UTF-8 cues split across packets, limit progress and discard invalid times',
    () async {
      final bytes = utf8.encode(
        '{"ms":3640,"name":"поворот"}\n30000\n{"ms":40000,"name":"за концом"}\n40500\n',
      );
      final progress = <double>[];
      final rows = await LocalSpeech.readCues(
        Stream.fromIterable(bytes.map((b) => [b])),
        40000,
        progress.add,
      );
      expect(rows, [
        {'ms': 3640, 'name': 'поворот'},
      ]);
      expect(progress, [.75, 1]);
    },
  );

  for (final action in ['cancel', 'keep', 'replace']) {
    testWidgets('Recognize downloaded media: $action', (tester) async {
      const key = 'video.transcript.lesson';
      const original = '{"ms":12,"name":"Исходный текст"}';
      SharedPreferences.setMockInitialValues({
        key: <String>[original],
      });
      final prefs = await SharedPreferences.getInstance();
      final job = _Speech();
      var changed = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: RecordNotes(
              id: 'lesson',
              title: 'Урок',
              prefs: prefs,
              position: () => Duration.zero,
              seek: (_) {},
              editClip: (_) async => null,
              playClip: (_, _) {},
              initialTab: 3,
              onTab: (_) {},
              duration: 40000,
              onChanged: () {},
              share: (_) {},
              newSpeech: () => job,
              localPath: 'lesson.mp4',
              onTranscriptChanged: () => changed++,
            ),
          ),
        ),
      );
      await tester.tap(find.text('Распознать на Mac'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.tap(find.text('Скачать модель · 141 МиБ'));
      await tester.pumpAndSettle();
      expect(find.text('Распознавание · 50 %'), findsOneWidget);
      if (action == 'cancel') {
        await tester.tap(find.text('Отменить'));
        await tester.pumpAndSettle();
        expect(job.cancelled, isTrue);
      }
      job.done.complete([
        {'ms': 3640, 'name': 'Поворот'},
      ]);
      await tester.pumpAndSettle();
      if (action != 'cancel') {
        expect(find.text('Заменить транскрипцию?'), findsOneWidget);
        if (action == 'replace') {
          await tester.tap(find.text('Заменить'));
        } else {
          await tester.binding.handlePopRoute();
        }
        await tester.pumpAndSettle();
      }
      expect(changed, action == 'replace' ? 1 : 0);
      expect(
        prefs.getStringList(key)!.single,
        action == 'replace' ? '{"ms":3640,"name":"Поворот"}' : original,
      );
    });
  }
}
