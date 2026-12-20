import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:http/http.dart' as http;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'design.dart';
import 'library_api.dart';
import 's3_player.dart';
import 'settings.dart';
import 'study_sync.dart';

String _error(Object e) => e is LibraryError
    ? e.message
    : 'Нет связи с медиатекой. Проверьте Tailscale и повторите попытку.';

class ManageInvitations extends StatefulWidget {
  const ManageInvitations(this.api, this.chats, {super.key});
  final LibraryApi api;
  final List<Chat> chats;
  @override
  State<ManageInvitations> createState() => _ManageInvitationsState();
}

class _ManageInvitationsState extends State<ManageInvitations> {
  List<Map> rows = [];
  bool busy = false;
  String? error;

  @override
  void initState() {
    super.initState();
    refresh();
  }

  Future<void> refresh([String? revoke]) async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (revoke != null) await widget.api.revoke(revoke);
      rows = await widget.api.invitations();
    } catch (e) {
      error = _error(e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> remove(Map row) async {
    final label = row['active'] == true
        ? 'Отозвать доступ'
        : 'Отменить приглашение';
    final ok = await panel<bool>(
      context,
      label,
      Builder(
        builder: (ctx) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('${row["login"]} · ${title(row)}'),
            const SizedBox(height: 12),
            if (row['active'] == true)
              const Text(
                'Новых ссылок на записи участник не получит. Ранее выданные могут действовать до 15 минут.',
              ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(label),
            ),
          ],
        ),
      ),
    );
    if (mounted && ok == true) await refresh(row['id'] as String);
  }

  String title(Map row) =>
      widget.chats.where((c) => c.id == row['chatId']).firstOrNull?.title ??
      'Чат недоступен';

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (widget.chats.isEmpty)
        const Text('Сначала создайте чат.')
      else
        Preference(LucideIcons.userPlus, 'Пригласить читателя', () async {
          if (busy) return;
          await panel<void>(
            context,
            'Пригласить читателя',
            _InviteForm(widget.api, widget.chats),
          );
          if (mounted) await refresh();
        }),
      if (busy) const LinearProgressIndicator(),
      if (error != null) ...[
        Text(error!),
        TextButton(onPressed: () => refresh(), child: const Text('Повторить')),
      ],
      for (final row in rows)
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(row['login'] as String),
          subtitle: Text(
            '${title(row)} · ${row["active"] == true ? "Просмотр" : "Ожидает принятия"}',
          ),
          trailing: PopupMenuButton<String>(
            enabled: !busy,
            onSelected: (_) => remove(row),
            icon: const Icon(LucideIcons.ellipsis),
            itemBuilder: (_) => [
              PopupMenuItem(
                value: 'remove',
                child: Text(
                  row['active'] == true
                      ? 'Отозвать доступ'
                      : 'Отменить приглашение',
                ),
              ),
            ],
          ),
        ),
    ],
  );
}

class _InviteForm extends StatefulWidget {
  const _InviteForm(this.api, this.chats);
  final LibraryApi api;
  final List<Chat> chats;
  @override
  State<_InviteForm> createState() => _InviteFormState();
}

class _InviteFormState extends State<_InviteForm> {
  String login = '';
  String? chat, link, error;
  bool busy = false;

