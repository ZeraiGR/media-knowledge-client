import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:media_knowledge/library_api.dart';
import 'package:media_knowledge/transcript_search.dart';

void main() {
  test(
    'Only visible owner chats supply hits, with independent cue times',
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      const entries = [
        VideoEntry('a', 'Ритм', 100, chatId: 'one', format: 'mp3'),
        VideoEntry('b', 'Ритм', 300, chatId: 'two'),
        VideoEntry('p', 'Пост', 0, chatId: 'two', format: 'post'),
        VideoEntry('h', 'Скрытая', 200),
        VideoEntry('x', 'Нет доступа', 200, chatId: 'lost'),
      ];
      final visible = {'one': 'Курс', 'two': 'Практика'};
      final reads = <String>[];
      var phrase = 'Поворот';
      final index = TranscriptSearch(
        source: (id) {
          reads.add(id);
          return [
            (ms: id == 'a' ? 3640 : 35600, text: phrase),
            (ms: 38000, text: 'направо'),
          ];
        },
      );
      List<TranscriptHit> lookup(String query) =>
          index.findInChats(prefs, entries, visible.keys.toSet(), query);
      expect(lookup('   '), isEmpty);
      final hits = lookup(' ПОВОРОТ  направо ');
      expect(hits.map((hit) => (visible[hit.entry.chatId], hit.ms)), [
        ('Курс', 3640),
        ('Практика', 35600),
      ]);
      expect(reads, ['a', 'b']);
      reads.clear();
      lookup('повор');
      expect(reads, isEmpty);
      visible.remove('one');
      phrase = 'Шаг';
      index.invalidate('b');
      expect(lookup('Поворот'), isEmpty);
      expect(lookup('шаг направо').single.entry.id, 'b');
      visible.clear();
      expect(lookup('шаг'), isEmpty);
    },
  );
}
