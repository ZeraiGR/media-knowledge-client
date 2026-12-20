import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'library_api.dart';

typedef PlanRows = Map<String, Map<String, dynamic>>;
PlanRows _rows(Map? rows) => (rows ?? {}).cast<String, Map<String, dynamic>>();

class ClipCollection {
  const ClipCollection(this.id, this.name, this.ids, [this.resume = '']);
  final String resume;
  final String id;
  final String name;
  final List<String> ids;
  Map<String, Object> toJson() => {
    'id': id,
    'name': name,
    'clips': ids,
    'resume': resume,
  };

  static Map<String, ClipCollection> read(List? rows) => {
    for (final row in rows ?? [])
      row['id'] as String: ClipCollection(
        row['id'],
        row['name'],
        List<String>.from(row['clips']),
        row['resume'] ?? '',
      ),
  };

  static Map<String, ClipCollection> merge(
    Map<String, ClipCollection> base,
    Map<String, ClipCollection> local,
    Map<String, ClipCollection> remote,
  ) {
    final result = <String, ClipCollection>{};
    for (final id in {...remote.keys, ...local.keys}) {
      final old = base[id], here = local[id], there = remote[id];
      if (old == null) {
        result[id] = there ?? here!;
        continue;
      }
      if (here == null || there == null) continue;
      final kept = old.ids
          .toSet()
          .intersection(here.ids.toSet())
          .intersection(there.ids.toSet());
      final moved = !listEquals(
        old.ids.where(kept.contains).toList(),
        there.ids.where(kept.contains).toList(),
      );
      final combined = moved
          ? {...there.ids, ...here.ids}
          : {...here.ids, ...there.ids};
      final original = old.ids.toSet();
      final step = there.resume == old.resume ? here.resume : there.resume;
      result[id] = ClipCollection(
        id,
        there.name == old.name ? here.name : there.name,
        combined
            .where((key) => !original.contains(key) || kept.contains(key))
            .toList(),
        combined.contains(step) &&
                (!original.contains(step) || kept.contains(step))
            ? step
            : '',
      );
    }
    return result;
  }
}

class _Progress {
  const _Progress(this.queue, this.history, [this.collections = const {}]);
  final Map<String, ClipCollection> collections;
  factory _Progress.read(Map json) => _Progress(
    List<String>.from(json['queue'] ?? []),
    _rows(json['history']),
    ClipCollection.read(json['collections']),
  );
  final List<String> queue;
  final PlanRows history;
  Map<String, Object> toJson() => {
    'queue': queue,
    'history': history,
    'collections': collections.values.map((c) => c.toJson()).toList(),
  };
  bool same(_Progress other) =>
      collections.length == other.collections.length &&
      collections.values.every(
        (c) =>
            other.collections[c.id]?.name == c.name &&
            other.collections[c.id]?.resume == c.resume &&
            listEquals(c.ids, other.collections[c.id]?.ids),
      ) &&
      listEquals(queue, other.queue) &&
      history.length == other.history.length &&
      history.entries.every((e) => mapEquals(e.value, other.history[e.key]));

  // Concurrent removals win. Preserve a local reorder unless the other
  // device also reordered, and append independent additions in their order.
  _Progress merge(_Progress base, _Progress remote, {bool migrating = false}) {
    if (same(base)) return remote;
    final old = base.queue.toSet(),
        here = queue.toSet(),
        there = remote.queue.toSet();
    final keep = old.intersection(here).intersection(there);
    final remoteMoved = !listEquals(
      base.queue.where(keep.contains).toList(),
      remote.queue.where(keep.contains).toList(),
    );
    final ordered = remoteMoved || migrating
        ? {...remote.queue, ...queue}
        : {...queue, ...remote.queue};
    final combined = {...remote.history};
    for (final entry in history.entries) {
      final id = entry.key, local = entry.value, other = combined[id];
      if (other == null) {
        if (!base.history.containsKey(id)) combined[id] = local;
      } else {
        final review = max<int>(local['reviewed'] ?? 0, other['reviewed'] ?? 0);
        combined[id] = {
          'completed': min<int>(local['completed'], other['completed']),
          if (review > 0) 'reviewed': review,
        };
      }
    }
    return _Progress(
      ordered.where((id) {
        if (old.contains(id)) return keep.contains(id);
        if (!there.contains(id) &&
            remote.history.containsKey(id) &&
            !history.containsKey(id)) {
          return false;
        }
        if (!here.contains(id) &&
            history.containsKey(id) &&
            !remote.history.containsKey(id)) {
          return false;
        }
        return true;
      }).toList(),
      combined,
      ClipCollection.merge(base.collections, collections, remote.collections),
    );
  }
}

