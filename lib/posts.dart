import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'design.dart';
import 'library_api.dart';
import 'record_links.dart';

String postExcerpt(String text) => String.fromCharCodes(text.runes.take(360))
    .replaceAll(RegExp(r'^(?:#{1,3}|>|-) +', multiLine: true), '')
    .replaceAll(RegExp(r'\*\*|__|\+\+|~~~'), '')
    .trim();

class _Underline extends md.InlineSyntax {
  _Underline() : super(r'\+\+([^+\n]+)\+\+');
  @override
  bool onMatch(md.InlineParser parser, Match match) {
    parser.addNode(md.Element.text('u', match[1]!));
    return true;
  }
}

class _UnderlinedText extends MarkdownElementBuilder {
  @override
  Widget visitElementAfterWithContext(
    BuildContext context,
    md.Element element,
    TextStyle? preferredStyle,
    TextStyle? parentStyle,
  ) => Text(
    element.textContent,
    style: (parentStyle ?? const TextStyle()).copyWith(
      decoration: TextDecoration.underline,
    ),
  );
}

class PostPage extends StatefulWidget {
  const PostPage({
    super.key,
    required this.api,
    required this.chatId,
    required this.id,
    required this.editing,
    this.localPost,
    required this.onSaved,
    required this.prefs,
    required this.follow,
  });
  final LibraryApi api;
  final String chatId;
  final String? id;
  final bool editing;
  final VideoEntry? localPost;
  final SharedPreferences prefs;
  final ValueChanged<VideoEntry> onSaved;
  final ValueChanged<String> follow;
  @override
  State<PostPage> createState() => _PostPageState();
}

class _PostPageState extends State<PostPage> {
  final title = TextEditingController(), body = TextEditingController();
  final focus = FocusNode();
  final undo = UndoHistoryController();
  late bool editing = widget.editing;
  bool preview = false, loading = false, saving = false;
  VideoEntry? saved;
  String? error;
  bool get dirty =>
      title.text != (saved?.title ?? '') ||
      body.text != (saved?.description ?? '');
  @override
  void initState() {
    super.initState();
    if (widget.localPost != null) {
      saved = widget.localPost;
      fill();
    } else if (widget.id != null) {
      load();
    }
  }

  void fill() {
    title.text = saved!.title;
    body.text = saved!.description;
  }

