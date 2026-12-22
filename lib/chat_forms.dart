import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show MethodChannel;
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

const _avatarError =
    'Не удалось открыть фото. Выберите JPG, PNG или WebP до 20 МБ и 50 Мп.';

Future<Uint8List?> pickAvatar() async {
  if (defaultTargetPlatform == TargetPlatform.android) {
    final path = await const MethodChannel(
      'media_knowledge/video',
    ).invokeMethod<String>('pickAvatar');
    if (path == null) return null;
    final copy = File(path);
    try {
      return await _avatarPng(await ui.ImmutableBuffer.fromFilePath(path));
    } finally {
      try {
        await copy.delete();
      } on FileSystemException {
        // Android may already have evicted the cached copy.
      }
    }
  }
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
  if (image == null) return null;
  if (await image.length() > 20 * 1024 * 1024) {
    throw const FormatException();
  }
  return _avatarPng(
    await ui.ImmutableBuffer.fromUint8List(await image.readAsBytes()),
  );
}

Future<Uint8List> _avatarPng(ui.ImmutableBuffer buffer) async {
  final ui.FrameInfo frame;
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      if (descriptor.width * descriptor.height > 50000000) {
        throw const FormatException();
      }
      final longest = descriptor.width > descriptor.height
          ? descriptor.width
          : descriptor.height;
      final codec = await descriptor.instantiateCodec(
        targetWidth: longest > 256
            ? (descriptor.width * 256 / longest).round().clamp(1, 256)
            : null,
        targetHeight: longest > 256
            ? (descriptor.height * 256 / longest).round().clamp(1, 256)
            : null,
      );
      try {
        // Flutter still needs the descriptor while its worker decodes the frame.
        frame = await codec.getNextFrame();
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
    }
  } finally {
    buffer.dispose();
  }
  try {
    final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) throw const FormatException();
    return Uint8List.sublistView(data);
  } finally {
    frame.image.dispose();
  }
}

class ChatForm extends StatefulWidget {
  const ChatForm(this.api, this.folder, this.chat, {super.key, this.onPhoto});
  final Future<void> Function(String slot)? onPhoto;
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
      final bytes = await pickAvatar();
      if (bytes == null) return;
      if (mounted) {
        setState(() {
          photo = bytes;
          error = null;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => error = _avatarError);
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
          await widget.onPhoto?.call('chat-${chat.id}');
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

class ProfileForm extends StatefulWidget {
  const ProfileForm(
    this.name,
    this.photo, {
    required this.onSave,
    this.login,
    this.pending = false,
    super.key,
  });
  final Future<void> Function(String, Uint8List?) onSave;
  final String? login;
  final bool pending;
  final String name;
  final Uint8List? photo;
  @override
  State<ProfileForm> createState() => _ProfileFormState();
}

class _ProfileFormState extends State<ProfileForm> {
  late String name = widget.name;
  late Uint8List? photo = widget.photo;
  String? error;
  Future<void> pick() async {
    try {
      final bytes = await pickAvatar();
      if (mounted && bytes != null) {
        setState(() {
          photo = bytes;
          error = null;
        });
      }
    } catch (_) {
      if (mounted) setState(() => error = _avatarError);
    }
  }

  bool get dirty => name.trim() != widget.name || photo != widget.photo;
  bool confirming = false;
  bool saving = false;

  Future<void> save() async {
    if (saving) return;
    setState(() {
      saving = true;
      error = null;
    });
    try {
      await widget.onSave(name.trim(), photo);
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        saving = false;
        error = 'Не удалось сохранить профиль. Попробуйте ещё раз.';
      });
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !dirty,
    onPopInvokedWithResult: (popped, _) async {
      if (popped || confirming || saving) return;
      confirming = true;
      final discard = await confirmDiscard(context);
      confirming = false;
      if (context.mounted && discard) Navigator.pop(context);
    },
    child: AbsorbPointer(absorbing: saving, child: fields(context)),
  );

  String? get message {
    if (error != null) return error;
    if (name.trim() == 'Вы') {
      return 'Введите своё имя. Подпись «Вы» появится в ленте автоматически.';
    }
    if (widget.pending && photo == widget.photo) {
      return 'Изменение фото сохранено на устройстве. Синхронизация ещё не завершена.';
    }
    return null;
  }

  Widget fields(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        children: [
          Stack(
            clipBehavior: Clip.none,
            children: [
              IconButton(
                tooltip: 'Выбрать фото профиля',
                onPressed: pick,
                padding: EdgeInsets.zero,
                icon: CircleAvatar(
                  radius: 36,
                  backgroundColor:
                      Theme.of(context).brightness == Brightness.dark
                      ? const Color(0xff48484f)
                      : const Color(0xfffff4df),
                  foregroundImage: photo == null ? null : MemoryImage(photo!),
                  child: photo == null
                      ? const Icon(LucideIcons.camera, size: 22)
                      : null,
                ),
              ),
              if (photo != null)
                Positioned(
                  right: 0,
                  bottom: 0,
                  child: SizedBox.square(
                    dimension: 44,
                    child: PopupMenuButton<String>(
                      tooltip: 'Изменить фото профиля',
                      child: Align(
                        alignment: Alignment.bottomRight,
                        child: Container(
                          width: 28,
                          height: 28,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: Theme.of(context).colorScheme.surface,
                            border: Border.all(
                              color: Theme.of(
                                context,
                              ).colorScheme.surfaceContainer,
                              width: 1.5,
                            ),
                          ),
                          child: const Icon(LucideIcons.pencil, size: 13),
                        ),
                      ),
                      onSelected: (action) {
                        if (action == 'pick') {
                          pick();
                        } else {
                          setState(() => photo = null);
                        }
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(
                          value: 'pick',
                          child: Text('Заменить фото…'),
                        ),
                        PopupMenuItem(
                          value: 'remove',
                          child: Text('Убрать фото'),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(width: 18),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const FieldLabel('Имя'),
                TextFormField(
                  initialValue: name,
                  readOnly: saving,
                  onChanged: (value) => setState(() => name = value),
                  maxLength: 80,
                  decoration: const InputDecoration(
                    counterText: '',
                    hintText: 'Ваше имя',
                  ),
                ),
                if (widget.login case final login? when login.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    login,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
      if (message case final text?) ...[
        const SizedBox(height: 12),
        Text(
          text,
          style: TextStyle(
            fontSize: 13,
            color: error == null
                ? Theme.of(context).colorScheme.onSurfaceVariant
                : Theme.of(context).colorScheme.error,
          ),
        ),
      ],
      const SizedBox(height: 20),
      FilledButton(
        onPressed:
            saving ||
                !dirty ||
                name.trim() == 'Вы' ||
                (widget.name.isNotEmpty && name.trim().isEmpty)
            ? null
            : save,
        child: Text(saving ? 'Сохранение…' : 'Сохранить'),
      ),
    ],
  );
}
