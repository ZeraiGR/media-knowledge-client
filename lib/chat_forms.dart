import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:path_provider/path_provider.dart';
import 'design.dart';
import 'library_api.dart';

Future<String?> editName(
  BuildContext context,
  String heading,
  String initial,
  String action,
) async {
  var name = initial;
  return panel<String>(
    context,
    heading,
    Builder(
      builder: (ctx) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const FieldLabel('Название'),
          TextFormField(
            initialValue: initial,
            onChanged: (v) => name = v,
            maxLength: 80,
            autofocus: true,
            decoration: const InputDecoration(counterText: ''),
          ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: () {
              if (name.trim().isNotEmpty) Navigator.pop(ctx, name.trim());
            },
            child: Text(action),
          ),
        ],
      ),
    ),
  );
}

class ChatForm extends StatefulWidget {
  const ChatForm(this.api, this.folder, this.chat, {super.key});
  final LibraryApi api;
  final String folder;
  final Chat? chat;
  @override
  State<ChatForm> createState() => _ChatFormState();
}

class _ChatFormState extends State<ChatForm> {
  late String name = widget.chat?.title ?? '';
  Uint8List? photo;
  String? error;
  bool busy = false;
  Future<void> pick() async {
    try {
      final image = await openFile(
        acceptedTypeGroups: const [
          XTypeGroup(
            label: 'Фото',
            extensions: ['jpeg', 'jpg', 'png', 'webp'],
            mimeTypes: ['image/jpeg', 'image/png', 'image/webp'],
            uniformTypeIdentifiers: ['public.image'],
          ),
        ],
      );
      if (image == null || !mounted) return;
      if (await image.length() > 20 * 1024 * 1024) {
        throw const FormatException();
      }
      final codec = await ui.instantiateImageCodec(
        await image.readAsBytes(),
        targetWidth: 192,
        allowUpscaling: false,
      );
      final frame = await codec.getNextFrame();
      codec.dispose();
      final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
      frame.image.dispose();
      if (mounted) {
        setState(() {
          photo = data?.buffer.asUint8List();
          error = null;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(
          () =>
              error = 'Не удалось открыть фото. Выберите изображение до 20 МБ.',
        );
      }
    }
  }

  Future<void> save() async {
    setState(() => busy = true);
    try {
      final chat = await widget.api.saveChat(
        name.trim(),
        widget.folder,
        id: widget.chat?.id,
      );
      if (photo != null &&
          RegExp(r'^(library|[0-9a-f]{32})$').hasMatch(chat.id)) {
        try {
          final dir = await getApplicationSupportDirectory();
          final file = await File(
            '${dir.path}/avatar-${chat.id}.png',
          ).writeAsBytes(photo!);
          await FileImage(file).evict();
        } catch (_) {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Чат сохранён без фото.')),
            );
          }
        }
      }
      if (mounted) Navigator.pop(context, chat);
    } catch (_) {
      if (mounted) {
        setState(() {
          busy = false;
          error = 'Не удалось сохранить чат. Проверьте соединение.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final available =
        MediaQuery.sizeOf(context).height -
        MediaQuery.viewInsetsOf(context).bottom;
    return ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: (available * .5 - 86).clamp(150, 370),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 62,
                height: 62,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: dark
                      ? const Color(0xff48484f)
                      : const Color(0xfffff4df),
                  border: Border.all(
                    color: dark
                        ? const Color(0xff66666f)
                        : const Color(0x60886324),
                  ),
                  image: photo == null
                      ? null
                      : DecorationImage(
                          image: MemoryImage(photo!),
                          fit: BoxFit.cover,
                        ),
                ),
                child: IconButton(
                  tooltip: 'Выбрать изображение',
                  color: dark ? const Color(0xfff2f2f5) : null,
                  onPressed: busy ? null : pick,
                  icon: const Icon(LucideIcons.camera, size: 17),
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const FieldLabel('Название'),
                    TextFormField(
                      initialValue: name,
                      onChanged: (s) => setState(() => name = s),
                      enabled: !busy,
                      maxLength: 80,
                      decoration: InputDecoration(
                        counterText: '',
                        enabledBorder: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(8),
                          borderSide: BorderSide(
                            color: Theme.of(
                              context,
                            ).colorScheme.onSurface.withValues(alpha: .35),
                          ),
                        ),
                        contentPadding: const EdgeInsets.symmetric(
                          vertical: 7,
                          horizontal: 10,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (error != null)
            Text(
              error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: FilledButton(
              onPressed: busy || name.trim().isEmpty ? null : save,
              child: Text(
                busy
                    ? 'Сохраняем…'
                    : widget.chat == null
                    ? 'Создать'
                    : 'Сохранить',
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class Avatar extends StatelessWidget {
  const Avatar(this.chat, {this.size = 36, super.key});
  final Chat chat;
  final double size;
  @override
  Widget build(BuildContext context) {
    final (bg, fg) = switch (chat.id == 'library'
        ? 0
        : chat.id.codeUnitAt(0) % 3) {
      0 => (const Color(0xffe6eddf), const Color(0xff557449)),
      1 => (const Color(0xffe4e9f5), const Color(0xff516bb1)),
      _ => (const Color(0xfff3e7d4), const Color(0xff885e2c)),
    };
    final hash = Icon(LucideIcons.hash, color: fg, size: 22);
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: Container(
        color: bg,
        width: size,
        height: size,
        child: FutureBuilder(
          future: getApplicationSupportDirectory(),
          builder: (_, snapshot) {
            if (!snapshot.hasData ||
                !RegExp(r'^(library|[0-9a-f]{32})$').hasMatch(chat.id)) {
              return hash;
            }
            return Image.file(
              File('${snapshot.data!.path}/avatar-${chat.id}.png'),
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => hash,
            );
          },
        ),
      ),
    );
  }
}