class LearningPlan extends ChangeNotifier {
  LearningPlan(this.api, this.prefs) {
    final raw = prefs.getString(_key);
    if (raw != null) {
      final data = jsonDecode(raw);
      _revision = data['revision'];
      _base = _Progress.read(data['base']);
      _local = _Progress.read(data);
      clips = _rows(data['clips']);
    } else if (!prefs.containsKey('plan.migrated')) {
      _local = _Progress(
        (prefs.getStringList('plannedVideos') ?? []).toSet().toList(),
        {
          for (final key in prefs.getKeys().where(
            (k) => k.startsWith('completed.'),
          ))
            if (prefs.get(key) case final int time when time > 0)
              key.substring('completed.'.length): {'completed': time},
        },
      );
      _save();
      prefs.setString('plan.migrated', api.origin.origin);
    }
  }

  final SharedPreferences prefs;
  final LibraryApi api;
  String get _key => 'plan.v1.${api.origin.origin}';
  int? _revision;
  _Progress _base = const _Progress([], {}), _local = const _Progress([], {});
  PlanRows clips = {};
  List<String> get queue => _local.queue;
  Map<String, ClipCollection> get collections => _local.collections;
  Iterable<String> get _references sync* {
    yield* queue;
    yield* history.keys;
    for (final group in collections.values) {
      yield* group.ids;
    }
  }

  String? checkName(String name, {String? except}) {
    if (name.trim().isEmpty) return 'Введите название подборки';
    if (name.trim().runes.length > 120) return 'Используйте до 120 символов';
    if (collections.values.any(
      (c) =>
          c.id != except && c.name.toLowerCase() == name.trim().toLowerCase(),
    )) {
      return 'Подборка с таким названием уже есть';
    }
    return null;
  }

  String createCollection(String name, String key, Map<String, dynamic> clip) {
    if (checkName(name) != null) throw ArgumentError('Invalid collection name');
    clips[key] = clip;
    return _create(name, [key]);
  }

  String _create(String name, List<String> ids) {
    final rng = Random.secure();
    final id = List.generate(
      16,
      (_) => rng.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    _store(ClipCollection(id, name.trim(), ids));
    return id;
  }

  void renameCollection(String id, String name) {
    final c = collections[id];
    if (c == null ||
        checkName(name, except: id) != null ||
        c.name == name.trim()) {
      return;
    }
    _store(ClipCollection(id, name.trim(), c.ids, c.resume));
  }

  String? copyCollection(String id, String name) {
    final c = collections[id];
    if (c == null || checkName(name) != null) return null;
    return _create(name, [...c.ids]);
  }

  void deleteCollection(String id) {
    if (!collections.containsKey(id)) return;
    _change(_Progress(queue, history), groups: {...collections}..remove(id));
  }

  bool addClip(String id, String key, Map<String, dynamic> clip) {
    final c = collections[id];
    if (c == null || c.ids.contains(key)) return false;
    clips[key] = clip;
    _store(ClipCollection(id, c.name, [...c.ids, key], c.resume));
    return true;
  }

  void removeClip(String id, String key) {
    final c = collections[id];
    if (c == null || !c.ids.contains(key)) return;
    _store(
      ClipCollection(
        id,
        c.name,
        [...c.ids]..remove(key),
        key == c.resume ? '' : c.resume,
      ),
    );
  }

  void moveClip(String id, String key, int to) {
    final c = collections[id];
    if (c == null || !c.ids.contains(key) || to < 0 || to >= c.ids.length) {
      return;
    }
    final next = [...c.ids]..remove(key);
    next.insert(to, key);
    _store(ClipCollection(id, c.name, next, c.resume));
  }

  void saveStep(String id, String key) {
    final c = collections[id];
    if (_closed ||
        c == null ||
        key == c.resume ||
        (key.isNotEmpty && !c.ids.contains(key))) {
      return;
    }
    _store(ClipCollection(id, c.name, c.ids, key));
  }

  void _store(ClipCollection c) =>
      _change(_Progress(queue, history), groups: {...collections, c.id: c});
  PlanRows get history => _local.history;
  bool get pending => !_local.same(_base);
  bool failed = false, _closed = false;
  Future<void>? _request;
  int last(String id) =>
      history[id]?['reviewed'] ?? history[id]?['completed'] ?? 0;

  void toggle(String id, {Map<String, dynamic>? clip}) {
    if (clip != null) clips[id] = clip;
    final next = [...queue];
    if (!next.remove(id)) next.add(id);
    _change(_Progress(next, history));
  }

  void move(String id, String target) {
    final from = queue.indexOf(id), to = queue.indexOf(target);
    if (from < 0 || to < 0 || from == to) return;
    final next = [...queue];
    next.insert(to, next.removeAt(from));
    _change(_Progress(next, history));
  }

  List<String> get today => queue.where(clips.containsKey).toList();

  void assess(String id, {required bool mastered}) {
    if (!clips.containsKey(id)) return;
    if (!mastered) {
      if (!queue.contains(id)) toggle(id);
      return;
    }
    if (!queue.contains(id) && history.containsKey(id)) return;
    _finish(id);
  }

  void complete(String id) {
    if (!queue.contains(id)) return;
    _finish(id);
  }

  void _finish(String id) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final prior = history[id];
    _change(
      _Progress([...queue]..remove(id), {
        ...history,
        id: prior == null
            ? {'completed': now}
            : {...prior, 'reviewed': max(now, last(id))},
      }),
    );
  }

