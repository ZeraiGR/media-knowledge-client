import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'updates.dart';
import 'library.dart';
import 'owner_profile.dart';
import 's3_player.dart';
import 'record_links.dart';

import 'design.dart';
import 'settings.dart';
import 'invitations.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

void main() {
  LucideIcons.forceCompileTimeTreeShaking();
  runApp(const MediaKnowledgeApp());
}

class MediaKnowledgeApp extends StatefulWidget {
  const MediaKnowledgeApp({super.key, this.client});
  final http.Client? client;
  @override
  State<MediaKnowledgeApp> createState() => _MediaKnowledgeAppState();
}

class _MediaKnowledgeAppState extends State<MediaKnowledgeApp>
    with WidgetsBindingObserver {
  late final _client = widget.client ?? http.Client();
  final _updates = ValueNotifier(0);
  SharedPreferences? _prefs;
  bool? _dark;
  Timer? _timer;
  AppUpdate? _update;
  String _status = 'Проверяем обновления…';
  bool _checkedManually = false;
  PackageInfo? _packageInfo;
  bool _checking = false;
  Uri? _origin;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _check();
    _loadServer();
    _timer = Timer.periodic(const Duration(hours: 4), (_) => _check());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _check();
  }

  Future<void> _loadServer() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _prefs = prefs;
      _origin = serverOrigin(prefs.getString('serverUrl') ?? '');
      _dark = prefs.getBool('dark');
    });
  }

  Future<void> _check() async {
    if (_checking) return;
    setState(() {
      _checking = true;
      _status = 'Проверяем обновления…';
    });
    _updates.value++;
    try {
      final info = await PackageInfo.fromPlatform();
      if (!mounted) return;
      setState(() => _packageInfo = info);
      if (Platform.isIOS) {
        if (mounted) {
          setState(
            () => _status =
                'Канал обновлений iOS подключим после настройки Apple Developer.',
          );
        }
        return;
      }
      final platform = Platform.isAndroid
          ? 'android'
          : Platform.isMacOS
          ? 'macos'
          : 'windows';
      final update = await checkForUpdate(_client, info.version, platform);
      if (mounted) {
        setState(() {
          _update = update;
          _status = update == null
              ? (_checkedManually ? 'Новых версий пока нет.' : '')
              : 'Доступна версия ${update.version}';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _status = 'Не удалось проверить обновления. Попробуйте позже.',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _checking = false);
        _updates.value++;
      }
    }
  }

  Future<void> _download() async {
    final update = _update;
    if (update == null) return;
    bool opened;
    try {
      opened = await launchUrl(
        update.download,
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      opened = false;
    }
    if (!opened && mounted) {
      _status = 'Не удалось открыть загрузку установщика.';
      _update = null;
      _updates.value++;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _timer?.cancel();
    _updates.dispose();
    _client.close();
    super.dispose();
  }

  void _about(BuildContext context) {
    panel<void>(
      context,
      'О приложении',
      ValueListenableBuilder(
        valueListenable: _updates,
        builder: (_, _, _) => AboutContent(
          info: _packageInfo,
          status: _status,
          checking: _checking,
          onCheck: () {
            _checkedManually = true;
            _check();
          },
          onDownload: _update == null ? null : _download,
        ),
      ),
    );
  }

  Future<void> _connect(BuildContext context) async {
    final next = await panel<Uri>(
      context,
      'Подключение',
      ConnectionForm(_client, _origin),
    );
    if (next == null || !mounted) return;
    final previous = _origin?.origin;
    final keptOrigin =
        previous == null ||
        _prefs!.containsKey(OwnerProfile.legacyOrigin) ||
        await _prefs!.setString(OwnerProfile.legacyOrigin, previous);
    if (!keptOrigin || !await _prefs!.setString('serverUrl', next.origin)) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Не удалось сохранить адрес.')),
        );
      }
      return;
    }
    if (mounted) setState(() => _origin = next);
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Media Knowledge',
    debugShowCheckedModeBanner: false,
    navigatorObservers: [playbackRoutes],
    theme: mediaTheme(Brightness.light),
    darkTheme: mediaTheme(Brightness.dark),
    themeMode: _dark == null
        ? ThemeMode.system
        : _dark!
        ? ThemeMode.dark
        : ThemeMode.light,
    home: Platform.isMacOS && Platform.environment['MK_S3_PROBE'] == '1'
        ? const S3Player(requestLink: requestProbeLink)
        : Builder(builder: _home),
  );
  Widget _home(BuildContext context) {
    final prefs = _prefs;
    if (prefs == null) return const Scaffold();
    final origin = _origin;
    if (origin == null) {
      return Scaffold(
        body: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(18, 22, 18, 24),
                children: [
                  const Text(
                    'Media Knowledge',
                    style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 24),
                  const Text(
                    'Включите Tailscale, чтобы открыть личную медиатеку.',
                  ),
                  const SizedBox(height: 18),
                  FilledButton(
                    onPressed: () => _connect(context),
                    child: const Text('Подключить медиатеку'),
                  ),
                  if (const bool.fromEnvironment('MK_READER_ACCESS'))
                    Preference(LucideIcons.usersRound, 'По приглашению', () {
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => ReaderAccess(_client, prefs),
                        ),
                      );
                    }),
                  const SizedBox(height: 18),
                  Preference(
                    LucideIcons.info,
                    'О приложении и обновления',
                    () => _about(context),
                  ),
                  if (Platform.isMacOS)
                    Preference(
                      LucideIcons.play,
                      'Открыть видео из S3',
                      () => Navigator.of(context).push(
                        MaterialPageRoute(builder: (_) => const S3Player()),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    }
    return VideoLibrary(
      key: ValueKey(origin),
      version: _packageInfo?.version,
      origin: origin,
      client: _client,
      prefs: prefs,
      updateAvailable: _update != null,
      onAbout: () => _about(context),
      onConnect: () => _connect(context),
      toggleTheme: () {
        final dark = Theme.of(context).brightness != Brightness.dark;
        setState(() => _dark = dark);
        prefs.setBool('dark', dark);
      },
    );
  }
}
