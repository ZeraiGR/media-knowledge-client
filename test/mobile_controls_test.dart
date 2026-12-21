import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_knowledge/design.dart';
import 'package:media_knowledge/library.dart';
import 'package:media_knowledge/library_api.dart';
import 'package:media_knowledge/record_form.dart';
import 'package:media_knowledge/settings.dart';
import 'package:media_knowledge/record_links.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final theme in Brightness.values) {
    testWidgets('Space, missing bytes and fallback in $theme', (tester) async {
      tester.view.physicalSize = const Size(320, 690);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      const entry = VideoEntry(
        'video',
        'Очень длинное название записи с разбором занятия',
        2 << 30,
      );
      const remaining = 1 << 29;
      Future<void> render(int? free, {bool saved = true}) async {
        await tester.pumpWidget(
          MaterialApp(
            theme: mediaTheme(theme),
            builder: (ctx, child) => MediaQuery(
              data: MediaQuery.of(
                ctx,
              ).copyWith(textScaler: TextScaler.linear(1.6)),
              child: child!,
            ),
            home: Scaffold(
              body: SingleChildScrollView(
                child: DownloadPrompt(
                  entry,
                  saved ? remaining : entry.bytes,
                  free,
                  hasCopies: saved,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }

      await render(1 << 30);
      expect(find.text('Останется примерно'), findsOneWidget);
      expect(find.text('512.0 МиБ'), findsNWidgets(2));
      expect(find.text('Продолжить'), findsOneWidget);
      await render(1 << 28);
      expect(find.text('Не хватает'), findsOneWidget);
      expect(find.text('Открыть скачанные'), findsOneWidget);
      expect(find.text('Продолжить'), findsNothing);
      await render(0, saved: false);
      expect(find.text('Понятно'), findsOneWidget);
      expect(find.text('Открыть скачанные'), findsNothing);
      await render(null);
      expect(find.textContaining('Не удалось узнать'), findsOneWidget);
      expect(find.text('Продолжить'), findsOneWidget);
    });

    for (final scale in [1.0, 1.6]) {
      testWidgets('Share actions use matching rectangles in $theme at $scale', (
        tester,
      ) async {
        tester.view.physicalSize = const Size(320, 690);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        await tester.pumpWidget(
          MaterialApp(
            theme: mediaTheme(theme),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showSharing(
                    context,
                    id: 'abc',
                    title: 'Связки',
                    prefs: prefs,
                    playback: () async => '',
                  ),
                  child: const Text('Открыть'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Открыть'));
        await tester.pumpAndSettle();
        Finder surface(Type type) => find.descendant(
          of: find.byType(type),
          matching: find.byType(Material),
        );
        final copy = surface(OutlinedButton);
        final share = surface(FilledButton);
        for (final action in [copy, share]) {
          final shape = tester.widget<Material>(action).shape;
          expect(shape, isA<RoundedRectangleBorder>());
          expect(
            (shape as RoundedRectangleBorder).borderRadius,
            BorderRadius.circular(8),
          );
        }
        final first = tester.getRect(copy), second = tester.getRect(share);
        expect(first.size, second.size);
        expect(first.height, greaterThanOrEqualTo(44));
        if (scale == 1) {
          expect(first.top, second.top);
          expect(first.right, lessThan(second.left));
        } else {
          expect(first.left, second.left);
          expect(first.bottom, lessThan(second.top));
        }
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('Compact download action and upload progress in $theme', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      int downloads = 0;
      Widget screen(double progress) => MaterialApp(
        theme: mediaTheme(theme),
        home: Scaffold(
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              children: [
                AboutContent(
                  info: null,
                  status: 'Доступна версия 0.1.8',
                  checking: false,
                  onCheck: () {},
                  onDownload: () {
                    downloads++;
                  },
                ),
                UploadProgress(label: 'Загрузка', progress: progress),
              ],
            ),
          ),
        ),
      );
      await tester.pumpWidget(screen(.1));
      expect(find.text('Проверить'), findsNothing);
      await tester.tap(find.text('Скачать'));
      expect(downloads, 1);
      await tester.pumpWidget(screen(.37));
      await tester.pump(const Duration(milliseconds: 90));
      final bar = find.byType(LinearProgressIndicator);
      expect(
        tester.widget<LinearProgressIndicator>(bar).value,
        inExclusiveRange(.1, .37),
      );
      await tester.pumpAndSettle();
      expect(find.text('37 %'), findsOneWidget);
      expect(tester.widget<LinearProgressIndicator>(bar).value, .37);
    });
  }
}
