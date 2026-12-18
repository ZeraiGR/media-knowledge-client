import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'design.dart';

class RecordNotes extends StatefulWidget {
  const RecordNotes({
    super.key,
    required this.id,
    required this.title,
    required this.prefs,
    required this.position,
    required this.seek,
  });
  final String id, title;
  final SharedPreferences prefs;
  final Duration Function() position;
  final ValueChanged<double> seek;
  @override
  State<RecordNotes> createState() => _RecordNotesState();
}

class _RecordNotesState extends State<RecordNotes> {
  static const tabs = ['Заметки', 'Метки', 'Фрагменты'];
  int tab = 0;
  String get key => 'video.annotations.${widget.id}';
  late final items = [
    for (final entry in widget.prefs.getStringList(key) ?? <String>[])
      jsonDecode(entry) as Map<String, dynamic>,
  ];
  String stamp(int ms) =>
      '${ms ~/ 60000}:${(ms ~/ 1000 % 60).toString().padLeft(2, "0")}';
  Future<void> persist(List<Map<String, dynamic>> next) async {
    next.sort((a, b) => (a['ms'] as int).compareTo(b['ms']));
    final ok = await widget.prefs.setStringList(
      key,
      next.map(jsonEncode).toList(),
    );
    if (!mounted) return;
    if (ok) {
      setState(() {
        items
          ..clear()
          ..addAll(next);
      });
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Не удалось сохранить изменения.')),
      );
    }
  }

  Future<void> add() async {
    final ms = widget.position().inMilliseconds;
    var name = '';
    final entry = await panel<Map<String, dynamic>>(
      context,
      ['Новая заметка', 'Новая метка', 'Новый фрагмент'][tab],
      Builder(
        builder: (ctx) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FieldLabel('Начало · ${stamp(ms)}'),
            TextField(
              autofocus: true,
              maxLines: 3,
              decoration: InputDecoration(
                hintText: tab == 0 ? 'Текст заметки' : 'Название',
              ),
              onChanged: (s) => name = s.trim(),
            ),
            const SizedBox(height: 12),
            if (tab == 2)
              const Text(
                'Нажмите «Сохранить» в конце фрагмента во время воспроизведения.',
              ),
            FilledButton(
              onPressed: () {
                final end = widget.position().inMilliseconds;
                if (tab == 2 && end <= ms) return;
                Navigator.pop(ctx, {
                  'ms': ms,
                  'tab': tab,
                  'name': name.isEmpty ? stamp(ms) : name,
                  if (tab == 2) 'end': end,
                });
              },
              child: const Text('Сохранить'),
            ),
          ],
        ),
      ),
    );
    if (entry != null && mounted) await persist([...items, entry]);
  }

  @override
  Widget build(BuildContext context) {
    final visible = items.where((e) => e['tab'] == tab);
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
      children: [
        Text(
          widget.title,
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 14),
        const Divider(),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (int i = 0; i < tabs.length; i++)
                  TextButton(
                    onPressed: () => setState(() => tab = i),
                    style: TextButton.styleFrom(
                      backgroundColor: i == tab
                          ? const Color(0x33ffbe60)
                          : null,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(6),
                      ),
                    ),
                    child: Text(
                      '${tabs[i]}  ${items.where((e) => e["tab"] == i).length}',
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
              ],
            ),
          ),
        ),
        const Divider(),
        const SizedBox(height: 14),
        Row(
          children: [
            Expanded(
              child: Text(
                '${tabs[tab]} к записи',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
            IconButton(
              tooltip: 'Добавить',
              onPressed: add,
              icon: const Icon(LucideIcons.plus, size: 18),
            ),
          ],
        ),
        for (final e in visible) ...[
          InkWell(
            onTap: () => widget.seek((e['ms'] as int).toDouble()),
            child: Row(
              children: [
                Text(stamp(e['ms']), style: const TextStyle(fontSize: 11)),
                const SizedBox(width: 16),
                Expanded(
                  child: Text(
                    e['end'] == null
                        ? e['name']
                        : '${e["name"]} · до ${stamp(e["end"])}',
                  ),
                ),
                IconButton(
                  tooltip: 'Удалить',
                  onPressed: () => persist([...items]..remove(e)),
                  icon: const Icon(LucideIcons.trash2, size: 14),
                ),
              ],
            ),
          ),
          const Divider(),
        ],
      ],
    );
  }
}
