part of 'library.dart';

class _DesktopLibrary extends StatelessWidget {
  const _DesktopLibrary(this.library);
  final _VideoLibraryState library;

  bool get windows => defaultTargetPlatform == TargetPlatform.windows;
  String get modifier => windows ? 'Ctrl+' : '⌘';
  SingleActivator shortcut(LogicalKeyboardKey key) =>
      SingleActivator(key, control: windows, meta: !windows);

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final wide = MediaQuery.sizeOf(context).width >= 1200;
    final rail = wide ? 92.0 : 80.0;
    final sidebar = wide ? 280.0 : 230.0;
    final chat = library.selected;
    final open = library.watching;
    final active = colors.brightness == Brightness.dark
        ? const Color(0xff524437)
        : const Color(0xffffebcc);
    final background = Color.alphaBlend(
      colors.onSurface.withValues(alpha: .025),
      colors.surface,
    );
    final border = BorderSide(color: colors.outlineVariant);

    return CallbackShortcuts(
      bindings: library.fullscreen
          ? {}
          : {
              shortcut(LogicalKeyboardKey.keyN): library.edit,
              shortcut(LogicalKeyboardKey.keyR): library.load,
              if (chat != null && !library.showingUnfiled && !library.plan)
                shortcut(LogicalKeyboardKey.keyO): library.add,
              if (chat != null || library.plan)
                shortcut(LogicalKeyboardKey.keyF): () {
                  library.closePlayer();
                  library.searchFocus.requestFocus();
                },
              shortcut(LogicalKeyboardKey.comma): library.toggleSettings,
              const SingleActivator(LogicalKeyboardKey.escape): () {
                if (open != null) {
                  library.closePlayer();
                } else if (library.settings) {
                  library.toggleSettings();
                } else {
                  library.clearSearch();
                }
              },
            },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          body: Stack(
            fit: StackFit.expand,
            children: [
              ExcludeFocus(
                excluding: library.fullscreen,
                child: Column(
                  children: [
                    _header(colors),
                    const Divider(),
                    Expanded(
                      child: Row(
                        children: [
                          Container(
                            width: rail,
                            decoration: BoxDecoration(
                              color: background,
                              border: Border(right: border),
                            ),
                            child: _folders(colors, active),
                          ),
                          Container(
                            width: sidebar,
                            decoration: BoxDecoration(
                              border: Border(right: border),
                            ),
                            child: library.settings
                                ? library.preferences()
                                : _chats(colors, active),
                          ),
                          Expanded(
                            child: Column(
                              children: [
                                if (library.loading)
                                  const LinearProgressIndicator(),
                                if (library.error != null)
                                  ListTile(
                                    title: Text(library.error!),
                                    trailing: IconButton(
                                      tooltip: 'Обновить список',
                                      onPressed: library.load,
                                      icon: const Icon(LucideIcons.refreshCw),
                                    ),
                                  ),
                                if (library.plan || chat != null)
                                  Expanded(
                                    child: _feed(
                                      context,
                                      library.plan ? null : chat,
                                      background,
                                    ),
                                  )
                                else if (!library.loading &&
                                    library.error == null)
                                  Expanded(
                                    child: Center(
                                      child: FilledButton.icon(
                                        onPressed: library.edit,
                                        icon: const Icon(LucideIcons.plus),
                                        label: const Text('Создать чат'),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              if (open != null)
                Positioned.fill(
                  top: library.fullscreen ? 0 : 64,
                  left: library.fullscreen ? 0 : rail + sidebar,
                  child: _PlayerDock(
                    prefs: library.prefs,
                    fullscreen: library.fullscreen,
                    child: S3Player(
                      key: ValueKey(open.id),
                      study: library.study(open),
                      title: open.title,
                      videoId: open.id,
                      format: open.format,
                      editRecording: () => library.editEntry(open),
                      requestLink: () => library.api.playback(open.id),
                      onClose: library.closePlayer,
                      onFullscreen: library.expandPlayer,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _header(ColorScheme colors) {
    final dark = colors.brightness == Brightness.dark;
    return SizedBox(
      height: 63,
      child: Padding(
        padding: const EdgeInsets.only(left: 24, right: 40),
        child: Row(
          children: [
            Container(
              width: 34,
              height: 34,
              decoration: BoxDecoration(
                color: const Color(0xff223b4a),
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Icon(
                LucideIcons.bookOpen,
                size: 20,
                color: Colors.white,
              ),
            ),
            const SizedBox(width: 10),
            const Text(
              'Media Knowledge',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                letterSpacing: -.5,
              ),
            ),
            const Spacer(),
            IconButton(
              tooltip: dark ? 'Светлая тема' : 'Тёмная тема',
              onPressed: library.config.toggleTheme,
              icon: Icon(dark ? LucideIcons.sun : LucideIcons.moon, size: 18),
            ),
            const SizedBox(width: 34),
            Tooltip(
              message: 'Настройки  $modifier,',
              child: TextButton.icon(
                onPressed: library.toggleSettings,
                icon: Badge(
                  isLabelVisible: library.config.updateAvailable,
                  child: const Icon(LucideIcons.settings, size: 18),
                ),
                label: Text(
                  library.config.version ?? 'Настройки',
                  style: const TextStyle(fontSize: 12),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _folders(ColorScheme colors, Color active) {
    Widget item(
      String label,
      IconData icon,
      bool current,
      VoidCallback select,
    ) => Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Material(
        color: current ? active : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          onTap: select,
          borderRadius: BorderRadius.circular(12),
          child: SizedBox(
            height: 73,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  icon,
                  size: 20,
                  color: current ? colors.onSurface : colors.onSurfaceVariant,
                ),
                const SizedBox(height: 7),
                Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: current ? colors.onSurface : colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 21),
      children: [
        item(
          'Мой план',
          LucideIcons.listOrdered,
          library.plan,
          library.openPlan,
        ),
        for (final name in library.folders)
          item(
            name,
            library.folder == name && !library.plan
                ? LucideIcons.folderOpen
                : LucideIcons.folder,
            library.folder == name && !library.plan,
            () => library.selectFolder(name),
          ),
        IconButton(
          tooltip: 'Создать папку',
          onPressed: library.createFolder,
          icon: const Icon(LucideIcons.plus, size: 19),
        ),
      ],
    );
  }

  Widget _chats(ColorScheme colors, Color active) {
    final chats = library.visibleChats('');
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 30, 20, 22),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  library.folder,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -.6,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Новый чат  ${modifier}N',
                onPressed: library.edit,
                icon: const Icon(LucideIcons.plus, size: 18),
              ),
            ],
          ),
        ),
        Expanded(
          child: ReorderableListView.builder(
            buildDefaultDragHandles: false,
            onReorderItem: (from, to) => library.reorderChats(chats, from, to),
            padding: const EdgeInsets.symmetric(horizontal: 6),
            itemCount: chats.length,
            itemBuilder: (context, index) {
              final chat = chats[index];
              final pinned = library.pins.contains(chat.id);
              final last = library.videos
                  .where((e) => e.chatId == chat.id)
                  .firstOrNull;
              final current = library.selected?.id == chat.id && !library.plan;
              return ReorderableDragStartListener(
                key: ValueKey(chat.id),
                index: index,
                enabled: !pinned,
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Material(
                    color: current ? active : Colors.transparent,
                    borderRadius: BorderRadius.circular(12),
                    child: _ChatHover(
                      builder: (show) => InkWell(
                        mouseCursor: pinned
                            ? SystemMouseCursors.click
                            : SystemMouseCursors.grab,
                        borderRadius: BorderRadius.circular(12),
                        onTap: () => library.navigate(chat: chat),
                        onSecondaryTap: () => library.actions(chat, chats),
                        child: SizedBox(
                          height: 59,
                          child: Row(
                            children: [
                              const SizedBox(width: 12),
                              Avatar(chat),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      chat.title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                    const SizedBox(height: 3),
                                    Text(
                                      last?.title ?? 'Нет записей',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: colors.onSurfaceVariant,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              AnimatedOpacity(
                                opacity: show || pinned ? 1 : 0,
                                duration:
                                    MediaQuery.disableAnimationsOf(context)
                                    ? Duration.zero
                                    : const Duration(milliseconds: 120),
                                child: IconButton(
                                  tooltip: 'Действия с чатом',
                                  onPressed: () => library.actions(chat, chats),
                                  icon: Icon(
                                    pinned
                                        ? LucideIcons.pin
                                        : LucideIcons.ellipsis,
                                    size: 15,
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        const Divider(),
        SizedBox(
          height: 75,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: Row(
              children: [
                InkWell(
                  onTap: library.profile,
                  customBorder: const CircleBorder(),
                  child: library.portrait(16),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    library.prefs.getString('profile') ?? 'Вы владелец',
                    style: const TextStyle(fontSize: 12),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _cards(Chat? chat, List<VideoEntry> entries, bool reorder) {
    Widget card(BuildContext context, int index) => Padding(
      key: ValueKey(entries[index].id),
      padding: const EdgeInsets.only(bottom: 16),
      child: Align(
        alignment: Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: library.recordingCard(
            entries[index],
            dragIndex: reorder ? index : null,
          ),
        ),
      ),
    );
    const padding = EdgeInsets.symmetric(horizontal: 30, vertical: 18);
    if (reorder) {
      return ReorderableListView.builder(
        buildDefaultDragHandles: false,
        padding: padding,
        itemBuilder: card,
        itemCount: entries.length,
        onReorderItem: (from, to) => library.reorderPlan(entries, from, to),
      );
    }
    return ListView.builder(
      key: PageStorageKey(chat?.id ?? 'plan'),
      padding: padding,
      itemBuilder: card,
      itemCount: entries.length,
    );
  }

  Widget _feed(BuildContext context, Chat? chat, Color background) {
    final query = library.search.text.toLowerCase().trim();
    final entries = library.videos
        .where(
          (e) =>
              (chat == null
                  ? (library.history
                        ? library.completed(e) != null
                        : library.planned.contains(e.id))
                  : e.chatId == chat.id) &&
              ('${e.title} ${e.description}').toLowerCase().contains(query),
        )
        .toList();
    if (chat == null && library.history) {
      entries.sort(
        (a, b) => library.completed(b)!.compareTo(library.completed(a)!),
      );
    } else if (chat == null) {
      entries.sort(
        (a, b) => library.planned
            .indexOf(a.id)
            .compareTo(library.planned.indexOf(b.id)),
      );
    }
    return Column(
      children: [
        SizedBox(
          height: 51,
          child: Row(
            children: [
              const SizedBox(width: 20),
              if (chat == null)
                const Icon(LucideIcons.listOrdered)
              else if (library.showingUnfiled)
                const Icon(LucideIcons.archive)
              else
                Avatar(chat, size: 32),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  chat?.title ?? 'Мой план',
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Обновить список  ${modifier}R',
                onPressed: library.loading ? null : library.load,
                icon: const Icon(LucideIcons.refreshCw, size: 16),
              ),
              if (chat != null && !library.showingUnfiled)
                library.chatMenu(chat),
              const SizedBox(width: 16),
            ],
          ),
        ),
        if (chat == null)
          Row(
            children: [
              const SizedBox(width: 20),
              for (final history in [false, true])
                TextButton(
                  onPressed: () => library.switchHistory(history),
                  style: TextButton.styleFrom(
                    backgroundColor: library.history == history
                        ? const Color(0x33ffbe60)
                        : null,
                  ),
                  child: Text(history ? 'Пройденные' : 'Обучение'),
                ),
            ],
          ),
        const Divider(),
        SizedBox(
          height: 56,
          child: Row(
            children: [
              const SizedBox(width: 22),
              PopupMenuButton<VideoEntry>(
                tooltip: 'Список записей',
                enabled: entries.isNotEmpty,
                icon: const Icon(LucideIcons.listOrdered, size: 18),
                onSelected: library.play,
                itemBuilder: (_) => [
                  for (final entry in entries)
                    PopupMenuItem(
                      value: entry,
                      child: Text(
                        entry.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
              ),
              const SizedBox(width: 16),
              const Icon(LucideIcons.search, size: 15),
              const SizedBox(width: 8),
              Expanded(child: library.searchField(true)),
              const SizedBox(width: 30),
            ],
          ),
        ),
        const Divider(),
        Expanded(
          child: ColoredBox(
            color: background,
            child: entries.isEmpty
                ? Center(
                    child: Text(
                      query.isNotEmpty
                          ? 'Записи не найдены'
                          : chat == null
                          ? (library.history
                                ? 'Пройденных записей пока нет'
                                : 'Добавьте записи в план из чатов')
                          : 'В этом чате пока нет записей',
                    ),
                  )
                : _cards(
                    chat,
                    entries,
                    chat == null && !library.history && query.isEmpty,
                  ),
          ),
        ),
        if (chat != null && !library.showingUnfiled) ...[
          const Divider(),
          SizedBox(
            height: 75,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8),
                    ),
                    side: BorderSide(color: Theme.of(context).dividerColor),
                    minimumSize: const Size(0, 42),
                  ),
                  icon: const Icon(LucideIcons.paperclip, size: 16),
                  onPressed: library.add,
                  label: const Text('Добавить запись'),
                ),
                const SizedBox(width: 10),
                Flexible(
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                    ),
                    onPressed: library.composePost,
                    icon: const Icon(LucideIcons.fileText, size: 16),
                    label: const Text(
                      'Написать пост',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                const SizedBox(width: 30),
              ],
            ),
          ),
        ],
      ],
    );
  }
}

class _ChatHover extends StatefulWidget {
  const _ChatHover({required this.builder});
  final Widget Function(bool) builder;
  @override
  State<_ChatHover> createState() => _ChatHoverState();
}

class _ChatHoverState extends State<_ChatHover> {
  bool hover = false, focus = false;
  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) => setState(() => hover = true),
    onExit: (_) => setState(() => hover = false),
    child: Focus(
      canRequestFocus: false,
      onFocusChange: (value) => setState(() => focus = value),
      child: widget.builder(hover || focus),
    ),
  );
}

class _PlayerDock extends StatefulWidget {
  const _PlayerDock({
    required this.prefs,
    required this.fullscreen,
    required this.child,
  });
  final SharedPreferences prefs;
  final bool fullscreen;
  final Widget child;
  @override
  State<_PlayerDock> createState() => _PlayerDockState();
}

class _PlayerDockState extends State<_PlayerDock> {
  static const defaultWidth = 520.0;
  static const key = 'playerPanelWidth';
  late double preferred = widget.prefs.getDouble(key) ?? defaultWidth;
  bool focused = false;
  final handle = FocusNode();

  @override
  void dispose() {
    handle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final colors = Theme.of(context).colorScheme;
      final max = bounds.maxWidth;
      final min = max < 360 ? max : 360.0;
      final width = widget.fullscreen ? max : preferred.clamp(min, max);
      void resize(double next, {bool save = true}) {
        setState(() => preferred = next.clamp(min, max));
        if (save) widget.prefs.setDouble(key, preferred);
      }

      return Align(
        alignment: Alignment.centerRight,
        child: Container(
          width: width,
          decoration: BoxDecoration(
            color: colors.surface,
            border: widget.fullscreen
                ? null
                : Border(left: BorderSide(color: colors.outlineVariant)),
            boxShadow: const [
              BoxShadow(color: Color(0x10000000), blurRadius: 28),
            ],
          ),
          child: Stack(
            fit: StackFit.expand,
            children: [
              widget.child,
              if (!widget.fullscreen)
                Positioned(
                  left: 0,
                  top: 0,
                  bottom: 0,
                  width: 10,
                  child: CallbackShortcuts(
                    bindings: {
                      const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
                          resize(width + 24),
                      const SingleActivator(
                        LogicalKeyboardKey.arrowRight,
                      ): () =>
                          resize(width - 24),
                      const SingleActivator(LogicalKeyboardKey.home): () =>
                          resize(min),
                      const SingleActivator(LogicalKeyboardKey.end): () =>
                          resize(max),
                      const SingleActivator(LogicalKeyboardKey.enter): () =>
                          resize(defaultWidth),
                    },
                    child: Focus(
                      focusNode: handle,
                      onFocusChange: (value) => setState(() => focused = value),
                      child: Semantics(
                        label: 'Ширина панели просмотра',
                        value: width.round().toString(),
                        increasedValue: (width + 24)
                            .clamp(min, max)
                            .round()
                            .toString(),
                        decreasedValue: (width - 24)
                            .clamp(min, max)
                            .round()
                            .toString(),
                        onIncrease: () => resize(width + 24),
                        onDecrease: () => resize(width - 24),
                        child: MouseRegion(
                          cursor: SystemMouseCursors.resizeColumn,
                          child: GestureDetector(
                            key: const ValueKey('resize-player'),
                            behavior: HitTestBehavior.opaque,
                            onTapDown: (_) => handle.requestFocus(),
                            onDoubleTap: () => resize(defaultWidth),
                            onHorizontalDragStart: (_) => handle.requestFocus(),
                            onHorizontalDragUpdate: (event) => resize(
                              MediaQuery.sizeOf(context).width -
                                  event.globalPosition.dx,
                              save: false,
                            ),
                            onHorizontalDragEnd: (_) =>
                                widget.prefs.setDouble(key, preferred),
                            child: Align(
                              alignment: Alignment.centerLeft,
                              child: Container(
                                width: 3,
                                height: 42,
                                color: focused
                                    ? const Color(0xffffbe60)
                                    : colors.onSurfaceVariant.withValues(
                                        alpha: .5,
                                      ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    },
  );
}