  Future<void> submit() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      link ??= await widget.api.invite(chat!, login);
      if (!mounted) return;
      await Clipboard.setData(ClipboardData(text: link!));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Приглашение скопировано')),
        );
        Navigator.pop(context);
      }
    } catch (e) {
      error = link == null
          ? _error(e)
          : 'Не удалось скопировать ссылку. Повторите копирование.';
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      TextField(
        enabled: !busy && link == null,
        keyboardType: TextInputType.emailAddress,
        autocorrect: false,
        decoration: const InputDecoration(labelText: 'Логин в Tailscale'),
        onChanged: (v) => setState(() => login = v.trim()),
      ),
      const SizedBox(height: 16),
      DropdownButtonFormField<String>(
        isExpanded: true,
        decoration: const InputDecoration(labelText: 'Чат'),
        items: [
          for (final c in widget.chats)
            DropdownMenuItem(
              value: c.id,
              child: Text(c.title, overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: busy || link != null
            ? null
            : (v) => setState(() => chat = v),
      ),
      const SizedBox(height: 16),
      const Text(
        'Только просмотр всех текущих и будущих материалов этого чата. Нужен отдельный доступ к закрытой сети.',
      ),
      const SizedBox(height: 12),
      const Text(
        'Передайте ссылку лично. Она действует 24 часа. После отзыва доступа выданные ссылки на видео и аудио могут работать ещё 15 минут. Сохранённые файлы останутся у читателя.',
      ),
      if (error != null)
        Text(
          error!,
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
      const SizedBox(height: 20),
      FilledButton(
        onPressed: busy || chat == null || login.isEmpty ? null : submit,
        child: Text(
          link == null ? 'Создать и скопировать ссылку' : 'Скопировать ссылку',
        ),
      ),
    ],
  );
}

({Uri server, String token})? parseInvitation(String raw) {
  final uri = Uri.tryParse(raw.trim());
  if (uri == null ||
      uri.scheme != 'mediaknowledge' ||
      uri.authority != 'invite' ||
      uri.path.isNotEmpty ||
      uri.queryParametersAll.length != 1 ||
      uri.queryParametersAll['server']?.length != 1 ||
      !RegExp(r'^[a-f0-9]{64}$').hasMatch(uri.fragment)) {
    return null;
  }
  final server = serverOrigin(uri.queryParameters['server']!);
  if (server == null || !server.host.endsWith('.ts.net')) return null;
  return (server: server, token: uri.fragment);
}

class ReaderAccess extends StatefulWidget {
  const ReaderAccess(this.client, this.prefs, {super.key});
  final http.Client client;
  final SharedPreferences prefs;
  @override
  State<ReaderAccess> createState() => _ReaderAccessState();
}

class _ReaderAccessState extends State<ReaderAccess> {
  LibraryApi? api;
  List<Map> chats = [];
  String? error;
  bool busy = false;
  bool existing = false;
  final link = TextEditingController();
  static const key = 'reader.lastServer';

  @override
  void initState() {
    super.initState();
    final server = serverOrigin(widget.prefs.getString(key) ?? '');
    if (server != null && server.host.endsWith('.ts.net')) {
      api = LibraryApi(server, widget.client);
      refresh();
    }
  }

  @override
  void dispose() {
    link.dispose();
    super.dispose();
  }

  Future<void> refresh() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      chats = await api!.sharedChats();
    } catch (e) {
      chats = [];
      error = _error(e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<bool> confirm(String title, String message, String action) async =>
      await panel<bool>(
        context,
        title,
        Builder(
          builder: (ctx) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(message),
              const SizedBox(height: 18),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(action),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Позже'),
              ),
            ],
          ),
        ),
      ) ==
      true;

  Future<void> accept() async {
    final invite = parseInvitation(link.text);
    if (existing) {
      final server = invite?.server ?? serverOrigin(link.text);
      if (server == null || !server.host.endsWith('.ts.net')) {
        setState(
          () => error =
              'Вставьте приглашение или HTTPS-адрес медиатеки в Tailscale.',
        );
        return;
      }
      setState(() {
        busy = true;
        error = null;
      });
      try {
        if (!await confirm(
              'Подключить устройство?',
              'Запросить доступные вам чаты на ${server.origin}? Код приглашения не отправляется.',
              'Открыть чаты',
            ) ||
            !mounted) {
          return;
        }
        final reader = LibraryApi(server, widget.client);
        final available = await reader.sharedChats();
        if (!mounted) return;
        if (available.isEmpty) {
          error =
              'У этого аккаунта пока нет доступных чатов. Проверьте логин Tailscale.';
          return;
        }
        await widget.prefs.setString(key, server.origin);
        if (!mounted) return;
        api = reader;
        chats = available;
        link.clear();
        existing = false;
      } catch (e) {
        error = _error(e);
      } finally {
        if (mounted) setState(() => busy = false);
      }
      return;
    }
    if (invite == null) {
      setState(
        () => error = 'Вставьте ссылку приглашения в закрытую медиатеку.',
      );
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (!await confirm(
            'Проверить приглашение?',
            'Отправить код на ${invite.server.origin}? Продолжайте, только если узнаёте сервер.',
            'Проверить',
          ) ||
          !mounted) {
        return;
      }
      final reader = LibraryApi(invite.server, widget.client);
      final preview = await reader.redeem(invite.token, accept: false);
      if (!mounted ||
          !await confirm(
            'Приглашение в чат',
            '${preview["title"]} · Только просмотр\n${invite.server.origin}',
            'Принять',
          ) ||
          !mounted) {
        return;
      }
      final accepted = await reader.redeem(invite.token, accept: true);
      await widget.prefs.setString(key, invite.server.origin);
      if (!mounted) return;
      api = reader;
      chats = [];
      link.clear();
      await refresh();
      if (mounted && chats.any((c) => c['chatId'] == accepted['chatId'])) {
        await open(accepted);
      }
    } catch (e) {
      error = _error(e);
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> open(Map chat) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) =>
            _ReaderChat(api!, chat['chatId'] as String, widget.prefs),
      ),
    );
    if (mounted) await refresh();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('По приглашению')),
    body: SafeArea(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: ListView(
            padding: const EdgeInsets.all(18),
            children: [
              Text(
                existing
                    ? 'Включите Tailscale под тем же логином. Вставьте адрес медиатеки или прежнее приглашение.'
                    : 'Включите Tailscale под своим логином. Вставьте приглашение, которое прислал владелец.',
              ),
              const SizedBox(height: 16),
              TextField(
                controller: link,
                enabled: !busy,
                autocorrect: false,
                enableSuggestions: false,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: existing
                      ? 'Адрес или приглашение'
                      : 'Ссылка приглашения',
                ),
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: busy ? null : accept,
                child: Text(
                  busy
                      ? 'Проверяем доступ…'
                      : existing
                      ? 'Подключить устройство'
                      : 'Открыть по ссылке',
                ),
              ),
              TextButton(
                onPressed: busy
                    ? null
                    : () => setState(() {
                        existing = !existing;
                        error = null;
                      }),
                child: Text(
                  existing
                      ? 'У меня новое приглашение'
                      : 'У меня уже есть доступ',
                ),
              ),
              if (error != null)
                Text(
                  error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              if (api != null) ...[
                const SizedBox(height: 22),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Доступные чаты'),
                  subtitle: Text(api!.origin.host),
                  trailing: IconButton(
                    onPressed: busy ? null : refresh,
                    icon: const Icon(LucideIcons.refreshCw),
                    tooltip: 'Обновить',
                  ),
                ),
                if (chats.isEmpty && !busy && error == null)
                  const Text('Доступных чатов пока нет.'),
                for (final chat in chats)
                  ListTile(
                    leading: const Icon(LucideIcons.hash),
                    title: Text(chat['title'] as String),
                    onTap: busy ? null : () => open(chat),
                  ),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}

class _ReaderChat extends StatefulWidget {
  const _ReaderChat(this.api, this.id, this.prefs);
  final SharedPreferences prefs;
  final LibraryApi api;
  final String id;
  @override
  State<_ReaderChat> createState() => _ReaderChatState();
}

class _ReaderChatState extends State<_ReaderChat> with WidgetsBindingObserver {
  Timer? timer;
  Map? chat, playing;
  final studies = <String, StudySync>{};
  void clearAccess() {
    studies.clear();
    chat = null;
    playing = null;
    if (!mounted) return;
    final page = ModalRoute.of(context);
    if (page != null && page.isActive && !page.isCurrent) {
      Navigator.of(context).popUntil((route) => route == page);
    }
  }

  Future<void> checkAccess() async {
    final rows = await widget.api.sharedChats();
    if (!rows.any(
      (c) => c['chatId'] == widget.id && c['grantId'] == chat?['grantId'],
    )) {
      throw const LibraryError('Доступ к чату закрыт.');
    }
    for (final study in studies.values.toList()) {
      if (mounted && (playing?['id'] == study.id || study.pending)) {
        unawaited(study.refresh());
      }
    }
  }

  String? error;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    load();
    timer = Timer.periodic(
      const Duration(seconds: 15),
      (_) => load(check: true),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    timer?.cancel();
    super.dispose();
  }

  Future<void> load({bool check = false}) async {
    if (busy || check && chat == null) return;
    busy = true;
    try {
      if (check) {
        await checkAccess();
        return;
      }
      final data = await widget.api.sharedChat(widget.id);
      if (chat != null && data['grantId'] != chat!['grantId']) {
        throw const LibraryError(
          'Аккаунт или разрешение изменились. Откройте чат заново.',
        );
      }
      chat = data;
      if (playing != null &&
          !(chat!['videos'] as List).any((v) => v['id'] == playing!['id'])) {
        playing = null;
      }
      error = null;
    } catch (e) {
      clearAccess();
      error = _error(e);
    } finally {
      busy = false;
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = playing;
    if (item != null) {
      return S3Player(
        readOnly: true,
        study: studies[item['id']],
        videoId: item['id'],
        title: item['title'],
        format: item['format'],
        requestLink: () => widget.api.sharedLink(widget.id, item['id']),
        onClose: () => setState(() => playing = null),
      );
    }
    final data = chat;
    return Scaffold(
      appBar: AppBar(
        title: Text(data?['title'] ?? 'Просмотр'),
        actions: [
          IconButton(
            onPressed: load,
            icon: const Icon(LucideIcons.refreshCw),
            tooltip: 'Обновить',
          ),
        ],
      ),
      body: SafeArea(
        child: data == null
            ? Center(
                child: error == null
                    ? const CircularProgressIndicator()
                    : Text(error!),
              )
            : ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if ((data['posts'] as List).isEmpty &&
                      (data['videos'] as List).isEmpty)
                    const Text('В чате пока нет материалов.'),
                  for (final v in data['videos'] as List)
                    Card(
                      child: ListTile(
                        leading: const Icon(LucideIcons.play),
                        title: Text(v['title']),
                        subtitle: Text(v['description']),
                        onTap: () => setState(() {
                          if (data['grantId'] case final String grant) {
                            studies.putIfAbsent(
                              v['id'],
                              () => StudySync(
                                widget.api,
                                widget.prefs,
                                v['id'],
                                v['format'],
                                grantId: grant,
                              ),
                            );
                          }
                          playing = v;
                        }),
                      ),
                    ),
                  for (final p in data['posts'] as List)
                    Card(
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              p['title'],
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            MarkdownBody(
                              data: p['body'],
                              imageBuilder: (_, _, _) =>
                                  const SizedBox.shrink(),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
      ),
    );
  }
}
