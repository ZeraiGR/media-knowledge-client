import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:media_knowledge/library.dart';
import 'package:media_knowledge/library_api.dart';
import 'package:media_knowledge/record_tabs.dart';
import 'package:media_knowledge/workspace_sync.dart';
import 'package:shared_preferences/shared_preferences.dart';

const id = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const second = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
final origin = Uri.parse('https://example.org');
http.Response json(Object v) =>
    http.Response.bytes(utf8.encode(jsonEncode(v)), 200);

class Store {
  final fields = <String, dynamic>{};
  final images = <String, String>{};
  int rev = 0;
  bool offline = false, conflict = false;
  int posts = 0, shortReads = 0;
  final requests = <http.Request>[];
  Future<http.Response> send(http.Request r) async {
    requests.add(r);
    if (offline) return http.Response('', 503);
    if (r.url.path.endsWith('/chats')) {
      return json([
        {'id': id, 'title': 'Первый', 'folder': 'Курс'},
        {'id': second, 'title': 'Второй', 'folder': 'Курс'},
      ]);
    }
    if (r.url.path.endsWith('/videos')) return json([]);
    if (!r.url.path.endsWith('/workspace')) return http.Response('', 404);
    if (r.method == 'GET') {
      if (r.url.queryParameters['since'] == '$rev') {
        shortReads++;
        return json({'revision': rev});
      }
      return json({'settings': fields, 'images': images, 'revision': rev});
    }
    posts++;
    final data = jsonDecode(utf8.decode(r.bodyBytes));
    if (conflict) {
      conflict = false;
      fields['profile'] = 'Другой';
      rev++;
    }
    if (data['revision'] != rev) return http.Response('', 409);
    fields.addAll(data['settings']);
    return json({'revision': ++rev});
  }
}

Future<WorkspaceSync> device(
  Store store, [
  Map<String, Object> initial = const {},
]) async {
  SharedPreferences.setMockInitialValues(initial);
  return WorkspaceSync(
    LibraryApi(origin, MockClient(store.send)),
    await SharedPreferences.getInstance(),
  );
}

