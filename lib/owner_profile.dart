import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

// Older clients saved the feed label when only the photo changed.
String? profileName(String? value) {
  final name = value?.trim() ?? '';
  return name.isEmpty || name == 'Вы' ? null : name;
}

class OwnerAccount {
  OwnerAccount._(this.id, this.login, this.displayName, this.invitations);
  final bool invitations;
  final String id;
  final String login;
  final String? displayName;

  factory OwnerAccount.parse(Map raw) {
    final id = raw['id'];
    final login = raw['login'];
    if (raw['role'] != 'owner' ||
        id is! String ||
        !RegExp(
          r'^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$',
        ).hasMatch(id) ||
        login is! String ||
        login.trim().isEmpty) {
      throw const FormatException('Unknown account');
    }
    return OwnerAccount._(
      id,
      login,
      profileName(raw['displayName'] as String?),
      raw['invitations'] == true,
    );
  }
}

class OwnerProfile {
  OwnerProfile(this.prefs, this.origin) {
    final saved = prefs.getString(_accountKey);
    if (saved != null) {
      try {
        account = OwnerAccount.parse(jsonDecode(saved) as Map);
      } catch (_) {
        // Wait for a new authenticated response before using the profile.
      }
    }
  }

  final SharedPreferences prefs;
  final String origin;
  OwnerAccount? account;
  String get _accountKey => 'workspace.account.$origin';
  static const legacyOrigin = 'profile.legacyOrigin';

  // 0.1.16 kept one unscoped profile. Only the original connection inherits it.
  String _legacyKey(String key) =>
      (prefs.getString(legacyOrigin) ??
              prefs.getString('serverUrl') ??
              origin) ==
          origin
      ? key
      : 'legacy.$origin.$key';

  String key(String field) =>
      account == null ? _legacyKey(field) : '$origin.${account!.id}.$field';
  String get name =>
      profileName(prefs.getString(key('profile'))) ??
      account?.displayName ??
      '';
  String? get photo => prefs.getString(key('profile.photo'));
  bool get photoPending => prefs.containsKey(key('workspace.pending.profile'));

  // A save and the first authenticated refresh may arrive together. Do not
  // switch the active preference keys halfway through an avatar write.
  Future<void> _writes = Future.value();

  Future<void> save(Future<void> Function() write) {
    final result = _writes.then((_) => write());
    _writes = result.catchError((Object _) {});
    return result;
  }

  Future<void> bind(Map raw) => save(() async {
    final next = OwnerAccount.parse(raw);
    if (account != null && account!.id != next.id) {
      throw const FormatException('Account changed');
    }
    final legacyKeys = <String>[];
    if (account == null) {
      if (!prefs.containsKey(legacyOrigin)) {
        await _write(legacyOrigin, prefs.getString('serverUrl') ?? origin);
      }
      for (final field in [
        'profile',
        'profile.photo',
        'workspace.version.profile',
        'workspace.pending.profile',
      ]) {
        final legacy = _legacyKey(field);
        final value = prefs.getString(legacy);
        if (value != null) legacyKeys.add(legacy);
        if (value != null &&
            (field != 'profile' || profileName(value) != null)) {
          await _write('$origin.${next.id}.$field', value);
        }
      }
    }
    // Publish the binding last. If interrupted, the original keys still work.
    final encoded = jsonEncode(raw);
    if (prefs.getString(_accountKey) != encoded) {
      await _write(_accountKey, encoded);
    }
    account = next;
    for (final legacy in legacyKeys) {
      await prefs.remove(legacy);
    }
  });

  Future<void> _write(String key, String value) async {
    if (!await prefs.setString(key, value)) throw const FileSystemException();
  }
}
