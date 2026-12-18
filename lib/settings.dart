import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'design.dart';

Uri? serverOrigin(String text) {
  final uri = Uri.tryParse(text.trim());
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      (uri.path.isNotEmpty && uri.path != '/')) {
    return null;
  }
  return Uri.parse(uri.origin);
}

class ConnectionForm extends StatefulWidget {
  const ConnectionForm(this.client, this.origin, {super.key});
  final http.Client client;
  final Uri? origin;
  @override
  State<ConnectionForm> createState() => _ConnectionFormState();
}

class _ConnectionFormState extends State<ConnectionForm> {
  late final input = TextEditingController(text: widget.origin?.origin);
  bool busy = false;
  String? error;
  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  Future<void> connect() async {
    if (busy) return;
    final uri = serverOrigin(input.text);
    if (uri == null) {
      setState(
        () => error = 'Нужен HTTPS-адрес без пути, пароля и параметров.',
      );
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final res = await widget.client
          .get(uri.resolve('/api/readyz'))
          .timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) throw const FormatException();
      if (mounted) Navigator.pop(context, uri);
    } catch (_) {
      if (mounted) {
        setState(() {
          error = 'Проверьте адрес и подключение Tailscale.';
          busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const FieldLabel('Адрес сервера'),
      TextField(
        controller: input,
        enabled: !busy,
        keyboardType: TextInputType.url,
        autocorrect: false,
        onSubmitted: (_) => connect(),
        decoration: InputDecoration(
          hintText: 'https://server.example:10001',
          errorText: error,
          errorMaxLines: 3,
          suffixIcon: IconButton(
            tooltip: 'Вставить адрес',
            icon: const Icon(LucideIcons.clipboardPaste, size: 18),
            onPressed: () async {
              final data = await Clipboard.getData(Clipboard.kTextPlain);
              if (mounted && data?.text != null) {
                input.text = data!.text!.trim();
              }
            },
          ),
        ),
      ),
      const SizedBox(height: 16),
      FilledButton(
        onPressed: busy ? null : connect,
        child: Text(busy ? 'Подключаемся…' : 'Подключиться'),
      ),
    ],
  );
}

class AboutContent extends StatelessWidget {
  const AboutContent({
    super.key,
    required this.info,
    required this.status,
    required this.checking,
    required this.onCheck,
    required this.onDownload,
  });
  final PackageInfo? info;
  final String status;
  final bool checking;
  final VoidCallback onCheck;
  final VoidCallback? onDownload;
  @override
  Widget build(BuildContext context) {
    final small = TextStyle(
      fontSize: 13,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: const Color(0xff223b4a),
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Icon(
                LucideIcons.bookOpen,
                size: 22,
                color: Colors.white,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Media Knowledge',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                  ),
                  if (info != null)
                    Text(
                      'Версия ${info!.version} · сборка ${info!.buildNumber}',
                      style: small,
                    ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),
        const Divider(),
        const SizedBox(height: 12),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  onDownload != null && !checking ? status : 'Обновления',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                Text('Стабильный канал', style: small),
              ],
            ),
            if (onDownload != null && !checking)
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                onPressed: onDownload,
                icon: const Icon(LucideIcons.download, size: 15),
                label: const Text(
                  'Скачать',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
              )
            else
              TextButton.icon(
                onPressed: checking ? null : onCheck,
                icon: checking
                    ? const SizedBox.square(
                        dimension: 15,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(LucideIcons.refreshCw, size: 15),
                label: Text(checking ? 'Проверяем…' : 'Проверить'),
              ),
          ],
        ),
        if (status.isNotEmpty && (onDownload == null || checking))
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Semantics(
              liveRegion: true,
              child: Text(status, style: small),
            ),
          ),
      ],
    );
  }
}
