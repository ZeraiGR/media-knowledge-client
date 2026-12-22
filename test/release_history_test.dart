import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_knowledge/design.dart';
import 'package:media_knowledge/release_history.dart';
import 'package:media_knowledge/releases.dart';
import 'package:pub_semver/pub_semver.dart';

void main() {
  test(
    'history covers the installed version and each published release in order',
    () {
      final version = File('pubspec.yaml')
          .readAsLinesSync()
          .singleWhere((s) => s.startsWith('version: '))
          .split(' ')
          .last
          .split('+')
          .first;
      expect(releases.first.version, version);
      // 0.1.2 and 0.1.4 were tags without published installers.
      expect(releases.map((r) => r.version), [
        for (var n = Version.parse(version).patch; n >= 0; n--)
          if (n != 2 && n != 4) '0.1.$n',
      ]);
      for (final release in releases) {
        expect(release.title.trim(), isNotEmpty);
        final items = [...release.changes, ...release.fixes];
        expect(items, isNotEmpty);
        expect(items.every((item) => item.trim().isNotEmpty), isTrue);
      }
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets(
      'browse changes and fixes offline at large text size in $brightness',
      (tester) async {
        tester.view.physicalSize = const Size(320, 690);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          MaterialApp(
            theme: mediaTheme(brightness),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(1.6)),
              child: child!,
            ),
            home: const Scaffold(
              body: SafeArea(child: ReleaseHistoryPreference()),
            ),
          ),
        );
        await tester.tap(find.text('История изменений'));
        await tester.pumpAndSettle();
        expect(
          find.text('${releases.first.version} · Установлена'),
          findsOneWidget,
        );
        expect(find.text(releases.first.changes.first), findsOneWidget);
        await tester.tap(find.text(releases.first.title).last);
        await tester.pumpAndSettle();
        expect(find.text(releases.first.changes.first), findsNothing);
        final previous = find.text('0.1.38');
        await tester.scrollUntilVisible(previous, 180);
        await tester.tap(previous);
        await tester.pumpAndSettle();
        expect(find.text('Исправлено'), findsOneWidget);
        expect(find.text('Новое'), findsNothing);
        await tester.scrollUntilVisible(find.text('0.1.0'), 400);
        await tester.tap(find.text('0.1.0'));
        await tester.pumpAndSettle();
        expect(find.text(releases.last.changes.single), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.byType(ReleaseHistoryPreference), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
