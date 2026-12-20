import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'library_api.dart';
import 'owner_profile.dart';
import 'record_timeline.dart';
import 'transcript_search.dart';

typedef TranscriptSnapshot = ({int version, List<Annotation> items});

// Owner only. One preference commits the text, base revision and pending flag
// together, including after a restart without access to the private server.
class TranscriptSync extends ChangeNotifier {
  TranscriptSync(this.api, this.prefs, this.id) {
    final raw = prefs.getString(_key) ?? prefs.getString(_unboundKey);
    if (raw != null) {
      final stored = jsonDecode(raw) as Map<String, dynamic>;
      version = stored['version'];
      items = List<Annotation>.from(stored['items']);
      pending = stored['pending'];
    } else if (_originalServer) {
      items = [
        for (final row in readTranscript(prefs, id))
          {'ms': row.ms, 'name': row.text},
      ];
      pending = items.isNotEmpty;
    }
  }

  final LibraryApi api;
  final SharedPreferences prefs;
  final String id;
  String get _unboundKey => 'transcript.${api.origin.origin}.local.$id';
  String get _key => api.accountId == null
      ? _unboundKey
      : 'transcript.${api.origin.origin}.${api.accountId}.$id';
  bool get _originalServer =>
      (prefs.getString(OwnerProfile.legacyOrigin) ??
          prefs.getString('serverUrl') ??
          api.origin.origin) ==
      api.origin.origin;

  int version = 0;
  List<Annotation> items = [];
  bool pending = false;
  bool tooLarge = false;
  TranscriptSnapshot? conflict;
  Future<void>? _request;
  bool _closed = false;
  Future<void> _writes = Future.value();

  // Serialize local commits, but never block typing on a network request.
  Future<void> _commit(Future<void> Function() write) {
    final result = _writes.then((_) => write());
    _writes = result.catchError((Object _) {});
    return result;
  }

  @override
  void dispose() {
    _closed = true;
    super.dispose();
  }

  Future<void> _store(List<Annotation> rows, int revision, bool dirty) async {
    final data = jsonEncode({
      'version': revision,
      'items': rows,
      'pending': dirty,
    });
    final key = _key;
    final saved = await prefs.setString(key, data);
    if (!saved) throw const FormatException('Transcript write failed');
    if (_closed) return;
    items = rows;
    version = revision;
    pending = dirty;
    conflict = null;
    tooLarge = false;
    notifyListeners();
    // Only retire the previous format after the scoped copy is durable.
    if (key != _unboundKey && prefs.containsKey(_unboundKey)) {
      await prefs.remove(_unboundKey);
    }
    if (_originalServer && prefs.containsKey('video.transcript.$id')) {
      await prefs.remove('video.transcript.$id');
    }
  }

  Future<void> save(List<Annotation> rows, {int? baseVersion}) async {
    final base = baseVersion ?? version;
    await _commit(() => _store(rows, base, true));
    unawaited(refresh(version));
  }

  Future<void> resolve(
    TranscriptSnapshot snapshot, {
    required bool keepLocal,
  }) async {
    await _commit(() async {
      if (conflict != snapshot) return;
      await _store(
        keepLocal ? items : snapshot.items,
        snapshot.version,
        keepLocal,
      );
    });
    if (keepLocal) unawaited(refresh(version));
  }

  Future<void> refresh(int remoteVersion) {
    final active = _request;
    if (active != null) return active;
    if (_closed ||
        api.accountId == null ||
        tooLarge ||
        (!pending && remoteVersion <= version) ||
        (conflict != null && remoteVersion <= conflict!.version)) {
      return Future.value();
    }
    return _request = _sync().whenComplete(() => _request = null);
  }

  Future<void> _sync() async {
    final sent = items;
    final sending = pending;
    final base = version;
    try {
      final payload = {'version': base, 'items': sent};
      if (sending && utf8.encode(jsonEncode(payload)).length > 1 << 20) {
        tooLarge = true;
        notifyListeners();
        return;
      }
      final result = await api.study(
        id,
        'transcript',
        sending ? payload : null,
      );
      await _commit(() async {
        if (_closed) return;
        final next = result['version'] as int;
        if (sending && result['conflict'] != true) {
          if (next != base + 1) throw const FormatException();
          // Another local edit can arrive while a POST is in flight.
          await _store(items, next, items != sent);
          return;
        }
        if (items != sent || version != base || next < base) return;
        final remote = List<Annotation>.from(result['items']);
        if (next <= 0 ||
            remote.isEmpty ||
            remote.any(
              (row) =>
                  row['ms'] is! int ||
                  row['ms'] < 0 ||
                  row['name'] is! String ||
                  (row['name'] as String).trim().isEmpty,
            )) {
          throw const FormatException();
        }
        if (sending &&
            (remote.length != sent.length ||
                remote.indexed.any(
                  (pair) => !mapEquals(pair.$2, sent[pair.$1]),
                ))) {
          conflict = (version: next, items: remote);
          notifyListeners();
          return;
        }
        // Identical content also covers retry after a lost POST response.
        await _store(sending ? sent : remote, next, false);
      });
    } catch (_) {
      // The next successful library refresh will retry, including after restart.
    }
  }
}
