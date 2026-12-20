import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_knowledge/library_api.dart';
import 'package:media_knowledge/record_notes.dart';
import 'package:media_knowledge/transcript_search.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final platform in [
    TargetPlatform.android,
    TargetPlatform.macOS,
    TargetPlatform.windows,
  ]) {
    testWidgets(
      'Correct a cue, preserve time and invalidate search on $platform',
      (tester) async {
        if (platform == TargetPlatform.android) {
          await tester.binding.setSurfaceSize(const Size(360, 740));
          addTearDown(() => tester.binding.setSurfaceSize(null));
        }
        const key = 'video.transcript.lesson';
        const original = [
          '{"ms":3640,"name":"на право"}',
          '{"ms":35600,"name":"ещё раз"}',
        ];
        SharedPreferences.setMockInitialValues({key: original});
        final prefs = await SharedPreferences.getInstance();
        final search = TranscriptSearch();
        const entry = VideoEntry('lesson', 'Урок', 1, chatId: 'test');
        List<TranscriptHit> findWords(String words) =>
            search.find(prefs, [entry], 'test', words);
        expect(findWords('на право').single.ms, 3640);
        var seeks = 0;
        Widget player() => MaterialApp(
          theme: ThemeData(platform: platform),
          home: Scaffold(
            body: RecordNotes(
              id: 'lesson',
              title: 'Урок',
              prefs: prefs,
              position: () => Duration.zero,
              seek: (_) => seeks++,
              editClip: (_) async => null,
              playClip: (_, _) {},
              initialTab: 3,
              onTab: (_) {},
              duration: 40000,
              onChanged: () {},
              share: (_) {},
              onTranscriptChanged: () => search.invalidate('lesson'),
            ),
          ),
        );
        await tester.pumpWidget(player());
        final pencil = find.byTooltip('Исправить реплику').first;
        await tester.tap(pencil);
        await tester.pumpAndSettle();
        expect(find.text('Исправить реплику'), findsOneWidget);
        await tester.enterText(find.byType(TextFormField), '  ');
        await tester.pump();
        expect(
          tester
              .widget<FilledButton>(
                find.widgetWithText(FilledButton, 'Сохранить'),
              )
              .onPressed,
          isNull,
        );
        await tester.enterText(find.byType(TextFormField), 'влево');
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(prefs.getStringList(key), original);
        await tester.tap(pencil);
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextFormField), '  направо  ');
        await tester.pump();
        await tester.tap(find.text('Сохранить'));
        await tester.pumpAndSettle();
        expect(seeks, 0);
        expect(findWords('на право'), isEmpty);
        expect(findWords('направо').single.ms, 3640);
        expect(prefs.getStringList(key)!.last, original.last);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(player());
        expect(find.text('направо'), findsOneWidget);
        await tester.tap(find.text('направо'));
        expect(seeks, 1);
      },
    );
  }
}
