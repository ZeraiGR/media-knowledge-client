import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'library_api.dart';
import 'record_timeline.dart';

final _random = Random.secure();
String _id() => List.generate(
  16,
  (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
).join();

int? savedPosition(SharedPreferences prefs, String key) {
  final raw = prefs.getString('study.$key');
  return raw == null ? prefs.getInt(key) : jsonDecode(raw)['ms'] as int;
}

// Keep the server snapshot and unsent edits in one preference per field.
// Legacy keys are left intact for rollback and used until the first import.
class StudySync extends ChangeNotifier {
  StudySync(this.api, this.prefs, this.id, String format, {this.grantId})
    : positionKey = 'video.positionMs.$id.$format';

  // Reader state lives only in this chat session. Never import legacy
  // owner settings or replay pending edits under another grant.
  final String? grantId;
  bool get isReader => grantId != null;
  final _memory = <String, Map<String, dynamic>>{};
  List<Annotation> readerNotes() =>
      List<Annotation>.from(_memory[_notesKey]?['items'] ?? const []);
  final LibraryApi api;
  final SharedPreferences prefs;
  final String id, positionKey;
  String get _positionKey => 'study.$positionKey';
  String get _notesKey => 'study.notes.$id';
  bool positionConflict = false;
  bool notesTooLarge = false;
  bool _positionFailed = false, _notesFailed = false;
  bool get pending => _positionFailed || _notesFailed;
  Future<void>? _positionRequest, _notesRequest;
  int get position => isReader
      ? (_memory[_positionKey]?['ms'] as int? ?? 0)
      : savedPosition(prefs, positionKey) ?? 0;

  Map<String, dynamic>? _read(String key) {
    if (isReader) return _memory[key];
    final raw = prefs.getString(key);
    return raw == null ? null : jsonDecode(raw) as Map<String, dynamic>;
  }

  Future<void> _write(String key, Map<String, dynamic> state) async {
    if (key == _notesKey) _dirtyNotes = state['base'] != null;
    if (isReader) {
      _memory[key] = state;
      return;
    }
    if (!await prefs.setString(key, jsonEncode(state))) {
      throw StateError('Local save failed');
    }
  }

  bool get _dirtyPosition {
    if (isReader) return _memory[_positionKey]?['op'] != null;
    return prefs.containsKey(_positionKey)
        ? _read(_positionKey)!['op'] != null
        : prefs.containsKey(positionKey);
  }

  late bool _dirtyNotes = isReader
      ? false
      : prefs.containsKey(_notesKey)
      ? _read(_notesKey)!['base'] != null
      : prefs.containsKey('video.annotations.$id');

  Future<void> forSharing() async {
    if (!hasListeners) await refresh(open: true);
  }

  Future<void> refresh({bool open = false}) async {
    await Future.wait([
      if (open || _dirtyPosition) syncPosition(),
      if (open || hasListeners || _dirtyNotes) syncNotes(),
    ]);
    // On a fresh open the player will seek to the winning position.
    if (open) positionConflict = false;
  }

  Future<void> savePosition(int ms) async {
    if (positionConflict) return;
    final state = _read(_positionKey);
    await _write(_positionKey, {
      'version': state?['version'] ?? 0,
      'ms': ms,
      'op': state?['op'] ?? _id(),
    });
    unawaited(syncPosition());
  }

  Future<void> syncPosition() => _positionRequest ??= _syncPosition()
      .whenComplete(() => _positionRequest = null);

  Future<void> _syncPosition() async {
    try {
      do {
        var local = _read(_positionKey);
        final legacy = isReader ? null : prefs.getInt(positionKey);
        if (local == null && legacy != null && legacy >= 0) {
          local = {'version': 0, 'ms': legacy, 'op': _id()};
          await _write(_positionKey, local);
        }
        final op = local?['op'];
        final remote = await api.study(
          id,
          'position',
          op == null
              ? null
              : {
                  'version': local!['version'] as int,
                  'ms': local['ms'] as int,
                  'op': op as String,
                },
          grantId,
        );
        final version = remote['version'] as int;
        final ms = remote['ms'] as int;
        final latest = _read(_positionKey);
        // A seek during a read still belongs to the revision the player saw.
        if (op == null && latest?['op'] != null) continue;
        final stale = remote['conflict'] == true && remote['op'] != op;
        if (stale) positionConflict = true;
        final newer = !stale && op != null && latest?['ms'] != ms;
        await _write(_positionKey, {
          'version': version,
          'ms': newer ? latest!['ms'] : ms,
          if (newer) 'op': _id(),
        });
      } while (_dirtyPosition);
      _positionFailed = false;
    } catch (_) {
      _positionFailed = true;
    }
    notifyListeners();
  }

  Future<void> saveNotes(List<Annotation> items) async {
    final local = _read(_notesKey);
    final next = [
      for (final item in items) {...item, 'id': item['id'] ?? _id()},
    ];
    final discardOversize = notesTooLarge;
    notesTooLarge = false;
    await _write(_notesKey, {
      'version': local?['version'] ?? 0,
      'base': local?['base'] ?? local?['items'] ?? [],
      // Keep exactly one outstanding snapshot. Its reply may be lost even
      // though the server committed it. Coalesce later edits into items.
      if (!discardOversize && local?['base'] != null)
        'sending': local!['sending'] ?? local['items'],
      'items': next,
    });
    notifyListeners();
    unawaited(syncNotes());
  }

  Future<void> syncNotes() =>
      _notesRequest ??= _syncNotes().whenComplete(() => _notesRequest = null);

  Future<void> _syncNotes() async {
    if (notesTooLarge) return;
    try {
      if (!isReader &&
          !prefs.containsKey(_notesKey) &&
          prefs.containsKey('video.annotations.$id')) {
        final legacy = annotations(prefs, id);
        if (legacy.isNotEmpty) {
          await _write(_notesKey, {
            'version': 0,
            'base': [],
            'items': [
              for (final item in legacy) {...item, 'id': _id()},
            ],
          });
        }
      }
      // Bound conflict retries. The library timer resumes pending work.
      for (var attempt = 0; attempt < 3; attempt++) {
        final before = _read(_notesKey);
        final writing = before?['base'] != null;
        final sent = writing
            ? List<Annotation>.from(before!['sending'] ?? before['items'])
            : null;
        if (sent != null &&
            utf8
                    .encode(
                      jsonEncode({
                        'version': before!['version'],
                        'items': sent,
                      }),
                    )
                    .length >
                1 << 20) {
          notesTooLarge = true;
          break;
        }
        final remote = await api.study(
          id,
          !writing && before != null
              ? 'annotations?since=${before['version']}'
              : 'annotations',
          writing
              ? {'version': before!['version'] as int, 'items': sent!}
              : null,
          grantId,
        );
        final version = remote['version'] as int;
        final latest = _read(_notesKey);
        if (!writing && latest?['version'] == version) {
          if (latest?['base'] != null) continue;
          break;
        }
        final rows = List<Annotation>.from(remote['items'] as List);
        // An edit may have happened while the HTTP request was in flight.
        final ack =
            writing &&
            (remote['conflict'] != true ||
                (version == before!['version'] + 1 && _sameRows(sent!, rows)));
        final next = ack || latest?['base'] == null
            ? (ack ? List<Annotation>.from(latest!['items']) : rows)
            : mergeNotes(
                List<Annotation>.from(latest!['base']),
                List<Annotation>.from(latest['items']),
                rows,
              );
        final dirty = !_sameRows(next, rows);
        await _write(_notesKey, {
          'version': version,
          'items': next,
          if (dirty) 'base': rows,
        });
        if (!_dirtyNotes) break;
      }
      _notesFailed = _dirtyNotes;
    } catch (_) {
      _notesFailed = true;
    }
    notifyListeners();
  }
}

bool _sameRows(List<Annotation> a, List<Annotation> b) =>
    listEquals(a.map(_fields).toList(), b.map(_fields).toList());

Object _fields(Annotation a) =>
    (a['id'], a['name'], a['tab'], a['ms'], a['end']);

// Merge by stable identity, never by title or timeline offset. Keep both
// versions of a simultaneous edit. A deletion wins over an unchanged copy.
List<Annotation> mergeNotes(
  List<Annotation> base,
  List<Annotation> local,
  List<Annotation> remote,
) {
  Map<String, Annotation> index(List<Annotation> rows) => {
    for (final row in rows) row['id'] as String: row,
  };
  final old = index(base), here = index(local), there = index(remote);
  final result = <Annotation>[];
  for (final id in {...there.keys, ...here.keys}) {
    final a = here[id], b = there[id], original = old[id];
    if (mapEquals(a, original) || mapEquals(a, b)) {
      if (b != null) result.add(b);
    } else if (mapEquals(b, original)) {
      if (a != null) result.add(a);
    } else {
      if (b != null) result.add(b);
      if (a != null) result.add({...a, 'id': _id()});
    }
  }
  return result..sort((a, b) => (a['ms'] as int).compareTo(b['ms']));
}