  Future<void> load() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final post = await widget.api.post(widget.id!);
      if (!mounted) return;
      saved = post;
      fill();
    } catch (_) {
      error = 'Не удалось открыть пост. Проверьте подключение к медиатеке.';
    }
    if (mounted) setState(() => loading = false);
  }

  @override
  void dispose() {
    title.dispose();
    body.dispose();
    focus.dispose();
    undo.dispose();
    super.dispose();
  }

  Future<void> leave() async {
    if (saving) return;
    if (editing && dirty && !await confirmDiscard(context)) return;
    if (!mounted) return;
    if (editing && !widget.editing && saved != null) {
      setState(() {
        fill();
        editing = false;
        preview = false;
        error = null;
      });
      return;
    }
    Navigator.pop(context);
  }

  Future<void> save() async {
    if (saving) return;
    if (title.text.trim().isEmpty || body.text.trim().isEmpty) {
      setState(() {
        preview = false;
        error = title.text.trim().isEmpty
            ? 'Добавьте заголовок поста'
            : 'Напишите текст поста';
      });
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() {
      saving = true;
      error = null;
    });
    try {
      final result = await widget.api.savePost(
        widget.chatId,
        title.text.trim(),
        body.text,
        id: widget.id,
      );
      if (!mounted) return;
      widget.onSaved(result);
      if (widget.editing) {
        Navigator.pop(context);
        return;
      }
      setState(() {
        saved = result;
        fill();
        editing = false;
        preview = false;
        saving = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          saving = false;
          error = e is LibraryError
              ? e.message
              : 'Не удалось сохранить пост. Проверьте соединение и повторите попытку.';
        });
      }
    }
  }

  void format(String left, [String right = '', bool block = false]) {
    final value = body.text;
    final selection = body.selection;
    var start = selection.isValid ? selection.start : value.length;
    var end = selection.isValid ? selection.end : value.length;
    if (block) {
      start = start == 0 ? 0 : value.lastIndexOf('\n', start - 1) + 1;
      final stop = value.indexOf('\n', end);
      end = stop < 0 ? value.length : stop;
    }
    final text = value.substring(start, end);
    if (block && right.isEmpty) {
      final lines = text.split('\n');
      final prefix = RegExp(r'^(?:#{2,3}|>|-|[0-9]+\.) ');
      final clear = lines.every(
        (line) => left == '1. '
            ? RegExp(r'^[0-9]+\. ').hasMatch(line)
            : line.startsWith(left),
      );
      final updated = [
        for (final (i, line) in lines.indexed)
          (clear
                  ? ''
                  : left == '1. '
                  ? '${i + 1}. '
                  : left) +
              line.replaceFirst(prefix, ''),
      ].join('\n');
      body.value = TextEditingValue(
        text: value.replaceRange(start, end, updated),
        selection: TextSelection.collapsed(offset: start + updated.length),
      );
      focus.requestFocus();
      return;
    }
    if (right.isNotEmpty &&
        value.substring(0, start).endsWith(left) &&
        value.substring(end).startsWith(right)) {
      body.value = TextEditingValue(
        text: value.replaceRange(start - left.length, end + right.length, text),
        selection: TextSelection(
          baseOffset: start - left.length,
          extentOffset: end - left.length,
        ),
      );
      focus.requestFocus();
      return;
    }
    final unwrap =
        text.length >= left.length + right.length &&
        text.startsWith(left) &&
        text.endsWith(right);
    final inside = unwrap
        ? text.substring(left.length, text.length - right.length)
        : text;
    final replacement = unwrap ? inside : left + inside + right;
    final cursor = start + (unwrap ? 0 : left.length);
    body.value = TextEditingValue(
      text: value.replaceRange(start, end, replacement),
      selection: TextSelection(
        baseOffset: cursor,
        extentOffset: cursor + inside.length,
      ),
    );
    focus.requestFocus();
  }

  Widget toolbar() {
    Widget action(String name, IconData icon, VoidCallback? run) =>
        IconButton(tooltip: name, icon: Icon(icon, size: 18), onPressed: run);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          action(
            'Заголовок второго уровня',
            LucideIcons.heading2,
            () => format('## ', '', true),
          ),
          action(
            'Заголовок третьего уровня',
            LucideIcons.heading3,
            () => format('### ', '', true),
          ),
          action('Полужирный', LucideIcons.bold, () => format('**', '**')),
          action('Курсив', LucideIcons.italic, () => format('_', '_')),
          action(
            'Подчёркнутый',
            LucideIcons.underline,
            () => format('++', '++'),
          ),
          action(
            'Маркированный список',
            LucideIcons.list,
            () => format('- ', '', true),
          ),
          action(
            'Нумерованный список',
            LucideIcons.listOrdered,
            () => format('1. ', '', true),
          ),
          action('Цитата', LucideIcons.quote, () => format('> ', '', true)),
          action(
            'Блок кода',
            LucideIcons.code,
            () => format('~~~\n', '\n~~~', true),
          ),
          action('Разделитель', LucideIcons.minus, () => format('\n\n---\n\n')),
          ValueListenableBuilder(
            valueListenable: undo,
            builder: (_, state, _) => Row(
              children: [
                action(
                  'Отменить ввод',
                  LucideIcons.undo2,
                  state.canUndo ? undo.undo : null,
                ),
                action(
                  'Повторить ввод',
                  LucideIcons.redo2,
                  state.canRedo ? undo.redo : null,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> follow(String? raw) async {
    if (raw == null) return;
    if (RecordLink.parse(raw) != null) {
      widget.follow(raw);
      return;
    }
    final uri = Uri.tryParse(raw);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      return;
    }
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } catch (_) {}
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Не удалось открыть ссылку.')),
      );
    }
  }

  Widget reader() => ListView(
    padding: const EdgeInsets.fromLTRB(20, 20, 20, 32),
    children: [
      SelectableText(
        title.text.isEmpty ? 'Заголовок поста' : title.text,
        style: Theme.of(
          context,
        ).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold),
      ),
      const SizedBox(height: 18),
      MarkdownBody(
        data: body.text,
        selectable: true,
        softLineBreak: true,
        inlineSyntaxes: [_Underline()],
        builders: {'u': _UnderlinedText()},
        imageBuilder: (_, _, alt) => Text(alt ?? 'Изображение'),
        onTapLink: (_, url, _) => follow(url),
      ),
    ],
  );

  Widget editor() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16),
    child: Column(
      children: [
        TextField(
          controller: title,
          maxLength: 180,
          textInputAction: TextInputAction.next,
          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 19),
          decoration: const InputDecoration(
            hintText: 'Заголовок поста',
            counterText: '',
            enabledBorder: InputBorder.none,
            focusedBorder: InputBorder.none,
            contentPadding: EdgeInsets.symmetric(vertical: 14),
            border: InputBorder.none,
          ),
        ),
        const Divider(height: 1),
        toolbar(),
        const Divider(height: 1),
        Expanded(
          child: TextField(
            controller: body,
            focusNode: focus,
            undoController: undo,
            expands: true,
            maxLines: null,
            textAlignVertical: TextAlignVertical.top,
            decoration: const InputDecoration(
              hintText: 'Напишите текст…',
              enabledBorder: InputBorder.none,
              focusedBorder: InputBorder.none,
              contentPadding: EdgeInsets.symmetric(vertical: 14),
              border: InputBorder.none,
            ),
          ),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final failed = widget.id != null && saved == null;
    return PopScope(
      canPop: !editing,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) leave();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: BackButton(onPressed: leave),
          title: Text(
            preview
                ? 'Предпросмотр'
                : widget.localPost != null
                ? 'Скачанный пост'
                : !editing
                ? 'Пост'
                : widget.id == null
                ? 'Написать пост'
                : 'Редактировать пост',
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
          ),
          actions: !editing && saved != null && widget.localPost == null
              ? [
                  IconButton(
                    tooltip: 'Поделиться постом',
                    onPressed: () => showSharing(
                      context,
                      id: saved!.id,
                      title: saved!.title,
                      prefs: widget.prefs,
                      format: 'post',
                      playback: () => widget.api.playback(saved!.id),
                    ),
                    icon: const Icon(LucideIcons.share2, size: 19),
                  ),
                  IconButton(
                    tooltip: 'Редактировать пост',
                    onPressed: () => setState(() => editing = true),
                    icon: const Icon(LucideIcons.pencil, size: 19),
                  ),
                ]
              : null,
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: loading
                  ? const Center(child: CircularProgressIndicator())
                  : Column(
                      children: [
                        if (!failed)
                          Expanded(
                            child: AbsorbPointer(
                              absorbing: saving,
                              child: editing && !preview ? editor() : reader(),
                            ),
                          ),
                        if (error != null)
                          Padding(
                            padding: const EdgeInsets.all(14),
                            child: Text(
                              error!,
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              ),
                            ),
                          ),
                        if (failed)
                          TextButton(
                            onPressed: load,
                            child: const Text('Повторить'),
                          ),
                        if (editing && !failed) ...[
                          const Divider(height: 1),
                          Padding(
                            padding: const EdgeInsets.all(16),
                            child: Row(
                              children: [
                                OutlinedButton(
                                  style: OutlinedButton.styleFrom(
                                    minimumSize: const Size(56, 44),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    side: BorderSide(
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.outlineVariant,
                                    ),
                                  ),
                                  onPressed: saving
                                      ? null
                                      : () {
                                          FocusScope.of(context).unfocus();
                                          setState(() => preview = !preview);
                                        },
                                  child: Icon(
                                    preview
                                        ? LucideIcons.pencil
                                        : LucideIcons.eye,
                                    semanticLabel: preview
                                        ? 'Редактор'
                                        : 'Предпросмотр',
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: FilledButton(
                                    onPressed: saving ? null : save,
                                    child: Text(
                                      saving
                                          ? 'Сохранение…'
                                          : widget.id == null
                                          ? 'Добавить пост'
                                          : 'Сохранить',
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
