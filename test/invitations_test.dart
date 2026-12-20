import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:media_knowledge/invitations.dart';
import 'package:media_knowledge/library_api.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final server = Uri.parse('https://example.tail.ts.net:10001');
  final token = 'a' * 64;
  final link = Uri(
    scheme: 'mediaknowledge',
    host: 'invite',
    queryParameters: {'server': server.origin},
    fragment: token,
  ).toString();

  test(
    'Only a private HTTPS origin and a single invitation secret are accepted',
    () {
      expect(parseInvitation(link), (server: server, token: token));
      for (final bad in [
        link.replaceFirst('https', 'http'),
        link.replaceFirst('ts.net', 'ts.net.invalid'),
        link.replaceFirst('invite', 'video'),
        link.replaceFirst('#', '&server=x#'),
        link.replaceFirst(token, 'invalid'),
      ]) {
        expect(parseInvitation(bad), isNull);
      }
    },
  );

  test(
    'The owner alone supplies an account header, token only returned on creation',
    () async {
      final api = LibraryApi(
        server,
        MockClient((r) async {
          expect(r.headers['X-Media-Knowledge-Account'], 'account');
          expect(r.followRedirects, isFalse);
          if (r.method == 'GET') return http.Response('[]', 200);
          if (r.url.path.endsWith('revoke')) {
            return http.Response('{"revoked":true}', 200);
          }
          expect(jsonDecode(r.body), {
            'chatId': 'chat',
            'login': 'guest@example.org',
          });
          return http.Response(jsonEncode({'token': token}), 200);
        }),
      )..accountId = 'account';
      expect(await api.invite('chat', 'guest@example.org'), link);
      expect(await api.invitations(), isEmpty);
      await api.revoke('id');
    },
  );

  testWidgets(
    'A second device only queries existing grants and never resends the code',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final paths = <String>[];
      final client = MockClient((request) async {
        expect(request.url.origin, server.origin);
        expect(request.method, 'GET');
        expect(request.body, isEmpty);
        expect(request.headers.containsKey('X-Media-Knowledge-Account'), false);
        paths.add(request.url.path);
        return http.Response(
          '[{"chatId":"a","title":"Class","grantId":"g"}]',
          200,
        );
      });
      await tester.pumpWidget(MaterialApp(home: ReaderAccess(client, prefs)));
      await tester.tap(find.text('У меня уже есть доступ'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), link);
      await tester.tap(find.text('Подключить устройство'));
      await tester.pumpAndSettle();
      expect(paths, isEmpty);
      await tester.tap(find.text('Открыть чаты'));
      await tester.pumpAndSettle();
      expect(paths, ['/api/v1/reader/chats']);
      expect(prefs.getKeys(), {'reader.lastServer'});
      expect(prefs.getString('reader.lastServer'), server.origin);
      expect(find.text('Class'), findsOneWidget);
    },
  );

  testWidgets(
    'Reader confirms address and chat separately. Revocation clears visible content',
    (tester) async {
      SharedPreferences.setMockInitialValues({'profile': 'Owner'});
      final prefs = await SharedPreferences.getInstance();
      final paths = <String>[];
      var revoked = false;
      final client = MockClient((r) async {
        expect(r.url.origin, server.origin);
        expect(r.url.toString(), isNot(contains(token)));
        expect(r.headers.containsKey('X-Media-Knowledge-Account'), isFalse);
        expect(r.headers['X-Media-Knowledge'], '1');
        paths.add(r.url.path);
        const chat = {'chatId': 'one', 'title': 'Example'};
        Object data;
        switch (r.url.path) {
          case '/api/v1/reader/preview':
          case '/api/v1/reader/accept':
            expect(jsonDecode(r.body), {'token': token});
            data = chat;
          case '/api/v1/reader/chats':
            data = revoked ? [] : [chat];
          case '/api/v1/reader/chats/one':
            data = {
              'title': 'Example',
              'videos': [],
              'posts': [
                {'title': 'Post', 'body': 'Hello'},
              ],
            };
          default:
            throw StateError('unexpected request');
        }
        return http.Response(jsonEncode(data), 200);
      });
      await tester.pumpWidget(MaterialApp(home: ReaderAccess(client, prefs)));
      await tester.enterText(find.byType(TextField), link);
      Future<void> tap(String label) async {
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      await tap('Открыть по ссылке');
      expect(paths, isEmpty);
      await tap('Проверить');
      expect(paths, ['/api/v1/reader/preview']);
      await tap('Позже');
      expect(paths.length, 1);
      await tap('Открыть по ссылке');
      await tap('Проверить');
      await tap('Принять');
      expect(find.text('Post'), findsOneWidget);
      expect(prefs.getKeys(), {'profile', 'reader.lastServer'});
      expect(prefs.getString('profile'), 'Owner');
      expect(prefs.getString('reader.lastServer'), server.origin);
      revoked = true;
      await tester.pump(const Duration(seconds: 16));
      await tester.pumpAndSettle();
      expect(find.text('Post'), findsNothing);
      expect(find.text('Доступ к чату закрыт.'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
