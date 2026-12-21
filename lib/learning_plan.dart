import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'library_api.dart';

typedef PlanEdit = ({String title, String detail});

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

// SM-2 intervals, with a ten-minute retry after a missed recall.
// Ease is in hundredths. The due timestamp travels unchanged across devices.
typedef ReviewStep = ({int answered, int due, int days, int ease, int grade});

ReviewStep nextReview(ReviewStep? prior, int grade, DateTime now) {
  if (!const [1, 3, 4, 5].contains(grade)) throw ArgumentError.value(grade);
  final ease = prior?.ease ?? 250;
  final interval = prior?.days ?? 0;
  final days = grade == 1
      ? 0
      : interval == 0
      ? 1
      : interval == 1
      ? 6
      : min(3650, (interval * ease + 99) ~/ 100);
  final next = days == 0
      ? now.add(const Duration(minutes: 10))
      : now.add(Duration(days: days));
  final adjustment = switch (grade) {
    3 => -14,
    5 => 10,
    _ => 0,
  };
  return (
    answered: now.millisecondsSinceEpoch,
    due: next.millisecondsSinceEpoch,
    days: days,
    ease: (ease + adjustment).clamp(130, 300),
    grade: grade,
  );
}

class _Progress {
  const _Progress(
    this.queue,
    this.history, [
    this.collections = const {},
    this.reviews = const {},
  ]);
  final Map<String, ReviewStep> reviews;
  final Map<String, ClipCollection> collections;
  factory _Progress.read(Map json) => _Progress(
    List<String>.from(json['queue'] ?? []),
    _rows(json['history']),
    ClipCollection.read(json['collections']),
    {
      for (final e in _rows(json['reviews']).entries)
        e.key: (
          answered: e.value['answered'],
          due: e.value['due'],
          days: e.value['days'],
          ease: e.value['ease'],
          grade: e.value['grade'],
        ),
    },
  );
  final List<String> queue;
  final PlanRows history;
  Map<String, Object> toJson() => {
    'queue': queue,
    'history': history,
    if (reviews.isNotEmpty)
      'reviews': reviews.map(
        (id, r) => MapEntry(id, {
          'answered': r.answered,
          'due': r.due,
          'days': r.days,
          'ease': r.ease,
          'grade': r.grade,
        }),
      ),
    'collections': collections.values.map((c) => c.toJson()).toList(),
  };
  bool same(_Progress other) =>
      mapEquals(reviews, other.reviews) &&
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
    // Each answer sets an absolute next step. Do not advance twice when
    // both devices answered the same prompt before they reconnected.
    final schedule = {...remote.reviews};
    for (final id in {...base.reviews.keys, ...reviews.keys}) {
      if (base.reviews[id] == reviews[id]) continue;
      if (reviews[id] == null) {
        schedule.remove(id);
      } else if (remote.reviews[id] == base.reviews[id]) {
        schedule[id] = reviews[id]!;
      }
    }
    schedule.removeWhere((key, _) => !combined.containsKey(key));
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
      schedule,
    );
  }
}