  void forget(Set<String> ids) {
    bool removed(String key) => ids.contains(key.split(':').first);
    clips.removeWhere((k, _) => removed(k));
    _change(
      _Progress(
        [...queue]..removeWhere(removed),
        {...history}..removeWhere((k, _) => removed(k)),
      ),
    );
  }

  void _change(_Progress next, {Map<String, ClipCollection>? groups}) {
    _local = _Progress(next.queue, next.history, groups ?? collections);
    _save();
    notifyListeners();
    unawaited(refresh());
  }

  void _save() {
    prefs.setString(
      _key,
      jsonEncode({
        ..._local.toJson(),
        'revision': _revision,
        'base': _base.toJson(),
        'clips': clips,
      }),
    );
    if (prefs.getString('plan.migrated') == api.origin.origin) {
      prefs.setStringList(
        'plannedVideos',
        queue.where((k) => !k.contains(':')).toList(),
      );
    }
  }

  bool _waitingForNotes(String key) {
    if (!key.contains(':')) return false;
    final raw = prefs.getString('study.notes.${key.split(':').first}');
    return raw != null && jsonDecode(raw)['base'] != null;
  }

  Future<void> refresh() =>
      _request ??= _sync().whenComplete(() => _request = null);

  Future<void> _sync() async {
    final previous = failed;
    try {
      for (var attempt = 0; attempt < 4 && !_closed; attempt++) {
        final sent = _local;
        final write = _revision != null && pending;
        if (write && _references.any(_waitingForNotes)) break;
        final response = write
            ? await api.plan(data: {'revision': _revision!, ...sent.toJson()})
            : await api.plan(since: _revision);
        if (_closed) return;
        if (response['revision'] is! int) {
          throw const FormatException('Missing plan revision');
        }
        final revision = response['revision'] as int;
        if (response.containsKey('queue')) {
          if (!response.containsKey('collections') &&
              (collections.isNotEmpty || _base.collections.isNotEmpty)) {
            throw const FormatException(
              'Update the server before syncing collections',
            );
          }
          final remote = _Progress.read(response);
          final ack = write && response['conflict'] != true;
          _local = _local.merge(
            ack ? sent : _base,
            remote,
            migrating: _revision == null,
          );
          _base = remote;
          _revision = revision;
          final updated = _rows(response['clips']);
          for (final key in _references.where(_waitingForNotes)) {
            if (clips[key] != null) updated[key] = clips[key]!;
          }
          clips = updated;
          _save();
          notifyListeners();
        } else if (revision != _revision || write) {
          throw const FormatException('Invalid plan');
        }
        if (!pending) break;
      }
    } on Object {
      // The next library refresh retries using the persisted base.
    }
    failed = pending;
    if (!_closed && failed != previous) notifyListeners();
  }

  @override
  void dispose() {
    _closed = true;
    super.dispose();
  }
}
