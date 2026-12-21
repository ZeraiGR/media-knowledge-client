import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

bool isDesktopPlatform(TargetPlatform platform) =>
    platform == TargetPlatform.macOS || platform == TargetPlatform.windows;

ThemeData mediaTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final surface = dark ? const Color(0xff221e22) : Colors.white;
  final ink = dark ? const Color(0xffdfdddf) : const Color(0xff262626);
  final muted = dark ? const Color(0xffc1bdc6) : const Color(0xff616c7c);
  final line = dark ? const Color(0xff454045) : const Color(0xffe5e5e5);
  final panel = dark ? const Color(0xff383438) : Colors.white;
  final border = OutlineInputBorder(
    borderRadius: BorderRadius.circular(10),
    borderSide: BorderSide(color: line),
  );
  const buttonShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(8)),
  );
  const buttonSize = Size(0, 44);
  return ThemeData(
    brightness: brightness,
    scaffoldBackgroundColor: surface,
    colorScheme:
        ColorScheme.fromSeed(
          seedColor: const Color(0xffffbe60),
          brightness: brightness,
        ).copyWith(
          surface: surface,
          onSurface: ink,
          onSurfaceVariant: muted,
          outlineVariant: line,
          surfaceContainer: panel,
          primary: ink,
          onPrimary: surface,
        ),
    dividerColor: line,
    dividerTheme: DividerThemeData(color: line, thickness: 1, space: 1),
    iconTheme: IconThemeData(color: ink, size: 18),
    appBarTheme: AppBarTheme(
      backgroundColor: surface,
      foregroundColor: ink,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        fontFamily: 'Roboto',
        color: ink,
        fontSize: 17,
        fontWeight: FontWeight.w700,
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        backgroundColor: const Color(0xffffbe60),
        foregroundColor: Colors.black,
        minimumSize: buttonSize,
        shape: buttonShape,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: buttonSize,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        shape: buttonShape,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: ink,
        minimumSize: buttonSize,
        shape: buttonShape,
        padding: const EdgeInsets.symmetric(horizontal: 8),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      isDense: true,
      border: border,
      enabledBorder: border,
      focusedBorder: border.copyWith(borderSide: BorderSide(color: muted)),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      counterStyle: const TextStyle(fontSize: 0),
    ),
  );
}

Future<T?> panel<T>(
  BuildContext context,
  String title,
  Widget child, {
  bool bottom = false,
  bool enableDrag = true,
}) {
  final colors = Theme.of(context).colorScheme;
  final mobile = bottom || MediaQuery.sizeOf(context).width < 720;
  final body = Builder(
    builder: (ctx) => SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        16,
        mobile ? 8 : 16,
        16,
        16 + MediaQuery.viewInsetsOf(ctx).bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (mobile)
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: colors.onSurface.withValues(alpha: .21),
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Закрыть',
                onPressed: () => Navigator.maybePop(ctx),
                icon: const Icon(LucideIcons.x, size: 18),
              ),
            ],
          ),
          const SizedBox(height: 10),
          child,
        ],
      ),
    ),
  );
  if (!mobile) {
    return showDialog<T>(
      context: context,
      builder: (_) => Dialog(
        backgroundColor: colors.surfaceContainer,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 416),
          child: body,
        ),
      ),
    );
  }
  return showModalBottomSheet<T>(
    context: context,
    enableDrag: enableDrag,
    barrierColor: bottom ? Colors.black.withValues(alpha: .28) : null,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: colors.surfaceContainer,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (_) => SafeArea(top: false, child: body),
  );
}

