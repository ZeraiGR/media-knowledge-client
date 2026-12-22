import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import 'package:http/http.dart' as http;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'chat_forms.dart';
import 'design.dart';
import 'collection_panels.dart';
import 'invitations.dart';
import 'library_api.dart';
import 'learning_plan.dart';
import 'offline_library.dart';
import 'fragment_editor.dart' show clipTime;
import 'record_form.dart';
import 'posts.dart';
import 'record_links.dart';
import 'release_history.dart';
import 's3_player.dart';
import 'study_sync.dart';
import 'transcript_search.dart';
import 'transcript_sync.dart';
import 'workspace_sync.dart';

part 'desktop_library.dart';
part 'folder_settings.dart';
part 'plan_view.dart';
part 'downloads_view.dart';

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
    this.version,
  });
  final String? version;
  final Uri origin;
  final http.Client client;
  final SharedPreferences prefs;
  final VoidCallback onConnect, onAbout, toggleTheme;
  final bool updateAvailable;
  @override
  State<VideoLibrary> createState() => _VideoLibraryState();
}

class _VideoLibraryState extends State<VideoLibrary>
    with WidgetsBindingObserver {
  late final api = LibraryApi(widget.origin, widget.client);
  late final downloads = OfflineLibrary(api);
  late final WorkspaceSync workspace;
  bool _firstWorkspace = true;

  void syncWorkspace() {
    if (mounted) unawaited(workspace.refresh(userChats.map((c) => c.id)));
  }

  void applyWorkspace() {
    if (!mounted) return;
    setState(() {
      profilePhoto = readPhoto();
      final names = prefs.getStringList('folders');
      if (names != null) {
        folders
          ..clear()
          ..addAll(names)
          ..addAll(userChats.map((c) => c.folder));
        if ((_firstWorkspace && selected == null) ||
            !folders.contains(folder)) {
          folder = folders.firstOrNull ?? '';
        }
      }
      _firstWorkspace = false;
      pins
        ..clear()
        ..addAll(prefs.getStringList('chatPins') ?? []);
      order
        ..clear()
        ..addAll(prefs.getStringList('chatOrder') ?? []);
    });
  }

  final _studies = <String, StudySync>{};
  StudySync study(VideoEntry item) => _studies.putIfAbsent(
    item.id,
    () => StudySync(api, prefs, item.id, item.format),
  );

  bool _syncingStudy = false;
  Future<void> _retryStudy(List<VideoEntry> entries) async {
    if (_syncingStudy) return;
    _syncingStudy = true;
    try {
      for (final item in entries) {
        if (!mounted) return;
        if (item.isPost) continue;
        final key = 'video.positionMs.${item.id}.${item.format}';
        if (_studies.containsKey(item.id) ||
            prefs.containsKey(key) ||
            prefs.containsKey('study.$key') ||
            prefs.containsKey('video.annotations.${item.id}') ||
            prefs.containsKey('study.notes.${item.id}')) {
          await study(item).refresh();
        }
      }
    } finally {
      _syncingStudy = false;
    }
  }

  SharedPreferences get prefs => widget.prefs;
  late final folders =
      (prefs.getStringList('folders') ?? ['Обучение', 'Работа', 'Личное'])
          .toSet();
  late final pins = prefs.getStringList('chatPins') ?? [];
  late final order = prefs.getStringList('chatOrder') ?? [];
  List<Chat> chats = [];
  List<VideoEntry> videos = [];
  late String folder;
  VideoLibrary get config => widget;
  static const unfiled = Chat('library', 'Материалы без чата', '');
  bool get hasUnfiled => videos.any((v) => v.chatId == unfiled.id);
  bool get showingUnfiled => selected == unfiled;
  Iterable<Chat> get userChats => chats.where((c) => c.id != unfiled.id);

  bool get desktop => isDesktopPlatform(defaultTargetPlatform);
  final searchFocus = FocusNode();
  VideoEntry? watching;
  int? startMs;
  final _transcripts = <String, TranscriptSync>{};
  TranscriptSync transcriptFor(String id) => _transcripts.putIfAbsent(id, () {
    final state = TranscriptSync(api, prefs, id);
    state.addListener(() => invalidateTranscript(id));
    return state;
  });
  late final transcriptSearch = TranscriptSearch(
    source: (id) => transcriptFor(
      id,
    ).items.map((row) => (ms: row['ms'] as int, text: row['name'] as String)),
  );

  bool _syncingTranscripts = false;
  Future<void> _refreshTranscripts(List<VideoEntry> entries) async {
    if (_syncingTranscripts || api.accountId == null) return;
    _syncingTranscripts = true;
    try {
      for (final entry in entries) {
        if (!mounted) return;
        if (!entry.isPost) {
          await transcriptFor(entry.id).refresh(entry.transcriptVersion);
        }
      }
    } finally {
      _syncingTranscripts = false;
    }
  }

  bool fullscreen = false;
  bool plan = false;
  bool searchingAll = false;

  void openLibrarySearch() {
    setState(() {
      if (!searchingAll) search.clear();
      searchingAll = true;
      plan = false;
      settings = false;
      watching = null;
    });
    searchFocus.requestFocus();
  }

  late final learning = LearningPlan(
    api,
    prefs,
    titleFor: (id) =>
        videos.where((entry) => entry.id == id).firstOrNull?.title ??
        downloads.copies[id]?.entry.title,
  );
  bool managingFolders = false;
  bool settings = false, loading = true;
  Chat? selected;
  String? error;
  final search = TextEditingController();
  @override
  void initState() {
    super.initState();
    workspace = WorkspaceSync(api, prefs, onChanged: applyWorkspace);
    unawaited(
      downloads.ready.then((_) {
        if (mounted && downloads.copies.isNotEmpty) setState(() {});
      }),
    );
    learning.addListener(() {
      if (mounted) setState(() {});
    });
    folder = folders.firstOrNull ?? '';
    linkChannel.setMethodCallHandler((call) async {
      if (call.method == 'incoming') await takeLink();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) takeLink();
    });
    load();
    WidgetsBinding.instance.addObserver(this);
    _startSync();
  }

  @override
  void dispose() {
    _timer?.cancel();
    for (final state in _transcripts.values) {
      state.dispose();
    }
    workspace.close();
    downloads.dispose();
    learning.dispose();
    WidgetsBinding.instance.removeObserver(this);
    linkChannel.setMethodCallHandler(null);
    searchFocus.dispose();
    search.dispose();
    super.dispose();
  }

  late Uint8List? profilePhoto = readPhoto();
  Uint8List? readPhoto() {
    final data = workspace.profile.photo;
    if (data == null) return null;
    try {
      return base64Decode(data);
    } on FormatException {
      return null;
    }
  }

  Widget portrait(double radius) => CircleAvatar(
    radius: radius,
    backgroundColor: Theme.of(
      context,
    ).colorScheme.onSurface.withValues(alpha: .07),
    foregroundImage: profilePhoto == null ? null : MemoryImage(profilePhoto!),
    child: profilePhoto == null
        ? Text(
            'Я',
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurface,
              fontSize: 11,
            ),
          )
        : null,
  );

  String get ownerName => workspace.profile.name;

  Future<void> profile() async {
    final originalName = ownerName;
    final original = profilePhoto;
    final owner = workspace.profile;
    await panel<void>(
      context,
      'Профиль',
      ProfileForm(
        originalName,
        original,
        login: owner.account?.login,
        pending: owner.photoPending,
        onSave: (name, image) => owner.save(() async {
          if (name != originalName &&
              !await prefs.setString(owner.key('profile'), name)) {
            throw const FileSystemException();
          }
          if (!listEquals(image, original)) {
            final key = owner.key('profile.photo');
            final ok = image == null
                ? await prefs.remove(key)
                : await prefs.setString(key, base64Encode(image));
            if (!ok) throw const FileSystemException();
            await workspace.markPhoto('profile');
          }
          if (mounted) setState(() => profilePhoto = readPhoto());
          syncWorkspace();
        }),
      ),
      enableDrag: false,
    );
  }

  Future<String?> editEntry(VideoEntry original) async {
    final item = videos.where((v) => v.id == original.id).firstOrNull;
    if (item == null) return null;
    if (item.isPost) {
      await showPost(item, edit: true);
      return null;
    }
    final result = await editRecording(context, api, item);
    if (!mounted || result == null) return null;
    _revision++;
    setState(() {
      videos = [
        for (final entry in videos) entry.id == result.id ? result : entry,
      ];
      if (watching?.id == result.id) watching = result;
    });
    return result.title;
  }

  Future<void> takeLink() async {
    try {
      final raw = await linkChannel.invokeMethod<String>('take');
      if (raw != null && mounted) await follow(raw);
    } on MissingPluginException {
      // Paste remains available when the platform does not register URL schemes.
    }
  }

  Future<void> pasteLink() async {
    var raw = '';
    final value = await panel<String>(
      context,
      'Открыть по ссылке',
      Builder(
        builder: (ctx) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              autofocus: true,
              onChanged: (v) => raw = v,
              onSubmitted: (v) => Navigator.pop(ctx, v),
              decoration: const InputDecoration(
                hintText: 'mediaknowledge://video/…',
              ),
            ),
            const SizedBox(height: 18),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, raw),
              child: const Text('Открыть'),
            ),
          ],
        ),
      ),
    );
    if (mounted && value != null) await follow(value);
  }

  Future<void> follow(String raw) async {
    final link = RecordLink.parse(raw);
    try {
      if (link == null) throw const LibraryError('Проверьте ссылку на запись.');
      final entries = await api.list();
      if (!mounted) return;
      final item = entries.where((e) => e.id == link.id).firstOrNull;
      if (item == null || item.isPost != link.post) {
        throw const LibraryError('Запись не найдена в этой медиатеке.');
      }
      if (item.isPost) {
        await showPost(item);
        return;
      }
      await openShared(
        context,
        link,
        item.title,
        () => api.playback(link.id),
        format: item.format,
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              e is LibraryError
                  ? e.message
                  : 'Не удалось открыть ссылку. Проверьте подключение к медиатеке.',
            ),
          ),
        );
      }
    }
  }

  Timer? _timer;
  bool _syncing = false;
  int _revision = 0;

  void _startSync() {
    _timer?.cancel();
    _timer = Timer.periodic(
      const Duration(seconds: 8),
      (_) => load(silent: true),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _startSync();
      load(silent: true);
    } else if (state != AppLifecycleState.inactive) {
      _timer?.cancel();
    }
  }

  Future<void> load({bool silent = false}) async {
    if (silent && (loading || _syncing || changingFolder || removing)) return;
    if (silent) {
      _syncing = true;
    } else {
      setState(() {
        loading = true;
        error = null;
      });
    }
    final revision = ++_revision;
    try {
      final rooms = await api.chats();
      if (!mounted || revision != _revision) return;
      final sync = workspace.refresh(rooms.map((c) => c.id));
      final entries = await api.list();
      await sync;
      if (!mounted || revision != _revision || (silent && changingFolder)) {
        return;
      }
      unawaited(
        workspace.shareCachedCovers(
          entries.where((item) => item.format == 'mp4').map((item) => item.id),
        ),
      );
      unawaited(_refreshTranscripts(entries));
      unawaited(_retryStudy(entries));
      unawaited(learning.refresh());
      if (silent &&
          error == null &&
          listEquals(
            rooms.map((c) => c.fields).toList(),
            chats.map((c) => c.fields).toList(),
          ) &&
          listEquals(
            entries.map((v) => v.fields).toList(),
            videos.map((v) => v.fields).toList(),
          )) {
        return;
      }
      setState(() {
        error = null;
        chats = rooms;
        videos = entries;
        if (prefs.getStringList('folders') case final List<String> names) {
          folders
            ..clear()
            ..addAll(names);
        }
        folders.addAll(userChats.map((c) => c.folder));
        if (!folders.contains(folder)) folder = folders.firstOrNull ?? '';
        if (showingUnfiled) {
          if (!hasUnfiled) {
            selected = null;
            search.clear();
          }
        } else if (selected != null) {
          selected = userChats.where((c) => c.id == selected!.id).firstOrNull;
          if (selected == null) {
            search.clear();
          } else {
            folder = selected!.folder;
          }
        }
        if (desktop) {
          selected ??= visibleChats('').firstOrNull;
          watching = videos.where((v) => v.id == watching?.id).firstOrNull;
          if (watching == null) fullscreen = false;
        }
      });
    } catch (e) {
      if (!silent && mounted && revision == _revision) {
        setState(
          () => error = e is LibraryError
              ? e.message
              : downloads.copies.isNotEmpty
              ? 'Медиатека недоступна. Скачанные материалы можно открыть без сети.'
              : 'Не удалось открыть список. Проверьте подключение к Tailscale.',
        );
      }
    } finally {
      if (silent) {
        _syncing = false;
      } else if (mounted) {
        setState(() => loading = false);
      }
    }
  }

  void navigate({Chat? chat, bool preferences = false}) => setState(() {
    search.clear();
    watching = null;
    plan = false;
    searchingAll = false;
    if (chat != null && chat.id != unfiled.id) folder = chat.folder;
    selected = chat;
    settings = preferences;
    managingFolders = false;
  });
  void selectFolder(String name) {
    folder = name;
    navigate(chat: visibleChats('').firstOrNull);
  }

  _PlanPage planPage = _PlanPage.current;

  void showPlan(_PlanPage page) => setState(() {
    search.clear();
    planPage = page;
  });

  void backFromPlan() {
    if (planPage == _PlanPage.current) {
      navigate(chat: desktop ? selected : null);
    } else {
      showPlan(_PlanPage.current);
    }
  }

  void clearSearch() {
    searchFocus.unfocus();
    setState(search.clear);
  }

  void openPlan({bool manage = false}) {
    navigate(chat: desktop ? selected : null);
    setState(() {
      plan = true;
      planPage = manage ? _PlanPage.catalog : _PlanPage.current;
    });
    unawaited(learning.refresh());
  }

  void toggleSettings() => setState(() {
    settings = !settings;
    managingFolders = false;
  });

  void closePlayer() => setState(() {
    watching = null;
    fullscreen = false;
  });

  void expandPlayer(bool value) => setState(() => fullscreen = value);

  Future<void> edit([Chat? old]) async {
    if (loading || changingFolder) return;
    if (folder.isEmpty && old == null) return createFolder();
    final chat = await panel<Chat>(
      context,
      old == null ? 'Новый чат' : 'Редактировать чат',
      ChatForm(api, old?.folder ?? folder, old, onPhoto: workspace.markPhoto),
    );
    if (chat == null || !mounted) return;
    _revision++;
    setState(() {
      chats.removeWhere((c) => c.id == chat.id);
      chats.add(chat);
      if (selected?.id == chat.id) selected = chat;
    });
    if (old == null) navigate(chat: chat);
    syncWorkspace();
  }

  Future<bool> confirmRemoval(
    String title,
    String detail,
    String action,
  ) async {
    return await panel<bool>(
          context,
          title,
          Builder(
            builder: (ctx) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(detail),
                const SizedBox(height: 20),
                Row(
                  children: [
                    for (final confirm in [false, true]) ...[
                      if (confirm) const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton(
                          autofocus: !confirm,
                          style: OutlinedButton.styleFrom(
                            minimumSize: const Size(0, 44),
                            foregroundColor: confirm
                                ? Theme.of(ctx).colorScheme.error
                                : null,
                            side: confirm
                                ? BorderSide(
                                    color: Theme.of(ctx).colorScheme.error,
                                  )
                                : null,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 10,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          onPressed: () => Navigator.pop(ctx, confirm),
                          child: Text(
                            confirm ? action : 'Отмена',
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
          bottom: !desktop,
        ) ==
        true;
  }

  bool removing = false;

  Future<void> runRemoval(
    Future<void> Function() request,
    VoidCallback apply,
  ) async {
    if (!mounted || removing) return;
    removing = true;
    try {
      await request();
      if (!mounted) return;
      _revision++;
      setState(apply);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            e is LibraryError
                ? e.message
                : 'Не удалось подтвердить удаление. Проверьте подключение.',
          ),
        ),
      );
    } finally {
      removing = false;
    }
    if (mounted && !_syncing) await load(silent: true);
  }

  Future<void> remove(Chat chat) async {
    if (chat.id == 'library') return;
    if (!await confirmRemoval(
      'Удалить чат?',
      'Записи и посты из «${chat.title}» сохранятся в разделе «Настройки → Материалы без чата».',
      'Удалить чат',
    )) {
      return;
    }
    await runRemoval(() => api.removeChat(chat.id), () {
      chats.removeWhere((c) => c.id == chat.id);
      videos = [
        for (final item in videos)
          if (item.chatId == chat.id)
            VideoEntry(
              item.id,
              item.title,
              item.bytes,
              chatId: unfiled.id,
              description: item.description,
              format: item.format,
            )
          else
            item,
      ];
      if (selected?.id == chat.id) {
        search.clear();
        selected = desktop ? visibleChats('').firstOrNull : null;
        watching = null;
        fullscreen = false;
      }
      if (pins.remove(chat.id)) prefs.setStringList('chatPins', pins);
      if (order.remove(chat.id)) prefs.setStringList('chatOrder', order);
    });
  }

  void forgetMaterials(List<VideoEntry> items) {
    final ids = items.map((item) => item.id).toSet();
    videos.removeWhere((item) => ids.contains(item.id));
    if (showingUnfiled && !hasUnfiled) {
      selected = desktop ? visibleChats('').firstOrNull : null;
      search.clear();
    }
    if (ids.contains(watching?.id)) {
      watching = null;
      fullscreen = false;
    }
    learning.forget(ids);
    for (final id in ids) {
      if (prefs.containsKey('completed.$id')) prefs.remove('completed.$id');
    }
  }

  Future<void> removeEntry(VideoEntry item) async {
    final action = item.isPost ? 'Удалить пост' : 'Удалить запись';
    final detail = item.isPost
        ? 'Пост исчезнет из медиатеки на всех устройствах.'
        : 'Запись исчезнет из медиатеки на всех устройствах. Файл останется в хранилище.';
    if (!await confirmRemoval(
      '$action?',
      '«${item.title}»\n\n$detail',
      action,
    )) {
      return;
    }
    await runRemoval(
      () => api.removeMaterial(item),
      () => forgetMaterials([item]),
    );
  }

  Future<void> clearChat(Chat chat) async {
    final items = videos.where((item) => item.chatId == chat.id).toList();
    if (items.isEmpty) return;
    if (!await confirmRemoval(
      'Очистить чат?',
      'Из «${chat.title}» исчезнут все посты и записи на всех устройствах, включая скрытые поиском. Всего материалов — ${items.length}. Сам чат и файлы в хранилище останутся.',
      'Очистить чат',
    )) {
      return;
    }
    await runRemoval(() => api.clearChat(chat.id, items), () {
      forgetMaterials(items);
      if (selected?.id == chat.id) search.clear();
    });
  }

  Widget chatMenu(Chat chat) => ActionDots('Меню чата', [
    if (videos.any((v) => v.chatId == chat.id))
      (LucideIcons.eraser, 'Очистить чат', () => clearChat(chat)),
    if (chat.id != 'library')
      (LucideIcons.trash2, 'Удалить чат', () => remove(chat)),
    (LucideIcons.pencil, 'Переименовать', () => edit(chat)),
  ]);

  Future<void> createFolder() async {
    if (changingFolder) return;
    final name = await editName(context, 'Новая папка', '', 'Создать папку');
    if (name == null || !mounted) return;
    setState(() {
      folders.add(name);
      folder = name;
    });
    saveFolders();
    navigate(chat: desktop ? visibleChats('').firstOrNull : null);
  }

  Future<void> reorderFolders(int from, int to) async {
    if (from == to || changingFolder) return;
    final names = folders.toList();
    names.insert(to, names.removeAt(from));
    setState(() {
      folders
        ..clear()
        ..addAll(names);
    });
    await saveFolders();
  }

  Future<void> saveFolders() async {
    try {
      if (await prefs.setStringList('folders', folders.toList())) {
        syncWorkspace();
        return;
      }
    } catch (_) {
      // The order still applies for this session.
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Не удалось сохранить список папок на устройстве.'),
        ),
      );
    }
  }

  bool changingFolder = false;

  Future<void> changeFolder(String name, {required bool remove}) async {
    if (changingFolder || loading) return;
    if (error != null) {
      await load();
      if (!mounted || error != null) return;
    }
    final count = userChats.where((c) => c.folder == name).length;
    final others = folders.where((f) => f != name).toList();
    final target = remove
        ? await _confirmFolderRemoval(context, name, count, others)
        : await editName(context, 'Редактировать папку', name, 'Сохранить');
    if (!mounted || target == null || target == name) return;
    final messenger = ScaffoldMessenger.of(context);
    if (!remove && folders.contains(target)) {
      messenger.showSnackBar(
        const SnackBar(content: Text('Папка с таким названием уже есть.')),
      );
      return;
    }
    _revision++;
    setState(() => changingFolder = true);
    try {
      if (count > 0) {
        // API 0.1.6 validates the full folder, including its hidden row.
        final serverCount = chats.where((c) => c.folder == name).length;
        await api.moveFolder(name, target, serverCount);
      }
      if (!mounted) return;
      setState(() {
        final next = [
          for (final f in folders)
            if (f != name) f else if (!remove) target,
        ];
        folders
          ..clear()
          ..addAll(next);
        if (folder == name) {
          folder = target.isEmpty ? (folders.firstOrNull ?? '') : target;
        }
        chats = [
          for (final c in chats)
            c.folder == name ? Chat(c.id, c.title, target) : c,
        ];
        if (selected?.folder == name) {
          selected = chats.firstWhere((c) => c.id == selected!.id);
        }
      });
      await saveFolders();
    } catch (e) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            e is LibraryError
                ? e.message
                : 'Не удалось подтвердить перенос. Проверьте подключение и список чатов.',
          ),
        ),
      );
      await load();
    } finally {
      if (mounted) setState(() => changingFolder = false);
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
        if (changingFolder || loading) const LinearProgressIndicator(),
        if (error != null)
          ListTile(
            title: Text(error!),
            trailing: IconButton(
              tooltip: 'Обновить список',
              onPressed: load,
              icon: const Icon(LucideIcons.refreshCw),
            ),
          ),
        Expanded(
          child: SlidableAutoCloseBehavior(
            child: ReorderableListView.builder(
              buildDefaultDragHandles: false,
              itemCount: names.length,
              onReorderItem: reorderFolders,
              itemBuilder: (context, index) {
                final name = names[index];
                return _FolderRow(
                  name,
                  index,
                  () => changeFolder(name, remove: false),
                  () => changeFolder(name, remove: true),
                  key: ValueKey(name),
                );
              },
            ),
          ),
        ),
      ],
    );
  }

  void reorderChats(List<Chat> visible, int from, int to) {
    if (from == to ||
        pins.contains(visible[from].id) != pins.contains(visible[to].id)) {
      return;
    }
    final ids = visible.map((c) => c.id).toList();
    ids.insert(to, ids.removeAt(from));
    setState(() {
      order.removeWhere(ids.contains);
      order.addAll(ids);
    });
    prefs.setStringList('chatOrder', order);
    syncWorkspace();
  }

  void actions(Chat chat, List<Chat> visible) {
    final pinned = pins.contains(chat.id);
    final index = visible.indexOf(chat);
    void move(int delta) => reorderChats(visible, index, index + delta);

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
                  syncWorkspace();
                },
              ),
              if (index > 0 && pins.contains(visible[index - 1].id) == pinned)
                action(LucideIcons.arrowUp, 'Выше', () => move(-1)),
              if (index < visible.length - 1 &&
                  pins.contains(visible[index + 1].id) == pinned)
                action(LucideIcons.arrowDown, 'Ниже', () => move(1)),
              action(LucideIcons.camera, 'Изменить фото', () => edit(chat)),
              action(LucideIcons.pencil, 'Переименовать', () => edit(chat)),
              if (videos.any((v) => v.chatId == chat.id))
                action(
                  LucideIcons.eraser,
                  'Очистить чат',
                  () => clearChat(chat),
                ),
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
    final entry = desktop
        ? await showDialog<VideoEntry>(
            context: context,
            barrierDismissible: false,
            builder: (_) => Dialog(
              clipBehavior: Clip.antiAlias,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(16),
              ),
              child: SizedBox(
                width: 600,
                height: 620,
                child: RecordForm(api, chat),
              ),
            ),
          )
        : await Navigator.push<VideoEntry>(
            context,
            MaterialPageRoute(builder: (_) => RecordForm(api, chat)),
          );
    if (!mounted || entry == null) return;
    _revision++;
    setState(() {
      videos.removeWhere((v) => v.id == entry.id);
      search.clear();
      videos.insert(0, entry);
    });
  }

  Future<void> composePost() => showPost(null, edit: true);
  Future<void> showPost(
    VideoEntry? item, {
    bool edit = false,
    bool local = false,
  }) async {
    final chatId = item?.chatId ?? selected!.id;
    final page = PostPage(
      localPost: local ? item : null,
      api: api,
      chatId: chatId,
      id: item?.id,
      editing: edit,
      prefs: prefs,
      follow: follow,
      onSaved: (entry) {
        if (!mounted) return;
        _revision++;
        setState(() {
          final index = videos.indexWhere((v) => v.id == entry.id);
          if (index < 0) {
            search.clear();
            videos.insert(0, entry);
          } else {
            videos[index] = entry;
          }
        });
      },
    );
    if (desktop) {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => Dialog(
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
          child: SizedBox(width: 760, height: 740, child: page),
        ),
      );
    } else {
      await Navigator.push<void>(
        context,
        MaterialPageRoute(builder: (_) => page),
      );
    }
  }

  void play(VideoEntry item, {int? atMs}) {
    if (item.isPost) {
      if (downloads.local(item.id) != null &&
          !videos.any((v) => v.id == item.id)) {
        openDownloaded(downloads.copies[item.id]!);
      } else {
        showPost(item);
      }
      return;
    }
    if (desktop) {
      setState(() {
        watching = item;
        startMs = atMs;
      });
      return;
    }
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => S3Player(
          startMs: atMs,
          transcriptSync: transcriptFor(item.id),
          learning: learning,
          localFile: downloads.local(item.id),
          study: study(item),
          videoId: item.id,
          format: item.format,
          editRecording: () => editEntry(item),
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
    if (desktop) return _DesktopLibrary(this);
    final chat = selected;
    return PopScope(
      canPop: !settings && !plan && chat == null,
      onPopInvokedWithResult: (popped, _) {
        if (popped) return;
        if (plan && !settings) {
          backFromPlan();
        } else if (managingFolders) {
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
                          child: plan
                              ? _PlanView(this)
                              : chat == null
                              ? rooms()
                              : conversation(chat),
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
          middle: settings || plan || showingUnfiled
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
                      onPressed: composePost,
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
        Preference(
          LucideIcons.userRound,
          'Профиль',
          profile,
          leading: profilePhoto == null ? null : portrait(15),
        ),
        Preference(LucideIcons.download, 'Скачанные', showDownloads),
        Preference(LucideIcons.link, 'Открыть по ссылке', pasteLink),
        if (hasUnfiled)
          Preference(
            LucideIcons.archive,
            unfiled.title,
            () => navigate(chat: unfiled),
          ),
        Preference(
          LucideIcons.listOrdered,
          'Мой план',
          () => openPlan(manage: true),
        ),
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
                    ownerName.isEmpty ? 'Владелец' : '$ownerName · Владелец',
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  if (workspace.profile.account case final account?)
                    Text(
                      account.login,
                      style: Theme.of(ctx).textTheme.bodySmall,
                    ),
                  const SizedBox(height: 6),
                  if (workspace.profile.account?.invitations == true)
                    ManageInvitations(api, userChats.toList())
                  else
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
        const ReleaseHistoryPreference(),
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
      focusNode: searchFocus,
      onChanged: (_) => setState(() {}),
      style: const TextStyle(fontSize: 13, height: 1.25),
      decoration: InputDecoration(
        contentPadding: EdgeInsets.symmetric(
          vertical: desktop
              ? 10
              : inRoom
              ? 6
              : 10,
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
        hintText: plan
            ? 'Найти материал или чат'
            : inRoom
            ? (showingUnfiled ? 'Поиск материалов' : 'Найти в этой теме…')
            : 'Поиск чатов и реплик',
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

  List<Chat> visibleChats(String query) {
    final visible = userChats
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
    return visible;
  }

  Future<void> downloadEntry(
    VideoEntry item, {
    bool fromDownloads = false,
  }) async {
    if (!item.isPost) {
      await downloads.ready;
      if (!mounted) return;
      if (downloads.error != null) {
        if (!fromDownloads) await showDownloads();
        return;
      }
      try {
        final space = await downloads.spaceFor(item);
        if (!mounted) return;
        final resume = space.remaining < item.bytes;
        final hasCopies = downloads.copies.values.any((c) => c.received > 0);
        final proceed = await panel<bool>(
          context,
          resume ? 'Продолжить скачивание?' : 'Скачать на устройство?',
          DownloadPrompt(
            item,
            space.remaining,
            space.free,
            hasCopies: hasCopies,
            fromDownloads: fromDownloads,
          ),
          bottom: true,
        );
        if (!mounted) return;
        if (proceed != true) {
          if (proceed == false && !fromDownloads && hasCopies) {
            await showDownloads();
          }
          return;
        }
      } on FileSystemException {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Не удалось открыть хранилище устройства.'),
            ),
          );
        }
        return;
      }
    }
    unawaited(downloads.download(item));
    if (!item.isPost && !fromDownloads) {
      unawaited(study(item).refresh(open: true));
    }
    if (!fromDownloads) await showDownloads();
  }

  Future<void> openDownloaded(OfflineCopy copy) async {
    final e = copy.entry;
    if (!e.isPost) {
      play(e);
      return;
    }
    try {
      final body = await copy.file.readAsString();
      if (mounted) {
        await showPost(
          VideoEntry(
            e.id,
            e.title,
            e.bytes,
            chatId: e.chatId,
            description: body,
            format: e.format,
          ),
          local: true,
        );
      }
    } on FileSystemException {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Не удалось открыть копию поста. Скачайте его заново.',
            ),
          ),
        );
      }
    }
  }

  Future<void> showDownloads() async {
    await downloads.ready;
    if (!mounted) return;
    final copy = await panel<OfflineCopy>(
      context,
      'Скачанные',
      _DownloadsView(this),
    );
    if (!mounted) return;
    setState(() {});
    if (copy != null) await openDownloaded(copy);
  }

  Widget rooms() {
    final colors = Theme.of(context).colorScheme;
    final query = search.text.toLowerCase().trim();
    final visible = desktop && query.isEmpty ? <Chat>[] : visibleChats(query);
    final titles = {for (final chat in userChats) chat.id: chat.title};
    final hits = transcriptSearch.findInChats(
      prefs,
      videos,
      titles.keys.toSet(),
      query,
    );
    final count = visible.length + hits.length;
    return Column(
      children: [
        Padding(
          padding: desktop
              ? const EdgeInsets.all(16)
              : const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: desktop
              ? Row(
                  children: [
                    IconButton(
                      tooltip: 'Закрыть поиск',
                      onPressed: () => navigate(chat: selected),
                      icon: const Icon(LucideIcons.arrowLeft, size: 18),
                    ),
                    const SizedBox(width: 8),
                    Expanded(child: searchField(false)),
                  ],
                )
              : searchField(false),
        ),
        if (!desktop &&
            (error != null || loading) &&
            downloads.copies.isNotEmpty)
          TextButton.icon(
            onPressed: showDownloads,
            icon: const Icon(LucideIcons.download),
            label: const Text('Скачанные'),
          ),
        if (!desktop)
          Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Row(
                    children: [
                      TextButton.icon(
                        onPressed: openPlan,
                        icon: const Icon(LucideIcons.listOrdered, size: 16),
                        label: const Text('Мой план'),
                      ),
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
                itemCount: count == 0 ? 1 : count,
                itemBuilder: (_, index) {
                  if (count == 0) {
                    return Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        loading || error != null
                            ? ''
                            : query.isEmpty
                            ? desktop
                                  ? 'Введите название чата или фразу из записи'
                                  : 'В этой папке пока нет чатов'
                            : 'Чаты и реплики не найдены',
                        textAlign: TextAlign.center,
                      ),
                    );
                  }
                  if (index >= visible.length) {
                    final hit = hits[index - visible.length];
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                      child: transcriptCard(
                        hit,
                        chatTitle: titles[hit.entry.chatId],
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

  Widget recordingCard(VideoEntry e) {
    final colors = Theme.of(context).colorScheme;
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
          padding: EdgeInsets.fromLTRB(
            desktop ? 18 : 16,
            0,
            desktop ? 18 : 16,
            desktop ? 18 : 16,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  if (profilePhoto != null) ...[
                    portrait(12),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: Text(
                      'Вы',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                  SizedBox.square(
                    dimension: 44,
                    child: ListenableBuilder(
                      listenable: downloads,
                      builder: (context, _) =>
                          ActionDots(e.isPost ? 'Меню поста' : 'Меню записи', [
                            if (downloads.copies.containsKey(e.id))
                              (LucideIcons.download, 'Скачанные', showDownloads)
                            else
                              (
                                LucideIcons.download,
                                'Скачать на устройство',
                                () => downloadEntry(e),
                              ),
                            (
                              LucideIcons.trash2,
                              e.isPost ? 'Удалить пост' : 'Удалить запись',
                              () => removeEntry(e),
                            ),
                          ]),
                    ),
                  ),
                ],
              ),
              if (!e.isPost) ...[
                if (e.isAudio)
                  ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: SizedBox(
                      height: 78,
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          const AudioArtwork(),
                          const Align(
                            alignment: Alignment.centerLeft,
                            child: Padding(
                              padding: EdgeInsets.only(left: 16),
                              child: Icon(
                                Icons.play_circle_fill,
                                size: 38,
                                color: Colors.white,
                              ),
                            ),
                          ),
                          Align(
                            alignment: Alignment.centerRight,
                            child: Padding(
                              padding: const EdgeInsets.only(right: 16),
                              child: Text(
                                e.format.toUpperCase(),
                                style: const TextStyle(color: Colors.white),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  )
                else
                  VideoCover(
                    key: ValueKey((e.id, workspace.coverVersion(e.id))),
                    id: e.id,
                    api: api,
                    workspace: workspace,
                  ),
                const SizedBox(height: 12),
              ],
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
                    e.isPost ? postExcerpt(e.description) : e.description,
                    maxLines: e.isPost ? 4 : null,
                    overflow: e.isPost ? TextOverflow.ellipsis : null,
                    style: const TextStyle(fontSize: 13, height: 1.6),
                  ),
                ),
              Row(
                children: [
                  IconButton(
                    tooltip: 'Поделиться записью',
                    onPressed: () async {
                      if (!e.isPost) await study(e).forSharing();
                      if (!mounted) return;
                      await showSharing(
                        context,
                        id: e.id,
                        format: e.format,
                        title: e.title,
                        prefs: prefs,
                        playback: () => api.playback(e.id),
                      );
                    },
                    icon: const Icon(LucideIcons.share2, size: 16),
                  ),
                  IconButton(
                    tooltip: 'Редактировать запись',
                    onPressed: () => editEntry(e),
                    icon: const Icon(LucideIcons.pencil, size: 16),
                  ),
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: _PlanAction(learning, e.id),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  void invalidateTranscript(String id) {
    transcriptSearch.invalidate(id);
    if (mounted) setState(() {});
  }

  Widget transcriptCard(TranscriptHit hit, {String? chatTitle}) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: colors.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () {
          searchFocus.unfocus();
          play(hit.entry, atMs: hit.ms);
        },
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '${chatTitle ?? 'Транскрипция'} · ${hit.entry.title} · ${clipTime(hit.ms)}',
                style: TextStyle(color: colors.onSurfaceVariant, fontSize: 12),
              ),
              const SizedBox(height: 6),
              Text(
                hit.text,
                style: const TextStyle(fontSize: 14, height: 1.45),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget conversation(Chat chat) {
    final colors = Theme.of(context).colorScheme;
    final query = search.text.trim().toLowerCase();
    final hits = transcriptSearch.find(prefs, videos, chat.id, query);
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
              if (showingUnfiled)
                const Icon(LucideIcons.archive)
              else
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
              if (!showingUnfiled) chatMenu(chat),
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
              if (query.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Text('${entries.length + hits.length}'),
                ),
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
                itemCount: entries.isEmpty && hits.isEmpty
                    ? 1
                    : entries.length + hits.length,
                separatorBuilder: (_, _) => const SizedBox(height: 16),
                itemBuilder: (_, i) {
                  if (entries.isEmpty && hits.isEmpty) {
                    return Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        query.isEmpty
                            ? 'Здесь пока нет записей. Нажмите «Добавить», чтобы создать пост или выбрать файл.'
                            : 'Записи не найдены',
                        textAlign: TextAlign.center,
                      ),
                    );
                  }
                  if (i >= entries.length) {
                    return transcriptCard(hits[i - entries.length]);
                  }
                  return recordingCard(entries[i]);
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
  const VideoCover({
    super.key,
    required this.id,
    required this.api,
    required this.workspace,
  });
  final WorkspaceSync workspace;
  final LibraryApi api;
  final String id;
  @override
  State<VideoCover> createState() => _VideoCoverState();
}

class _VideoCoverState extends State<VideoCover> {
  late final file = widget.workspace.cover(widget.id, () async {
    if (!mounted) return null;
    final link = await widget.api.playback(widget.id);
    return storageUri(link, videoId: widget.id)?.toString();
  });
  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(8),
    child: AspectRatio(
      aspectRatio: isDesktopPlatform(defaultTargetPlatform) ? 3.4 : 2.22,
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
