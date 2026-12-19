import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:media_knowledge/library_api.dart';
import 'package:media_knowledge/record_timeline.dart';
import 'package:media_knowledge/study_sync.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const id = 'aa0000000000000000000000000000bb';
  const positionKey = 'video.positionMs.$id.mp4';
  const notesKey = 'video.annotations.$id';
  const note = {'tab': 0, 'name': 'Привет', 'ms': 2000};
  const mark = {'tab': 1, 'name': 'Начало', 'ms': 500};
  const clip = {'tab': 2, 'name': 'Шаг', 'ms': 6000, 'end': 9400};
  late Map<String, dynamic> server;
  late MockClient client;
  bool offline = false, loseAck = false;
  Completer<void>? gate;
  int posts = 0;
  setUp(() {
    offline = false;
    loseAck = false;
    gate = null;
    posts = 0;
    server = {
      'position': {'version': 0, 'ms': 0, 'op': ''},
      'annotations': {'version': 0, 'items': []},
    };
    client = MockClient((request) async {
      expect(request.url.path, startsWith('/api/v1/videos/$id/'));
      expect(request.headers['X-Media-Knowledge'], '1');
      expect(request.followRedirects, isFalse);
      if (offline) throw http.ClientException('offline');
      final field = request.url.pathSegments.last;
      int status = 200;
      if (request.method == 'POST') {
        posts++;
        final data = jsonDecode(utf8.decode(request.bodyBytes));
        if (gate != null) await gate!.future;
        if (data['version'] != server[field]['version']) {
          status = 409;
        } else {
          data['version']++;
          server[field] = data;
          if (loseAck) throw http.ClientException('lost reply');
        }
      }
      return http.Response.bytes(
        utf8.encode(jsonEncode(server[field])),
        status,
      );
    });
  });
  Future<StudySync> device([Map<String, Object> initial = const {}]) async {
    SharedPreferences.setMockInitialValues(initial);
    return StudySync(
      LibraryApi(Uri.parse('https://example.org'), client),
      await SharedPreferences.getInstance(),
      id,
      'mp4',
    );
  }

  Future<void> save(StudySync s, int ms) async {
    await s.savePosition(ms);
    await s.syncPosition();
  }

  Future<void> annotate(StudySync s, List<Annotation> values) async {
    await s.saveNotes(values);
    await s.syncNotes();
  }

  test(
    'a large offline draft remains editable and can shrink below the server limit',
    () async {
      final a = await device();
      await annotate(a, [
        {...note, 'name': 'я' * (1 << 19)},
      ]);
      expect(a.notesTooLarge, true);
      expect(posts, 0);
      await annotate(a, [note]);
      expect(a.notesTooLarge, false);
      expect(server['annotations']['items'], hasLength(1));
    },
  );

  test('a deletion after an unacknowledged add survives reconnect', () async {
    final a = await device();
    loseAck = true;
    await annotate(a, [note]);
    offline = true;
    await annotate(a, []);
    final b = await device({
      for (final key in a.prefs.getKeys()) key: a.prefs.get(key)!,
    });
    offline = false;
    loseAck = false;
    await b.refresh();
    expect(server['annotations']['items'], isEmpty);
    expect(annotations(b.prefs, id), isEmpty);
  });

  test(
    'legacy progress and annotations migrate once without opening the player',
    () async {
      final a = await device({
        positionKey: 89000,
        notesKey: [jsonEncode(note), jsonEncode(clip)],
      });
      await a.refresh();
      await a.refresh();
      expect(posts, 2);
      final b = await device();
      await b.refresh(open: true);
      expect(b.position, 89000);
      expect(annotations(b.prefs, id).map((e) => e['name']), ['Привет', 'Шаг']);
      expect(annotations(b.prefs, id).last['end'], 9400);
      expect(a.prefs.getInt(positionKey), 89000);
      final c = await device({positionKey: 110000});
      await c.refresh(open: true);
      expect(c.position, 89000);
      expect(c.prefs.getInt(positionKey), 110000);
    },
  );
  test('a stale device cannot undo a rewind or reset at completion', () async {
    final a = await device(), b = await device();
    await save(a, 110000);
    await b.refresh(open: true);
    await save(b, 89000);
    await save(a, 111000);
    expect(a.positionConflict, true);
    await save(a, 113000);
    expect(server['position']['ms'], 89000);
    await a.refresh(open: true);
    expect(a.position, 89000);
    await save(a, 0);
    await b.refresh(open: true);
    expect(b.position, 0);
  });
  test(
    'offline changes survive a restart and sync on the next library refresh',
    () async {
      final a = await device();
      offline = true;
      await save(a, 90000);
      await save(a, 89000);
      await annotate(a, [mark, clip]);
      expect(a.pending, isTrue);
      final restart = await device({
        for (final key in a.prefs.getKeys()) key: a.prefs.get(key)!,
      });
      expect(restart.position, 89000);
      offline = false;
      await restart.refresh();
      expect(server['position']['ms'], 89000);
      expect(server['annotations']['items'], hasLength(2));
      expect(restart.pending, isFalse);
    },
  );
  test(
    'ack loss and seeks during upload keep the newest local checkpoint',
    () async {
      final a = await device();
      loseAck = true;
      await save(a, 12000);
      expect(a.pending, true);
      loseAck = false;
      await save(a, 9000);
      expect(server['position']['ms'], 9000);
      expect(a.positionConflict, false);
      gate = Completer<void>();
      await a.savePosition(19000);
      await a.savePosition(42000);
      gate!.complete();
      await a.syncPosition();
      expect(server['position']['ms'], 42000);
    },
  );
  test(
    'offline annotation changes merge by id and do not resurrect deleted rows',
    () async {
      final a = await device(), b = await device();
      await annotate(a, [note, clip]);
      await b.refresh(open: true);
      final old = annotations(b.prefs, id);
      await annotate(a, [old.first]);
      await annotate(b, [mark, ...old]);
      final result = annotations(b.prefs, id);
      expect(result.map((e) => e['name']), ['Начало', 'Привет']);
      await a.refresh(open: true);
      expect(annotations(a.prefs, id), result);
    },
  );
  test(
    'two edits to one note survive, a lost response does not duplicate it',
    () async {
      final a = await device(), b = await device();
      await annotate(a, [note]);
      await b.refresh(open: true);
      final original = annotations(b.prefs, id).single;
      await annotate(a, [
        {...original, 'name': 'версия A'},
      ]);
      await annotate(b, [
        {...original, 'name': 'версия B'},
      ]);
      expect(
        annotations(b.prefs, id).map((e) => e['name']),
        unorderedEquals(['версия A', 'версия B']),
      );
      loseAck = true;
      await annotate(b, [...annotations(b.prefs, id), clip]);
      loseAck = false;
      await b.refresh();
      expect(annotations(b.prefs, id), hasLength(3));
      expect(b.pending, false);
    },
  );
}
