import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'library_api.dart';

typedef PlanRows = Map<String, Map<String, dynamic>>;
PlanRows _rows(Map? rows) => (rows ?? {}).cast<String, Map<String, dynamic>>();

class _Progress {
  const _Progress(this.queue, this.history);
  factory _Progress.read(Map json) =>
      _Progress(List<String>.from(json['queue'] ?? []), _rows(json['history']));
  final List<String> queue;
  final PlanRows history;
  Map<String, Object> toJson() => {'queue': queue, 'history': history};
  bool same(_Progress other) =>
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

  void complete(String id) {
    if (!queue.contains(id)) return;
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

  void _change(_Progress next) {
    _local = next;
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
        if (write && [...queue, ...history.keys].any(_waitingForNotes)) break;
        final response = write
            ? await api.plan(data: {'revision': _revision!, ...sent.toJson()})
            : await api.plan(since: _revision);
        if (_closed) return;
        if (response['revision'] is! int) {
          throw const FormatException('Missing plan revision');
        }
        final revision = response['revision'] as int;
        if (response.containsKey('queue')) {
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
          for (final key in [
            ...queue,
            ...history.keys,
          ].where(_waitingForNotes)) {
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