Future<bool> confirmDiscard(
  BuildContext context, {
  bool pending = false,
}) async {
  return await panel<bool>(
        context,
        'Закрыть без сохранения?',
        Builder(
          builder: (ctx) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                pending
                    ? 'Подтверждение загрузки будет потеряно.'
                    : 'Введённые данные будут потеряны.',
              ),
              const SizedBox(height: 20),
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 44),
                  side: BorderSide(
                    color: Theme.of(ctx).colorScheme.outlineVariant,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text(
                  'Продолжить редактирование',
                  textAlign: TextAlign.center,
                ),
              ),
              const SizedBox(height: 8),
              TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                style: TextButton.styleFrom(
                  foregroundColor: Theme.of(ctx).colorScheme.error,
                ),
                child: const Text('Не сохранять'),
              ),
            ],
          ),
        ),
        bottom: Theme.of(context).platform != TargetPlatform.macOS,
      ) ==
      true;
}

class Preference extends StatelessWidget {
  const Preference(
    this.icon,
    this.label,
    this.action, {
    this.arrow = true,
    this.leading,
    super.key,
  });
  final IconData icon;
  final String label;
  final VoidCallback action;
  final bool arrow;
  final Widget? leading;
  @override
  Widget build(BuildContext context) => InkWell(
    onTap: action,
    child: Container(
      constraints: const BoxConstraints(minHeight: 48),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
      child: Row(
        children: [
          leading ?? Icon(icon, size: 18),
          const SizedBox(width: 12),
          Expanded(child: Text(label, style: const TextStyle(fontSize: 14))),
          if (arrow) const Icon(LucideIcons.chevronRight, size: 16),
        ],
      ),
    ),
  );
}

class ChatNav extends StatelessWidget {
  const ChatNav({
    super.key,
    required this.onChats,
    required this.onSettings,
    this.inSettings = false,
    this.update = false,
    this.middle,
  });
  final VoidCallback onChats, onSettings;
  final bool inSettings, update;
  final Widget? middle;
  @override
  Widget build(BuildContext context) {
    final c = Theme.of(context).colorScheme;
    Widget item(
      String title,
      IconData icon,
      bool selected,
      VoidCallback action,
    ) => Expanded(
      child: Semantics(
        selected: selected,
        button: true,
        child: InkWell(
          onTap: action,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 54),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Badge(
                  isLabelVisible: update && title == 'Настройки',
                  child: Icon(
                    icon,
                    size: 20,
                    color: selected ? c.onSurface : c.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 11.2,
                    fontWeight: selected ? FontWeight.w700 : FontWeight.w400,
                    color: selected ? c.onSurface : c.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return Material(
      color: c.surface,
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Divider(),
            Row(
              children: [
                item('Чаты', LucideIcons.messageSquare, !inSettings, onChats),
                if (middle != null) Expanded(child: middle!),
                item('Настройки', LucideIcons.settings, inSettings, onSettings),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class NavAction extends StatelessWidget {
  const NavAction(this.icon, this.title, this.onTap, {super.key});
  final IconData icon;
  final String title;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => InkWell(
    onTap: onTap,
    child: ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 54),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 20),
          const SizedBox(height: 3),
          Text(title, style: const TextStyle(fontSize: 11.2)),
        ],
      ),
    ),
  );
}

class FieldLabel extends StatelessWidget {
  const FieldLabel(this.text, {super.key});
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 5),
    child: Text(
      text,
      style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
    ),
  );
}

class ActionDots extends StatelessWidget {
  const ActionDots(this.tooltip, this.actions, {this.child, super.key});

  final String tooltip;
  final List<(IconData, String, VoidCallback)> actions;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    const dots = Icon(LucideIcons.ellipsis, size: 18);
    return PopupMenuButton<int>(
      tooltip: tooltip,
      position: PopupMenuPosition.under,
      color: colors.surfaceContainer,
      elevation: 3,
      menuPadding: const EdgeInsets.symmetric(vertical: 4),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: BorderSide(color: colors.outlineVariant),
      ),
      itemBuilder: (_) => [
        for (final (index, action) in actions.indexed)
          PopupMenuItem(
            value: index,
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(action.$1, size: 16),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(action.$2, style: const TextStyle(fontSize: 14)),
                ),
              ],
            ),
          ),
      ],
      onSelected: (index) => actions[index].$3(),
      icon: child == null ? dots : null,
      child: child,
    );
  }
}