class LearningPlan extends ChangeNotifier {
  LearningPlan(this.api, this.prefs, {this.titleFor}) {
    final raw = prefs.getString(_key);
    if (raw != null) {
      final data = jsonDecode(raw);
      _revision = data['revision'];
      _base = _Progress.read(data['base']);
      _local = _Progress.read(data);
      clips = _rows(data['clips']);
      final names = data['pendingNames'];
      if (names is Map) _pendingNames.addAll(names.cast<String, String>());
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
  Map<String, ReviewStep> get reviews => _local.reviews;
  void rateReview(String key, int grade, {DateTime? at}) {
    final item = history[key];
    if (item == null) return;
    final now = at ?? DateTime.now();
    final previous = reviews[key];
    if (previous != null && previous.due > now.millisecondsSinceEpoch) return;
    final step = nextReview(previous, grade, now);
    final updated = {...history};
    if (grade >= 3) {
      updated[key] = {...item, 'reviewed': max(last(key), step.answered)};
    }
    _change(_Progress(queue, updated), schedule: {...reviews, key: step});
  }

  void stopReview(String key) {
    if (reviews.containsKey(key)) {
      _change(_Progress(queue, history), schedule: {...reviews}..remove(key));
    }
  }

  PlanRows get history => _local.history;
  bool get pending => !_local.same(_base);
  // Compare the unsent snapshot to the server revision, never to the last tap.
  // Toggling a change back before a retry removes it from the summary.
  List<PlanEdit> get edits {
    final edits = <PlanEdit>[];
    final before = _base.queue.toSet();
    final after = queue.toSet();
    for (final key in {
      ...queue,
      ...before,
      ...history.keys,
      ..._base.history.keys,
    }) {
      final old = _base.history[key], current = history[key];
      final details = <String>[];
      if (!mapEquals(old, current)) {
        details.add(
          current == null
              ? 'Удалена отметка о прохождении'
              : old != null
              ? 'Отмечено повторение'
              : key.contains(':')
              ? 'Освоено'
              : 'Пройдено',
        );
      }
      if (!before.contains(key) && after.contains(key)) {
        details.add(
          key.contains(':') ? 'Повторить сегодня' : 'Добавлено в очередь',
        );
      } else if (before.contains(key) &&
          !after.contains(key) &&
          details.isEmpty) {
        details.add('Убрано из очереди');
      }
      if (_base.reviews[key] != reviews[key]) {
        details.add(
          reviews.containsKey(key)
              ? 'Назначено повторение'
              : 'Повторения отключены',
        );
      }
      if (details.isNotEmpty) {
        edits.add((title: _title(key), detail: details.join(' · ')));
      }
    }
    if (!listEquals(
      _base.queue.where(after.contains).toList(),
      queue.where(before.contains).toList(),
    )) {
      edits.add((title: 'Очередь', detail: 'Изменён порядок материалов'));
    }
    for (final id in {...collections.keys, ..._base.collections.keys}) {
      final prev = _base.collections[id], group = collections[id];
      final details = <String>[];
      if (group == null) {
        details.add('Подборка удалена');
      } else {
        if (prev == null) {
          details.add('Новая подборка');
        } else {
          if (group.name != prev.name) {
            details.add('Переименовано из «${prev.name}»');
          }
          if (!listEquals(group.ids, prev.ids)) {
            details.add('Изменены фрагменты или их порядок');
          }
        }
        if (group.resume != (prev?.resume ?? '')) {
          details.add(
            group.resume.isEmpty
                ? 'Сброшено продолжение'
                : 'Продолжить с «${_title(group.resume)}»',
          );
        }
      }
      if (details.isNotEmpty) {
        edits.add((
          title: group?.name ?? prev!.name,
          detail: details.join(' · '),
        ));
      }
    }
    return edits;
  }

  String _title(String key) {
    final clip = clips[key]?['name'];
    if (clip is String && clip.isNotEmpty) return clip;
    return titleFor?.call(key) ??
        _pendingNames[key] ??
        (key.contains(':') ? 'Фрагмент' : 'Материал');
  }

  bool get syncing => _request != null;
  bool get awaitingConfirmation => pending || _writing;
  bool waitingForNotes = false;
  bool _writing = false;
  final String? Function(String key)? titleFor;
  final _pendingNames = <String, String>{};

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

  void _change(
    _Progress next, {
    Map<String, ClipCollection>? groups,
    Map<String, ReviewStep>? schedule,
  }) {
    final kept = {...(schedule ?? reviews)}
      ..removeWhere((id, _) => !next.history.containsKey(id));
    _local = _Progress(next.queue, next.history, groups ?? collections, kept);
    _save();
    notifyListeners();
    unawaited(refresh());
  }

  void _save() {
    // Only keep names needed for offline summaries, scoped to this server.
    final previous = _base.queue.toSet(), next = queue.toSet();
    final keys = <String>{
      for (final key in {...reviews.keys, ..._base.reviews.keys})
        if (reviews[key] != _base.reviews[key]) key,
      ...previous.difference(next),
      ...next.difference(previous),
      for (final key in {...history.keys, ..._base.history.keys})
        if (!mapEquals(history[key], _base.history[key])) key,
    };
    _pendingNames.removeWhere((key, _) => !keys.contains(key));
    for (final key in keys) {
      if (key.contains(':')) continue;
      final name = titleFor?.call(key);
      if (name != null) _pendingNames[key] = name;
    }
    prefs.setString(
      _key,
      jsonEncode({
        ..._local.toJson(),
        'revision': _revision,
        'base': _base.toJson(),
        'clips': clips,
        if (_pendingNames.isNotEmpty) 'pendingNames': _pendingNames,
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

  Future<void> refresh() {
    if (_closed) return Future.value();
    final current = _request;
    if (current != null) return current;
    final startPending = pending;
    final request = _request = _sync().whenComplete(() {
      _request = null;
      _writing = false;
      if (!_closed && (pending || startPending)) notifyListeners();
    });
    if (startPending) notifyListeners();
    return request;
  }

  Future<void> _sync() async {
    final previous = failed;
    try {
      for (var attempt = 0; attempt < 4 && !_closed; attempt++) {
        final sent = _local;
        final write = _revision != null && pending;
        waitingForNotes = write && _references.any(_waitingForNotes);
        if (waitingForNotes) break;
        _writing = write;
        final response = write
            ? await api.plan(
                data: {
                  'revision': _revision!,
                  ...sent.toJson(),
                  if (sent.reviews.isEmpty && _base.reviews.isNotEmpty)
                    'reviews': <String, Object>{},
                },
              )
            : await api.plan(since: _revision);
        _writing = false;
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
          if (!response.containsKey('reviews') &&
              (reviews.isNotEmpty || _base.reviews.isNotEmpty)) {
            throw const FormatException(
              'Update the server before syncing reviews',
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
