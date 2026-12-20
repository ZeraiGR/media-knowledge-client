import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:media_knowledge/library_api.dart';
import 'package:media_knowledge/record_notes.dart';
import 'package:media_knowledge/record_timeline.dart';
import 'package:media_knowledge/transcript_sync.dart';
import 'package:shared_preferences/shared_preferences.dart';

const id = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const origin = 'https://owner.example';
const oldKey = 'video.transcript.$id';
const account = '00000000-0000-0000-0000-000000000001';
List<Annotation> cues(String text) => [
  {'ms': 3640, 'name': text},
];

class Server {
  int version = 0;
  int calls = 0;
  List<Annotation> items = [];
  bool offline = false;
  bool loseReply = false;
  Completer<void>? hold;
  final requests = <http.Request>[];

  http.Response send(Object data, [int status = 200]) =>
      http.Response.bytes(utf8.encode(jsonEncode(data)), status);
  Future<http.Response> serve(http.Request r) async {
    requests.add(r);
    calls++;
    if (offline) throw http.ClientException('offline');
    if (r.url.path.endsWith('/videos')) {
      return send([
        {'id': id, 'bytes': 1, 'title': 'Урок', 'transcriptVersion': version},
      ]);
    }
    if (r.method == 'POST') {
      final data = jsonDecode(utf8.decode(r.bodyBytes));
      if (data['version'] != version) {
        return send({'version': version, 'items': items}, 409);
      }
      items = List<Annotation>.from(data['items']);
      version++;
      if (loseReply) {
        loseReply = false;
        throw http.ClientException('lost reply');
      }
      await hold?.future;
      return send({'version': version});
    }
    final response = send({'version': version, 'items': items});
    await hold?.future;
    return response;
  }

  LibraryApi api() =>
      LibraryApi(Uri.parse(origin), MockClient(serve))..accountId = account;
  Future<TranscriptSync> device([
    Map<String, Object> initial = const {},
  ]) async {
    SharedPreferences.setMockInitialValues(initial);
    return TranscriptSync(api(), await SharedPreferences.getInstance(), id);
  }
}

void main() {
  test(
    'Legacy transcript migrates only to its owner, updated catalog pulls once',
    () async {
      final server = Server();
      final mac = await server.device({
        oldKey: cues('поворот направо').map(jsonEncode).toList(),
        'serverUrl': origin,
      });
      final phone = await server.device();
      await mac.refresh(0);
      expect(mac.prefs.containsKey(oldKey), false);
      expect(server.version, 1);
      final video = (await phone.api.list()).single;
      await phone.refresh(video.transcriptVersion);
      await phone.refresh(video.transcriptVersion);
      expect(server.calls, 3);
      expect(phone.items, mac.items);
      expect(
        server.requests.every(
          (r) => r.headers['X-Media-Knowledge-Account'] == account,
        ),
        isTrue,
      );
      expect(server.requests.last.url.path, '/api/v1/videos/$id/transcript');
      expect(
        TranscriptSync(server.api()..accountId = 'other', mac.prefs, id).items,
        isEmpty,
      );
      final other = await server.device({
        oldKey: cues('private').map(jsonEncode).toList(),
        'serverUrl': 'https://elsewhere.example',
      });
      expect(other.items, isEmpty);
      final unbound = server.api()..accountId = null;
      final local = TranscriptSync(unbound, phone.prefs, id);
      await local.save(cues('unbound'));
      expect(server.calls, 3);
    },
  );

  test(
    'Offline correction survives restart and lost response without creating a conflict',
    () async {
      final server = Server()..offline = true;
      final original = await server.device();
      await original.save(cues('шаг'));
      await original.refresh(0);
      expect(original.pending, true);
      server.offline = false;
      server.loseReply = true;
      final next = TranscriptSync(original.api, original.prefs, id);
      await next.refresh(0);
      expect(next.pending, true);
      await next.refresh(1);
      expect(next.pending, false);
      expect(next.conflict, isNull);
      expect(server.version, 1);
      expect(next.items, cues('шаг'));
    },
  );

  test('A delayed response cannot replace a newer edit', () async {
    final server = Server()..hold = Completer();
    final mac = await server.device();
    await mac.save(cues('сначала'));
    final done = mac.refresh(0);
    await mac.save(cues('потом'));
    server.hold!.complete();
    await done;
    await mac.refresh(1);
    expect(mac.items, cues('потом'));
    expect(server.items, mac.items);
    expect(mac.pending, false);
    final phone = await server.device();
    server.hold = Completer();
    final pull = phone.refresh(server.version);
    await phone.save(cues('офлайн'));
    server.hold!.complete();
    await pull;
    expect(phone.items, cues('офлайн'));
    await phone.refresh(server.version);
    expect(phone.conflict?.items, cues('потом'));
  });

  test('Oversize UTF-8 data stays local and can be shortened', () async {
    final server = Server();
    final local = await server.device();
    await local.save(cues('я' * 524288));
    await local.refresh(0);
    expect(local.tooLarge, true);
    expect(server.calls, 0);
    await local.save(cues('шаг' * 3000));
    await local.refresh(0);
    expect(server.items, local.items);
    expect(local.pending, false);
  });

  for (final keep in [false, true]) {
    testWidgets(
      'Open player updates live, conflict requires explicit choice keepLocal=$keep',
      (tester) async {
        final server = Server();
        final phone = await server.device();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: RecordNotes(
                id: id,
                title: 'Урок',
                prefs: phone.prefs,
                position: () => Duration.zero,
                seek: (_) {},
                editClip: (_) async => null,
                playClip: (_, _) {},
                initialTab: 3,
                onTab: (_) {},
                duration: 40000,
                onChanged: () {},
                share: (_) {},
                transcriptSync: phone,
              ),
            ),
          ),
        );
        server.version = 1;
        server.items = cues('С Mac');
        await phone.refresh(1);
        await tester.pumpAndSettle();
        expect(find.text('С Mac'), findsOneWidget);
        await tester.tap(find.byTooltip('Исправить реплику'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextFormField), 'С телефона');
        server.version = 2;
        server.items = cues('Правка на Mac');
        await phone.refresh(2);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Сохранить'));
        await tester.pumpAndSettle();
        expect(find.text('Есть две версии текста'), findsOneWidget);
        expect(server.items, cues('Правка на Mac'));
        await tester.tap(find.text('Сравнить'));
        await tester.pumpAndSettle();
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(phone.conflict, isNotNull);
        await tester.tap(find.text('Сравнить'));
        await tester.pumpAndSettle();
        await tester.tap(
          find.text(keep ? 'Оставить с этого устройства' : 'Взять с сервера'),
        );
        await tester.pumpAndSettle();
        expect(server.items, cues(keep ? 'С телефона' : 'Правка на Mac'));
        expect(phone.items, server.items);
        expect(phone.pending, false);
        expect(find.text('Сравнить'), findsNothing);
      },
    );
  }
}
