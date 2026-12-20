import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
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

const accountData = {
  'id': '44262257-5cec-4623-892f-ba78ac08a9ee',
  'login': 'owner@example.org',
  'role': 'owner',
  'displayName': 'Тестовый владелец',
};

class Store {
  Map<String, String>? account;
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
      return json({
        'settings': fields,
        'images': images,
        'revision': rev,
        if (account != null) 'account': account,
      });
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
    'saving a photo while binding never splits the data and pending marker',
    () async {
      final server = Store()..account = accountData;
      final a = await device(server);
      final saving = a.profile.save(() async {
        await a.prefs.setString(a.profile.key('profile.photo'), 'AQID');
        await Future<void>.delayed(Duration.zero);
        await a.markPhoto('profile');
      });
      await Future.wait([saving, a.refresh([])]);
      await a.photosReady;
      expect(a.profile.photo, 'AQID');
      expect(a.profile.photoPending, isTrue);
      expect(a.prefs.containsKey('workspace.pending.profile'), isFalse);
      expect(a.prefs.containsKey('profile.photo'), isFalse);
    },
  );

  test(
    'an upgrade binds the original profile once and survives offline restart',
    () async {
      final server = Store()..account = accountData;
      server.images['profile'] = 'v1';
      final a = await device(server, {
        'serverUrl': origin.origin,
        'profile': 'Своё имя',
        'profile.photo': 'AQID',
        'workspace.version.profile': 'v1',
        'video.positionMs.$id.mp4': 444,
      });
      await a.refresh([]);
      await a.photosReady;
      expect(a.profile.name, 'Своё имя');
      expect(server.fields['profile'], 'Своё имя');
      expect(a.profile.photo, 'AQID');
      expect(a.prefs.getInt('video.positionMs.$id.mp4'), 444);
      expect(
        server.requests.last.headers['X-Media-Knowledge-Account'],
        accountData['id'],
      );
      expect(
        server.requests.where((r) => r.url.path.endsWith('/profile')),
        isEmpty,
      );
      expect(a.prefs.containsKey('profile.photo'), isFalse);
      await a.prefs.setString('profile', 'Старая копия');
      await a.prefs.reload();
      server.offline = true;
      final b = WorkspaceSync(
        LibraryApi(origin, MockClient(server.send)),
        a.prefs,
      );
      await b.refresh([]);
      expect(b.profile.account?.login, accountData['login']);
      expect(b.profile.name, 'Своё имя');
      expect(b.profile.photo, 'AQID');
      expect(b.api.accountId, accountData['id']);
      server.offline = false;
      final other = Store()
        ..account = {
          ...accountData,
          'id': '11111111-1111-4111-8111-111111111111',
          'displayName': 'Другой',
        };
      final c = WorkspaceSync(
        LibraryApi(
          Uri.parse('https://second.example.org'),
          MockClient(other.send),
        ),
        a.prefs,
      );
      expect(c.profile.name, isEmpty);
      expect(c.profile.photo, isNull);
      await c.refresh([]);
      await c.photosReady;
      expect(c.profile.name, 'Другой');
      expect(other.fields, isNot(contains('profile')));
      expect(
        other.requests.where((r) => r.url.path.endsWith('/profile')),
        isEmpty,
      );
    },
  );

  test(
    'feed label falls back to the verified display name without uploading it',
    () async {
      final server = Store()..account = accountData;
      final a = await device(server, {'profile': 'Вы'});
      await a.refresh([]);
      expect(a.profile.name, accountData['displayName']);
      expect(server.posts, 0);
      server.fields['profile'] = 'Выбранное имя';
      server.rev++;
      await a.refresh([]);
      expect(a.profile.name, 'Выбранное имя');
      server.account = {
        ...accountData,
        'id': '22222222-2222-4222-8222-222222222222',
      };
      server.fields['profile'] = 'Чужое имя';
      server.rev++;
      await a.refresh([]);
      expect(a.profile.name, 'Выбранное имя');
      expect(a.api.accountId, accountData['id']);
      expect(server.posts, 0);
    },
  );

  test('an invalid identity cannot import pending changes', () async {
    final server = Store()..account = {...accountData, 'role': 'reader'};
    final a = await device(server, {
      'profile': 'Локально',
      'profile.photo': 'AQID',
      'workspace.pending.profile': '1',
    });
    await a.refresh([]);
    await a.photosReady;
    expect(a.profile.account, isNull);
    expect(server.requests, hasLength(1));
    expect(a.profile.photoPending, isTrue);
    server.account = accountData;
    await a.refresh([]);
    await a.photosReady;
    expect(a.profile.photoPending, isTrue);
    expect(a.profile.photo, 'AQID');
    expect(a.profile.name, 'Локально');
  });

  test(
    'the legacy self label is not a profile name on either device',
    () async {
      final server = Store();
      final a = await device(server, {'profile': 'Вы'});
      await a.refresh([]);
      expect(server.fields, isNot(contains('profile')));
      server.fields['profile'] = 'Вы';
      server.rev++;
      final b = await device(server, {'profile': 'Автор'});
      await b.refresh([]);
      expect(b.prefs.getString('profile'), 'Автор');
      expect(server.fields['profile'], 'Автор');
      await a.refresh([]);
      expect(a.prefs.getString('profile'), 'Автор');
    },
  );

  testWidgets(
    'profile keeps the photo across reopening and restart without saving the self label',
    (t) async {
      t.view.physicalSize = const Size(390, 844);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final server = Store();
      final a = await device(server, {'profile': 'Вы'});
      Future<void> tap(String label) async {
        await t.tap(find.text(label));
        await t.pumpAndSettle();
      }

      Future<void> open() async {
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
        await tap('Настройки');
        await tap('Профиль');
      }

      String name() =>
          t.widget<TextField>(find.byType(TextField)).controller!.text;
      await open();
      expect(name(), isEmpty);
      final png = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNg5VD8DwABcgEujg/oCAAAAABJRU5ErkJggg==',
      );
      const channel = MethodChannel('media_knowledge/video');
      final messenger = t.binding.defaultBinaryMessenger;
      await t.runAsync(() async {
        final dir = await Directory.systemTemp.createTemp('profile-test');
        addTearDown(() => dir.delete(recursive: true));
        final file = await File('${dir.path}/avatar.png').writeAsBytes(png);
        messenger.setMockMethodCallHandler(channel, (call) async => file.path);
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        await t.tap(find.byTooltip('Выбрать фото профиля'));
        for (var i = 0; i < 100 && await file.exists(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      });
      await t.pumpAndSettle();
      expect(find.byTooltip('Изменить фото профиля'), findsOneWidget);
      await t.tap(find.byTooltip('Закрыть'));
      await t.pumpAndSettle();
      await tap('Продолжить редактирование');
      await tap('Сохранить');
      final saved = a.prefs.getString('profile.photo');
      expect(saved, isNotNull);
      expect(server.fields, isNot(contains('profile')));
      await tap('Профиль');
      expect(name(), isEmpty);
      expect(find.byTooltip('Изменить фото профиля'), findsOneWidget);
      await t.enterText(find.byType(TextField), 'Автор');
      await t.pump();
      await tap('Сохранить');
      await t.pumpWidget(const SizedBox());
      await a.prefs.reload();
      await open();
      expect(name(), 'Автор');
      expect(a.prefs.getString('profile.photo'), saved);
      expect(find.byTooltip('Изменить фото профиля'), findsOneWidget);
      await t.pumpWidget(const SizedBox());
    },
  );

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
      SharedPreferences? editing;
      final transfers = <http.Request>[];
      final client = MockClient((r) async {
        if (r.url.host != origin.host) {
          transfers.add(r);
          if (r.method == 'PUT') {
            return http.Response('', 200, headers: {'x-amz-version-id': 'one'});
          }
          // A picker can finish while the old avatar is in flight, before
          // preferences finish writing and the pending marker is set.
          await editing?.setString('profile.photo', base64Encode([9]));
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
      final c = await photoDevice();
      editing = c.prefs;
      await c.refresh([]);
      await c.photosReady;
      expect(c.prefs.getString('profile.photo'), base64Encode([9]));
      expect(c.prefs.containsKey('workspace.version.profile'), isFalse);
      editing = null;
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
