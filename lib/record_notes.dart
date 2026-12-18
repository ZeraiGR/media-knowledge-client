import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'design.dart';
import 'fragment_editor.dart';

class RecordNotes extends StatefulWidget {
  const RecordNotes({
    super.key,
    required this.id,
    required this.title,
    required this.prefs,
    required this.position,
    required this.seek,
    required this.editClip,
    required this.playClip,
    required this.initialTab,
    required this.onTab,
  });
  final String id, title;
  final int initialTab;
  final ValueChanged<int> onTab;
  final SharedPreferences prefs;
  final Duration Function() position;
  final ValueChanged<double> seek;
  final Future<Map<String, dynamic>?> Function(Map<String, dynamic>?) editClip;
  final void Function(int, int) playClip;
  @override
  State<RecordNotes> createState() => _RecordNotesState();
}

class _RecordNotesState extends State<RecordNotes> {
  static const tabs = ['Заметки', 'Метки', 'Фрагменты'];
  late int tab = widget.initialTab;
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

  Future<void> edit([Map<String, dynamic>? original]) async {
    final entry = await widget.editClip(original);
    if (!mounted || entry == null) return;
    await persist([...items.where((e) => e != original), entry]);
  }

  Future<void> add() async {
    if (tab == 2) return edit();
    final ms = widget.position().inMilliseconds;
    var name = '';
    final entry = await panel<Map<String, dynamic>>(
      context,
      ['Новая заметка', 'Новая метка'][tab],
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
            FilledButton(
              onPressed: () {
                Navigator.pop(ctx, {
                  'ms': ms,
                  'tab': tab,
                  'name': name.isEmpty ? stamp(ms) : name,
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
                    onPressed: () {
                      widget.onTab(i);
                      setState(() => tab = i);
                    },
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
            onTap: () => tab == 2
                ? widget.playClip(e['ms'], e['end'])
                : widget.seek((e['ms'] as int).toDouble()),
            child: Row(
              children: [
                if (tab == 2)
                  const Icon(LucideIcons.play, size: 16)
                else
                  Text(stamp(e['ms']), style: const TextStyle(fontSize: 11)),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(e['name']),
                      if (tab == 2)
                        Text(
                          '${clipTime(e["ms"])}–${clipTime(e["end"])}',
                          style: const TextStyle(fontSize: 12),
                        ),
                    ],
                  ),
                ),
                if (tab == 2)
                  IconButton(
                    tooltip: 'Редактировать фрагмент',
                    onPressed: () => edit(e),
                    icon: const Icon(LucideIcons.pencil, size: 16),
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
