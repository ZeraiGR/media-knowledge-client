import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import 'package:http/http.dart' as http;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'chat_forms.dart';
import 'design.dart';
import 'library_api.dart';
import 'record_form.dart';
import 's3_player.dart';
import 'video_previews.dart';

class VideoLibrary extends StatefulWidget {
  const VideoLibrary({
    super.key,
    required this.origin,
    required this.client,
    required this.prefs,
    required this.onConnect,
    required this.onAbout,
    required this.toggleTheme,
    required this.updateAvailable,
  });
  final Uri origin;
  final http.Client client;
  final SharedPreferences prefs;
  final VoidCallback onConnect, onAbout, toggleTheme;
  final bool updateAvailable;
  @override
  State<VideoLibrary> createState() => _VideoLibraryState();
}

class _VideoLibraryState extends State<VideoLibrary> {
  late final api = LibraryApi(widget.origin, widget.client);
  SharedPreferences get prefs => widget.prefs;
  late final folders = <String>{
    ...?prefs.getStringList('folders'),
    'Обучение',
    'Работа',
    'Личное',
  };
  late final pins = prefs.getStringList('chatPins') ?? [];
  late final order = prefs.getStringList('chatOrder') ?? [];
  List<Chat> chats = [];
  List<VideoEntry> videos = [];
  late String folder;
  bool managingFolders = false;
  bool settings = false, loading = true;
  Chat? selected;
  String? error;
  final search = TextEditingController();
  @override
  void initState() {
    super.initState();
    folder = folders.first;
    load();
  }

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  Future<void> load() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final rooms = await api.chats();
      final entries = await api.list();
      if (!mounted) return;
      setState(() {
        chats = rooms;
        videos = entries;
        folders.addAll(chats.map((c) => c.folder));
        if (selected != null) {
          selected = chats.where((c) => c.id == selected!.id).firstOrNull;
        }
      });
    } catch (e) {
      if (mounted) {
        setState(
          () => error = e is LibraryError
              ? e.message
              : 'Не удалось открыть список. Проверьте подключение к Tailscale.',
        );
      }
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  void navigate({Chat? chat, bool preferences = false}) => setState(() {
    search.clear();
    selected = chat;
    settings = preferences;
    managingFolders = false;
  });
  Future<void> edit([Chat? old]) async {
    if (loading) return;
    final chat = await panel<Chat>(
      context,
      old == null ? 'Новый чат' : 'Редактировать чат',
      ChatForm(api, old?.folder ?? folder, old),
    );
    if (chat == null || !mounted) return;
    setState(() {
      chats.removeWhere((c) => c.id == chat.id);
      chats.add(chat);
      if (selected?.id == chat.id) selected = chat;
    });
    if (old == null) navigate(chat: chat);
  }

  Future<void> remove(Chat chat) async {
    final yes = await panel<bool>(
      context,
      'Удалить чат?',
      Builder(
        builder: (ctx) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'Записи из «${chat.title}» перейдут в «${chats.firstWhere((c) => c.id == "library").title}».',
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Удалить чат'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Отмена'),
            ),
          ],
        ),
      ),
    );
    if (yes != true || !mounted) return;
    try {
      await api.removeChat(chat.id);
      if (mounted) await load();
    } catch (_) {
      if (mounted) {
        setState(() => error = 'Не удалось удалить чат. Повторите попытку.');
      }
    }
  }

  Future<void> createFolder() async {
    final name = await editName(context, 'Новая папка', '', 'Создать папку');
    if (name == null || !mounted) return;
    setState(() {
      folders.add(name);
      folder = name;
    });
    prefs.setStringList('folders', folders.toList());
    navigate();
  }

  Future<void> reorderFolders(int from, int to) async {
    if (from == to) return;
    final names = folders.toList();
    names.insert(to, names.removeAt(from));
    setState(() {
      folders
        ..clear()
        ..addAll(names);
    });
    try {
      if (await prefs.setStringList('folders', names)) return;
    } catch (_) {
      // The order still applies for this session.
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Не удалось сохранить порядок папок на устройстве.'),
        ),
      );
    }
  }

  Widget folderSettings() {
    final names = folders.toList();
    return Column(
      children: [
        AppBar(
          primary: false,
          leading: BackButton(
            onPressed: () => setState(() => managingFolders = false),
          ),
          title: const Text('Папки'),
          actions: [
            IconButton(
              tooltip: 'Создать папку',
              onPressed: createFolder,
              icon: const Icon(LucideIcons.plus),
            ),
          ],
        ),
        Expanded(
          child: ReorderableListView.builder(
            buildDefaultDragHandles: false,
            itemCount: names.length,
            onReorderItem: reorderFolders,
            itemBuilder: (context, index) {
              final name = names[index];
              return ListTile(
                key: ValueKey(name),
                contentPadding: const EdgeInsets.only(left: 4, right: 20),
                horizontalTitleGap: 4,
                leading: ReorderableDragStartListener(
                  index: index,
                  child: SizedBox.square(
                    dimension: 48,
                    child: Icon(
                      LucideIcons.gripVertical,
                      size: 19,
                      semanticLabel: 'Переместить: $name',
                    ),
                  ),
                ),
                title: Text(name, style: const TextStyle(fontSize: 14)),
                trailing: const Icon(LucideIcons.chevronRight, size: 16),
                onTap: () {
                  folder = name;
                  navigate();
                },
              );
            },
          ),
        ),
      ],
    );
  }

  void actions(Chat chat, List<Chat> visible) {
    final pinned = pins.contains(chat.id);
    final index = visible.indexOf(chat);
    void move(int delta) {
      final ids = visible.map((c) => c.id).toList();
      ids.removeAt(index);
      ids.insert(index + delta, chat.id);
      setState(() {
        order.removeWhere(ids.contains);
        order.addAll(ids);
      });
      prefs.setStringList('chatOrder', order);
    }

    panel<void>(
      context,
      chat.title,
      Builder(
        builder: (ctx) {
          Widget action(IconData icon, String name, VoidCallback run) =>
              Preference(icon, name, () {
                Navigator.pop(ctx);
                run();
              }, arrow: false);
          return Column(
            children: [
              action(
                pinned ? LucideIcons.pinOff : LucideIcons.pin,
                pinned ? 'Открепить' : 'Закрепить',
                () {
                  setState(() {
                    if (pinned) {
                      pins.remove(chat.id);
                    } else {
                      pins.add(chat.id);
                    }
                  });
                  prefs.setStringList('chatPins', pins);
                },
              ),
              if (index > 0 && pins.contains(visible[index - 1].id) == pinned)
                action(LucideIcons.arrowUp, 'Выше', () => move(-1)),
              if (index < visible.length - 1 &&
                  pins.contains(visible[index + 1].id) == pinned)
                action(LucideIcons.arrowDown, 'Ниже', () => move(1)),
              action(LucideIcons.camera, 'Изменить фото', () => edit(chat)),
              action(LucideIcons.pencil, 'Переименовать', () => edit(chat)),
              if (chat.id != 'library')
                action(LucideIcons.trash2, 'Удалить чат', () => remove(chat)),
            ],
          );
        },
      ),
    );
  }

  Future<void> add() async {
    final chat = selected!;
    final entry = await Navigator.push<VideoEntry>(
      context,
      MaterialPageRoute(builder: (_) => RecordForm(api, chat)),
    );
    if (!mounted || entry == null) return;
    setState(() {
      search.clear();
      videos.insert(0, entry);
    });
  }

  void play(VideoEntry item) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => S3Player(
          videoId: item.id,
          title: item.title,
          requestLink: () => api.playback(item.id),
          onChats: () => navigate(),
          onSettings: () => navigate(preferences: true),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final chat = selected;
    return PopScope(
      canPop: !settings && chat == null,
      onPopInvokedWithResult: (popped, _) {
        if (popped) return;
        if (managingFolders) {
          setState(() => managingFolders = false);
        } else {
          navigate(chat: settings ? selected : null);
        }
      },
      child: Scaffold(
        body: SafeArea(
          bottom: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: settings
                  ? preferences()
                  : Column(
                      children: [
                        if (loading) const LinearProgressIndicator(),
                        if (error != null)
                          Padding(
                            padding: const EdgeInsets.all(14),
                            child: Row(
                              children: [
                                Expanded(child: Text(error!)),
                                IconButton(
                                  tooltip: 'Обновить список',
                                  onPressed: load,
                                  icon: const Icon(LucideIcons.refreshCw),
                                ),
                              ],
                            ),
                          ),
                        Expanded(
                          child: chat == null ? rooms() : conversation(chat),
                        ),
                      ],
                    ),
            ),
          ),
        ),
        bottomNavigationBar: ChatNav(
          onChats: () => navigate(),
          onSettings: () => navigate(chat: selected, preferences: true),
          inSettings: settings,
          update: widget.updateAvailable,
          middle: settings
              ? null
              : chat == null
              ? NavAction(LucideIcons.messageSquarePlus, 'Создать чат', edit)
              : MenuAnchor(
                  alignmentOffset: const Offset(-89, 4),
                  style: MenuStyle(
                    alignment: Alignment.topCenter,
                    padding: const WidgetStatePropertyAll(EdgeInsets.all(6)),
                    side: WidgetStatePropertyAll(
                      BorderSide(color: Theme.of(context).dividerColor),
                    ),
                    backgroundColor: WidgetStatePropertyAll(
                      Theme.of(context).colorScheme.surfaceContainer,
                    ),
                  ),
                  menuChildren: [
                    MenuItemButton(
                      style: MenuItemButton.styleFrom(
                        minimumSize: const Size(164, 44),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      leadingIcon: const Icon(LucideIcons.paperclip, size: 17),
                      onPressed: add,
                      child: const Text('Добавить запись'),
                    ),
                    MenuItemButton(
                      style: MenuItemButton.styleFrom(
                        minimumSize: const Size(164, 44),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                      ),
                      leadingIcon: const Icon(LucideIcons.fileText, size: 17),
                      onPressed: null,
                      child: const Text('Написать пост'),
                    ),
                  ],
                  builder: (_, controller, _) => NavAction(
                    LucideIcons.plus,
                    'Добавить',
                    () => controller.isOpen
                        ? controller.close()
                        : controller.open(),
                  ),
                ),
        ),
      ),
    );
  }

  Widget preferences() {
    if (managingFolders) return folderSettings();
    final dark = Theme.of(context).brightness == Brightness.dark;
    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 22),
      children: [
        const Text(
          'Настройки',
          style: TextStyle(
            fontSize: 22.4,
            height: 1.2,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 21),
        Preference(LucideIcons.userRound, 'Профиль', () async {
          final name = await editName(
            context,
            'Профиль',
            prefs.getString('profile') ?? 'Вы',
            'Сохранить',
          );
          if (name != null) await prefs.setString('profile', name);
        }),
        Preference(
          LucideIcons.folder,
          'Папки',
          () => setState(() => managingFolders = true),
        ),
        Preference(LucideIcons.usersRound, 'Участники и доступ', () {
          panel<void>(
            context,
            'Участники и доступ',
            Builder(
              builder: (ctx) => Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '${prefs.getString("profile") ?? "Вы"} · Владелец',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Медиатека доступна только владельцу через Tailscale.',
                  ),
                  const SizedBox(height: 12),
                  Preference(LucideIcons.server, 'Подключение', () {
                    Navigator.pop(ctx);
                    widget.onConnect();
                  }),
                ],
              ),
            ),
          );
        }),
        Preference(
          dark ? LucideIcons.sun : LucideIcons.moon,
          dark ? 'Светлая тема' : 'Тёмная тема',
          widget.toggleTheme,
          arrow: false,
        ),
        Preference(
          LucideIcons.info,
          'О приложении и обновления',
          widget.onAbout,
        ),
        if (Platform.isMacOS && MediaQuery.sizeOf(context).width >= 720)
          Preference(
            LucideIcons.play,
            'Открыть видео из S3',
            () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const S3Player()),
            ),
          ),
      ],
    );
  }

  Widget searchField(bool inRoom) {
    final colors = Theme.of(context).colorScheme;
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(inRoom ? 6 : 14),
      borderSide: BorderSide(color: colors.outlineVariant),
    );
    return TextField(
      controller: search,
      onChanged: (_) => setState(() {}),
      style: const TextStyle(fontSize: 13, height: 1.25),
      decoration: InputDecoration(
        contentPadding: EdgeInsets.symmetric(
          vertical: inRoom ? 6 : 10,
          horizontal: 9,
        ),
        isDense: true,
        enabledBorder: border,
        focusedBorder: border.copyWith(
          borderSide: BorderSide(color: colors.onSurfaceVariant),
        ),
        prefixIcon: inRoom ? null : const Icon(LucideIcons.search, size: 17),
        prefixIconConstraints: const BoxConstraints(
          minWidth: 36,
          minHeight: 36,
        ),
        hintText: inRoom ? 'Найти в этой теме…' : 'Поиск чатов',
        hintStyle: TextStyle(color: colors.onSurface.withValues(alpha: .42)),
        suffixIconConstraints: const BoxConstraints(maxHeight: 34),
        suffixIcon: search.text.isEmpty
            ? null
            : IconButton(
                tooltip: 'Очистить поиск',
                padding: EdgeInsets.zero,
                onPressed: () => setState(search.clear),
                icon: const Icon(LucideIcons.x, size: 16),
              ),
      ),
    );
  }

  Widget rooms() {
    final colors = Theme.of(context).colorScheme;
    final query = search.text.toLowerCase().trim();
    final visible = chats
        .where(
          (c) => query.isEmpty
              ? c.folder == folder
              : c.title.toLowerCase().contains(query),
        )
        .toList();
    int rank(Chat chat) {
      final i = order.indexOf(chat.id);
      return i < 0 ? order.length + chats.indexOf(chat) : i;
    }

    visible.sort(
      (a, b) => pins.contains(a.id) == pins.contains(b.id)
          ? rank(a).compareTo(rank(b))
          : pins.contains(a.id)
          ? -1
          : 1,
    );
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: searchField(false),
        ),
        Row(
          children: [
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  children: [
                    for (final f in folders)
                      InkWell(
                        onTap: () => setState(() {
                          folder = f;
                          search.clear();
                        }),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          child: Container(
                            alignment: Alignment.center,
                            constraints: const BoxConstraints(minHeight: 42),
                            decoration: BoxDecoration(
                              border: Border(
                                bottom: BorderSide(
                                  width: 3,
                                  color: f == folder
                                      ? colors.onSurface
                                      : Colors.transparent,
                                ),
                              ),
                            ),
                            child: Text(
                              f,
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                                color: f == folder
                                    ? colors.onSurface
                                    : colors.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            IconButton(
              tooltip: 'Создать папку',
              onPressed: createFolder,
              icon: const Icon(LucideIcons.plus, size: 20),
              constraints: const BoxConstraints(minWidth: 52, minHeight: 42),
              style: IconButton.styleFrom(
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ),
          ],
        ),
        const Divider(),
        Expanded(
          child: RefreshIndicator(
            onRefresh: load,
            child: SlidableAutoCloseBehavior(
              child: ListView.builder(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.only(top: 3),
                itemCount: visible.isEmpty ? 1 : visible.length,
                itemBuilder: (_, index) {
                  if (visible.isEmpty) {
                    return Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        loading || error != null
                            ? ''
                            : query.isEmpty
                            ? 'В этой папке пока нет чатов'
                            : 'Чаты не найдены',
                        textAlign: TextAlign.center,
                      ),
                    );
                  }
                  final c = visible[index];
                  final last = videos
                      .where((v) => v.chatId == c.id)
                      .firstOrNull;
                  return Slidable(
                    key: ValueKey(c.id),
                    groupTag: 'rooms',
                    endActionPane: ActionPane(
                      motion: const DrawerMotion(),
                      extentRatio: c.id == 'library' ? 0.22 : 0.42,
                      children: [
                        SlidableAction(
                          autoClose: false,
                          onPressed: (_) => edit(c),
                          backgroundColor: colors.surfaceContainer,
                          foregroundColor: colors.onSurface,
                          icon: LucideIcons.pencil,
                        ),
                        if (c.id != 'library')
                          SlidableAction(
                            autoClose: false,
                            onPressed: (_) => remove(c),
                            backgroundColor: const Color(0xffc23943),
                            foregroundColor: Colors.white,
                            icon: LucideIcons.x,
                          ),
                      ],
                    ),
                    child: Material(
                      color: colors.surface,
                      child: InkWell(
                        onTap: () => navigate(chat: c),
                        onLongPress: () => actions(c, visible),
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 65),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 9,
                          ),
                          child: Row(
                            children: [
                              Avatar(c),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      c.title,
                                      style: const TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.w700,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    const SizedBox(height: 3),
                                    Text(
                                      last?.title ?? 'Нет записей',
                                      style: TextStyle(
                                        fontSize: 12,
                                        color: colors.onSurfaceVariant,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ],
                                ),
                              ),
                              if (pins.contains(c.id))
                                const Icon(LucideIcons.pin, size: 14),
                            ],
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget conversation(Chat chat) {
    final colors = Theme.of(context).colorScheme;
    final query = search.text.trim().toLowerCase();
    final entries = videos
        .where(
          (v) =>
              v.chatId == chat.id &&
              ('${v.title} ${v.description}'.toLowerCase().contains(query)),
        )
        .toList();
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 6, 16, 6),
          child: Row(
            children: [
              IconButton(
                tooltip: 'Назад',
                onPressed: () => navigate(),
                icon: const Icon(LucideIcons.arrowLeft, size: 18),
              ),
              const SizedBox(width: 8),
              Avatar(chat, size: 32),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  chat.title,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
        const Divider(),
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 4, 16, 4),
          child: Row(
            children: [
              IconButton(
                tooltip: 'Список записей',
                onPressed: () => panel<void>(
                  context,
                  'Записи',
                  Builder(
                    builder: (ctx) => Column(
                      children: [
                        if (entries.isEmpty) const Text('Нет записей'),
                        for (final entry in entries)
                          Preference(LucideIcons.play, entry.title, () {
                            Navigator.pop(ctx);
                            play(entry);
                          }),
                      ],
                    ),
                  ),
                ),
                icon: const Icon(LucideIcons.listOrdered, size: 18),
              ),
              const SizedBox(width: 8),
              Expanded(child: searchField(true)),
            ],
          ),
        ),
        const Divider(),
        Expanded(
          child: ColoredBox(
            color: colors.onSurface.withValues(alpha: .025),
            child: RefreshIndicator(
              onRefresh: load,
              child: ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 18, 16, 16),
                physics: const AlwaysScrollableScrollPhysics(),
                itemCount: entries.isEmpty ? 1 : entries.length,
                separatorBuilder: (_, _) => const SizedBox(height: 16),
                itemBuilder: (_, i) {
                  if (entries.isEmpty) {
                    return Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        query.isEmpty
                            ? 'Здесь пока нет записей. Нажмите «Добавить», чтобы выбрать видео.'
                            : 'Записи не найдены',
                        textAlign: TextAlign.center,
                      ),
                    );
                  }
                  final e = entries[i];
                  return Material(
                    color: colors.surface,
                    shape: RoundedRectangleBorder(
                      side: BorderSide(color: colors.outlineVariant),
                      borderRadius: const BorderRadius.all(
                        Radius.circular(16),
                      ).copyWith(topLeft: const Radius.circular(4)),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => play(e),
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              prefs.getString('profile') ?? 'Вы',
                              style: TextStyle(
                                fontSize: 11,
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 12),
                            VideoCover(key: ValueKey(e.id), id: e.id, api: api),
                            const SizedBox(height: 12),
                            Text(
                              e.title,
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w700,
                                height: 1.3,
                              ),
                            ),
                            if (e.description.isNotEmpty)
                              Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: Text(
                                  e.description,
                                  style: const TextStyle(
                                    fontSize: 13,
                                    height: 1.6,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class VideoCover extends StatefulWidget {
  const VideoCover({super.key, required this.id, required this.api});
  final LibraryApi api;
  final String id;
  @override
  State<VideoCover> createState() => _VideoCoverState();
}

class _VideoCoverState extends State<VideoCover> {
  late final file = videoPreview(widget.id, VideoPreview.cover, () async {
    if (!mounted) return null;
    final link = await widget.api.playback(widget.id);
    return storageUri(link, videoId: widget.id)?.toString();
  });
  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(8),
    child: AspectRatio(
      aspectRatio: 2.22,
      child: Stack(
        fit: StackFit.expand,
        children: [
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [Color(0xff485666), Color(0xff223b4a)],
              ),
            ),
          ),
          FutureBuilder(
            future: file,
            builder: (_, snapshot) => snapshot.hasData
                ? Image.file(
                    snapshot.data!,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => const SizedBox.shrink(),
                  )
                : const SizedBox.shrink(),
          ),
          const Center(
            child: CircleAvatar(
              radius: 22,
              backgroundColor: Color(0xcc334252),
              child: Icon(
                Icons.play_arrow_rounded,
                color: Colors.white,
                size: 28,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
