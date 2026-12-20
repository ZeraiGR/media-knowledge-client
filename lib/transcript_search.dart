import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';
import 'library_api.dart';

typedef TranscriptHit = ({VideoEntry entry, int ms, String text});

Iterable<({int ms, String text})> readTranscript(
  SharedPreferences prefs,
  String id,
) sync* {
  for (final raw
      in prefs.getStringList('video.transcript.$id') ?? const <String>[]) {
    try {
      if (jsonDecode(raw) case {
        'ms': final int ms,
        'name': final String text,
      } when ms >= 0 && text.trim().isNotEmpty) {
        yield (ms: ms, text: text);
      }
    } on FormatException {
      // Ignore a malformed cue without losing the rest of the recording.
    }
  }
}

final _spaces = RegExp(r'\s+');
String normalizedPhrase(String text) =>
    text.toLowerCase().replaceAll('ё', 'е').replaceAll(_spaces, ' ').trim();

// Limit results to the current catalog and caller's visible chats, even if
// captions from a removed recording are still present on the device.
class TranscriptSearch {
  TranscriptSearch({this.source});
  final Iterable<({int ms, String text})> Function(String id)? source;
  final _index = <String, List<({int ms, String text, String normalized})>>{};

  List<TranscriptHit> find(
    SharedPreferences prefs,
    Iterable<VideoEntry> videos,
    String chatId,
    String input,
  ) => findInChats(prefs, videos, {chatId}, input);

  List<TranscriptHit> findInChats(
    SharedPreferences prefs,
    Iterable<VideoEntry> videos,
    Set<String> chatIds,
    String input,
  ) {
    final query = normalizedPhrase(input);
    if (query.isEmpty) {
      _index.clear();
      return const [];
    }
    final entries = videos
        .where((v) => chatIds.contains(v.chatId) && !v.isPost)
        .toList();
    final ids = entries.map((v) => v.id).toSet();
    _index.removeWhere((id, _) => !ids.contains(id));
    final hits = <TranscriptHit>[];
    for (final entry in entries) {
      final rows = _index.putIfAbsent(entry.id, () {
        return [
          for (final row
              in source?.call(entry.id) ?? readTranscript(prefs, entry.id))
            (
              ms: row.ms,
              text: row.text,
              normalized: normalizedPhrase(row.text),
            ),
        ];
      });
      for (var i = 0; i < rows.length; i++) {
        final row = rows[i];
        if (row.normalized.contains(query)) {
          hits.add((entry: entry, ms: row.ms, text: row.text));
        } else if (query.contains(' ') && i + 1 < rows.length) {
          final next = rows[i + 1];
          final start = '${row.normalized} ${next.normalized}'.indexOf(query);
          if (start >= 0 && start < row.normalized.length) {
            hits.add((
              entry: entry,
              ms: row.ms,
              text: '${row.text} ${next.text}',
            ));
          }
        }
      }
    }
    return hits;
  }

  void invalidate(String id) => _index.remove(id);
}