void main() {
  test(
    'migrate explicit settings only and restore a new installation',
    () async {
      final server = Store();
      final a = await device(server, {
        'profile': 'Пример',
        'chatPins': <String>['library', second],
        'chatOrder': <String>[second, id],
        'folders': <String>['Пустая', 'Курс'],
        'record.tabs.v1': <String>['!0', '2', '1', '3'],
        'dark': true,
        'plannedVideos': <String>[id],
        'desktop.width': 540.0,
      });
      await a.refresh([]);
      expect(
        server.fields.keys,
        unorderedEquals([
          'profile',
          'chatPins',
          'chatOrder',
          'folders',
          'record.tabs.v1',
        ]),
      );
      expect(server.fields['chatPins'], [second]);
      final b = await device(server, {'dark': false, 'profile': 'Старое'});
      await b.refresh([]);
      expect(b.prefs.getString('profile'), 'Пример');
      expect(b.prefs.getBool('dark'), isFalse);
      expect(b.prefs.getStringList('chatOrder'), [second, id]);
      expect(b.prefs.getStringList('folders'), ['Пустая', 'Курс']);
      expect(RecordTabs.load(b.prefs).visible, [2, 1, 3]);
      await b.refresh([]);
      expect(server.shortReads, 1);
      expect(server.posts, 1);
      expect(
        server.requests.every((r) => r.headers['X-Media-Knowledge'] == '1'),
        isTrue,
      );
    },
  );

  test(
    'concurrent list operations and offline restart preserve independent changes',
    () async {
      final server = Store();
      final a = await device(server, {
        'folders': <String>['A', 'B', 'C'],
        'chatPins': <String>[id],
      });
      await a.refresh([]);
      final b = await device(server);
      await b.refresh([]);
      await a.prefs.setStringList('folders', ['B', 'A', 'D']);
      await a.prefs.setStringList('chatPins', []);
      await a.refresh([]);
      server.offline = true;
      await b.prefs.setStringList('folders', ['A', 'B', 'C', 'E']);
      await b.prefs.setStringList('chatPins', [id, second]);
      await b.refresh([]);
      final restart = WorkspaceSync(b.api, b.prefs);
      server.offline = false;
      await restart.refresh([]);
      await a.refresh([]);
      expect(a.prefs.getStringList('folders'), ['B', 'A', 'D', 'E']);
      expect(b.prefs.getStringList('chatPins'), [second]);
      expect(a.prefs.getStringList('chatPins'), [second]);
    },
  );

  test(
    'a 409 retries from a fresh revision without overwriting a peer',
    () async {
      final server = Store();
      final a = await device(server);
      await a.refresh([]);
      await a.prefs.setStringList('folders', []);
      server.conflict = true;
      await a.refresh([]);
      expect(server.fields.containsKey('folders'), isFalse);
      await a.refresh([]);
      expect(server.fields['folders'], isEmpty);
      expect(a.prefs.getString('profile'), 'Другой');
    },
  );

  test(
    'avatar transfer bypasses API, honors tombstones and rejects unexpected URLs',
    () async {
      final server = Store();
      final bytes = [1, 2, 3];
      final token = 'a' * 64;
      final link =
          'https://storage.yandexcloud.net/example/videos/workspace/$token/profile.png?X-Amz-Signature=$token';
      var unsafe = true;
      final transfers = <http.Request>[];
      final client = MockClient((r) async {
        if (r.url.host != origin.host) {
          transfers.add(r);
          if (r.method == 'PUT') {
            return http.Response('', 200, headers: {'x-amz-version-id': 'one'});
          }
          return http.Response.bytes(
            bytes,
            200,
            headers: {'content-type': 'image/png'},
          );
        }
        if (!r.url.path.endsWith('/profile')) return server.send(r);
        if (r.method == 'GET') {
          return json({'url': '$link&versionId=one', 'version': 'one'});
        }
        final data = jsonDecode(utf8.decode(r.bodyBytes));
        if (data['version'] == null) {
          return json({
            'url': unsafe
                ? link.replaceFirst('storage.yandexcloud.net', 'other.test')
                : link,
          });
        }
        server.images['profile'] = data['version'];
        server.rev++;
        return json({'version': data['version']});
      });
      Future<WorkspaceSync> photoDevice() async {
        SharedPreferences.setMockInitialValues({});
        return WorkspaceSync(
          LibraryApi(origin, client),
          await SharedPreferences.getInstance(),
        );
      }

      final a = await photoDevice();
      await a.prefs.setString('profile.photo', base64Encode(bytes));
      await a.refresh([]);
      await a.photosReady;
      expect(transfers, isEmpty);
      unsafe = false;
      await a.refresh([]);
      await a.photosReady;
      final b = await photoDevice();
      await b.refresh([]);
      await b.photosReady;
      expect(b.prefs.getString('profile.photo'), base64Encode(bytes));
      expect(transfers.map((r) => r.method), ['PUT', 'GET']);
      expect(transfers.first.bodyBytes, bytes);
      expect(
        transfers.every(
          (r) =>
              !r.followRedirects && !r.headers.containsKey('X-Media-Knowledge'),
        ),
        isTrue,
      );
      await b.prefs.remove('profile.photo');
      await b.markPhoto('profile');
      await b.refresh([]);
      await b.photosReady;
      await a.refresh([]);
      await a.photosReady;
      expect(a.prefs.containsKey('profile.photo'), isFalse);
      expect(server.images['profile'], 'removed');
    },
  );

  testWidgets(
    'a running library updates folders and pins without a feed change',
    (t) async {
      final server = Store();
      server.fields.addAll({
        'folders': ['Курс', 'Другая'],
        'chatPins': [second],
      });
      final a = await device(server);
      await t.pumpWidget(
        MaterialApp(
          home: VideoLibrary(
            origin: origin,
            client: a.api.client,
            prefs: a.prefs,
            onAbout: () {},
            onConnect: () {},
            toggleTheme: () {},
            updateAvailable: false,
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(find.text('Другая'), findsOneWidget);
      expect(
        t.getTopLeft(find.text('Первый')).dy,
        greaterThan(t.getTopLeft(find.text('Второй')).dy),
      );
      server.fields.addAll({
        'folders': ['Курс', 'Ещё'],
        'chatPins': [id],
      });
      server.rev++;
      await t.pump(const Duration(seconds: 8));
      await t.pumpAndSettle();
      expect(find.text('Другая'), findsNothing);
      expect(find.text('Ещё'), findsOneWidget);
      expect(
        t.getTopLeft(find.text('Первый')).dy,
        lessThan(t.getTopLeft(find.text('Второй')).dy),
      );
      await t.pumpWidget(const SizedBox());
    },
  );
}
