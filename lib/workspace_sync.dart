import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;
import 'record_tabs.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'library_api.dart';
import 'owner_profile.dart';
import 'video_previews.dart';

const _lists = ['folders', 'chatPins', 'chatOrder', 'record.tabs.v1'];
final _id = RegExp(r'^[a-f0-9]{32}$');

class WorkspaceSync {
  WorkspaceSync(this.api, this.prefs, {this.onChanged})
    : profile = OwnerProfile(prefs, api.origin.origin) {
    api.accountId = profile.account?.id;
  }
  final OwnerProfile profile;
  final LibraryApi api;
  final SharedPreferences prefs;
  final VoidCallback? onChanged;
  String get _baseKey => 'workspace.base.${api.origin.origin}';
  int? _revision;
  Map<String, String> _images = {};
  bool _busy = false;
  Future<void>? _syncingPhotos;
  final _missingPhotos = <String>{};
  final _sharing = <String>{};
  final _cached = <String, File>{};
  bool _indexed = false;
  bool _checkingCovers = false;
  bool _closed = false;

  void close() => _closed = true;
  String? coverVersion(String id) => _images['cover-$id'];

  Map<String, Object> _local() => {
    if (profileName(prefs.getString(profile.key('profile')))
        case final String name)
      'profile': name,
    for (final key in _lists)
      if (prefs.getStringList(key) case final List<String> list)
        key: key.startsWith('chat')
            ? list.where(_id.hasMatch).toSet().toList()
            : list,
  };

  // A device without a baseline imports only fields that are still unset.
  // Concurrent additions survive, and an unchanged item cannot undo a deletion.
  Map<String, Object> _merge(
    Map base,
    Map<String, Object> local,
    Map remote,
    bool first,
  ) {
    final patch = <String, Object>{};
    for (final key in local.keys) {
      final value = local[key]!;
      if (jsonEncode(value) == jsonEncode(remote[key]) ||
          jsonEncode(value) == jsonEncode(base[key])) {
        continue;
      }
      if (remote[key] == null ||
          jsonEncode(remote[key]) == jsonEncode(base[key])) {
        patch[key] = value;
      } else if (!first &&
          (key == 'folders' || key == 'chatPins' || key == 'chatOrder')) {
        final before = Set<String>.from(base[key] ?? []);
        final here = (value as List<String>);
        final there = List<String>.from(remote[key]);
        final kept = there.where(before.contains).toList();
        final reordered = !listEquals(
          kept,
          before.where(there.contains).toList(),
        );
        final primary = reordered ? there : here;
        final secondary = reordered ? here : there;
        final merged = [
          for (final s in primary)
            if (!before.contains(s) || secondary.contains(s)) s,
          for (final s in secondary)
            if (!before.contains(s) && !primary.contains(s)) s,
        ];
        if (!listEquals(there, merged)) patch[key] = merged;
      }
    }
    return patch;
  }

  Future<void> refresh(Iterable<String> chatIds) async {
    if (_busy || _closed) return;
    _busy = true;
    try {
      final response = await api.workspace(since: _revision);
      if (_closed) return;
      if (response.containsKey('account')) {
        await profile.bind(response['account'] as Map);
        if (_closed) return;
        api.accountId = profile.account!.id;
      }
      final saved = prefs.getString(_baseKey);
      final base = saved == null
          ? <String, dynamic>{}
          : jsonDecode(saved) as Map<String, dynamic>;
      final remote = Map<String, dynamic>.from(response['settings'] ?? base);
      if (profileName(remote['profile'] as String?) == null) {
        remote.remove('profile');
        base.remove('profile');
      }
      var revision = response['revision'] as int;
      final images = Map<String, String>.from(response['images'] ?? _images);
      final snapshot = _local();
      final patch = _merge(base, snapshot, remote, saved == null);
      if (patch.isNotEmpty) {
        final ack = await api.workspace(
          data: {'revision': revision, 'settings': patch},
        );
        revision = ack['revision'] as int;
        remote.addAll(patch);
      }
      if (_closed) return;
      var changed = !mapEquals(images, _images) || _revision == null;
      for (final key in ['profile', ..._lists]) {
        final value = remote[key];
        if (value == null ||
            jsonEncode(value) == jsonEncode(snapshot[key]) ||
            jsonEncode(_local()[key]) != jsonEncode(snapshot[key])) {
          continue;
        }
        final ok = key == 'profile'
            ? await prefs.setString(profile.key(key), value as String)
            : await prefs.setStringList(key, List<String>.from(value));
        if (!ok) throw const FileSystemException();
        if (key == 'record.tabs.v1') RecordTabs.changes(prefs).value++;
        changed = true;
      }
      final next = jsonEncode(remote);
      if (next != saved && !await prefs.setString(_baseKey, next)) {
        throw const FileSystemException();
      }
      _revision = revision;
      _images = images;
      if (changed && !_closed) onChanged?.call();
      if (!_closed) {
        _syncingPhotos ??= _photos(
          chatIds.where(_id.hasMatch).toList(),
        ).whenComplete(() => _syncingPhotos = null);
      }
    } catch (_) {
      // A stale revision, older API or offline device retries on the next poll.
    } finally {
      _busy = false;
    }
  }

  String _photoKey(String type, String slot) {
    final key = 'workspace.$type.$slot';
    return slot == 'profile' ? profile.key(key) : key;
  }

  Future<void> markPhoto(String slot) async {
    if (!await prefs.setString(
      _photoKey('pending', slot),
      DateTime.now().microsecondsSinceEpoch.toString(),
    )) {
      throw const FileSystemException();
    }
  }

  Future<void> _photos(List<String> chats) async {
    for (final slot in ['profile', for (final id in chats) 'chat-$id']) {
      if (_closed) return;
      try {
        await _photo(slot);
      } catch (_) {
        // A single missing or unavailable image must not block other slots.
      }
    }
  }

  Future<void> get photosReady => _syncingPhotos ?? Future.value();

  Future<void> _photo(String slot) async {
    final profile = slot == 'profile';
    final versionKey = _photoKey('version', slot);
    final pendingKey = _photoKey('pending', slot);
    final photoKey = this.profile.key('profile.photo');
    final pending = prefs.getString(pendingKey);
    final local = prefs.getString(versionKey);
    final remote = _images[slot];
    if (pending == null && remote == null && _missingPhotos.contains(slot)) {
      return;
    }
    if (pending == null &&
        local != null &&
        local == remote &&
        profile &&
        (local == 'removed' || prefs.containsKey(photoKey))) {
      return;
    }
    final file = profile
        ? null
        : File(
            '${(await getApplicationSupportDirectory()).path}/avatar-${slot.substring(5)}.png',
          );
    final initialPhoto = profile ? prefs.getString(photoKey) : null;
    bool stale() =>
        _closed ||
        pending != prefs.getString(pendingKey) ||
        (profile && initialPhoto != prefs.getString(photoKey));
    if (stale()) return;
    if (pending == null &&
        local != null &&
        local == remote &&
        file != null &&
        await file.exists()) {
      return;
    }
    if (pending != null || remote == null) {
      Uint8List? bytes;
      if (profile) {
        if (initialPhoto != null) bytes = base64Decode(initialPhoto);
      } else if (await file!.exists() && await file.length() <= 1 << 20) {
        bytes = await file.readAsBytes();
      }
      if (bytes == null && (pending == null || !profile)) {
        _missingPhotos.add(slot);
        return;
      }
      if (stale()) return;
      final version = await _upload(slot, bytes, remote);
      if (stale()) return;
      _images[slot] = version;
      if (await prefs.setString(versionKey, version) &&
          !stale() &&
          pending != null) {
        await prefs.remove(pendingKey);
      }
    } else {
      final bytes = remote == 'removed' ? null : await _download(slot, remote);
      if (stale()) return;
      if (profile) {
        final ok = bytes == null
            ? await prefs.remove(photoKey)
            : await prefs.setString(photoKey, base64Encode(bytes));
        if (!ok) return;
      } else {
        final temp = File('${file!.path}.sync');
        await temp.writeAsBytes(bytes!);
        if (stale()) return;
        await temp.rename(file.path);
        await FileImage(file).evict();
      }
      if (_closed || pending != prefs.getString(pendingKey)) return;
      await prefs.setString(versionKey, remote);
      if (!_closed) onChanged?.call();
    }
  }

  Future<File?> cover(String id, Future<String?> Function() source) async {
    if (!_id.hasMatch(id)) return null;
    final slot = 'cover-$id';
    final version = _images[slot];
    if (version != null) {
      try {
        final dir = await getApplicationCacheDirectory();
        final file = File('${dir.path}/$slot.jpg');
        if (await file.exists() && await file.length() > 0) return file;
        final bytes = await _download(slot, version);
        final temp = File('${file.path}.sync');
        await temp.writeAsBytes(bytes);
        return await temp.rename(file.path);
      } catch (_) {
        // Fall back to the device decoder.
      }
    }
    final result = await videoPreview(id, VideoPreview.cover, source);
    if (version == null && result != null && _revision != null && !_closed) {
      unawaited(_shareCover(slot, result));
    }
    return result;
  }

  // Import previously generated previews without opening each chat or
  // fetching old videos. Never publish files outside the current feed.
  Future<void> shareCachedCovers(Iterable<String> ids) async {
    if (_checkingCovers || _revision == null || _closed) return;
    _checkingCovers = true;
    try {
      final allowed = ids.where(_id.hasMatch).map((id) => 'cover-$id').toSet();
      if (allowed.isEmpty) return;
      if (!_indexed) {
        final dir = await getApplicationCacheDirectory();
        await for (final entry in dir.list(followLinks: false)) {
          if (entry is! File) continue;
          final name = entry.uri.pathSegments.last;
          if (!name.endsWith('.jpg')) continue;
          final slot = name.substring(0, name.length - 4);
          if (allowed.contains(slot) && !_images.containsKey(slot)) {
            _cached[slot] = entry;
          }
        }
        _indexed = true;
      }
      for (final slot in _cached.keys.toList()) {
        if (_closed) return;
        if (!allowed.contains(slot) || _images.containsKey(slot)) {
          _cached.remove(slot);
          continue;
        }
        await _shareCover(slot, _cached[slot]!);
      }
    } catch (_) {
      // A cache directory may not exist on a new installation.
    } finally {
      _checkingCovers = false;
    }
  }

  Future<void> _shareCover(String slot, File file) async {
    if (!_sharing.add(slot)) return;
    try {
      if (await file.length() <= 1 << 20) {
        _images[slot] = await _upload(slot, await file.readAsBytes(), null);
      }
      _cached.remove(slot);
    } catch (_) {
      _cached[slot] = file;
    } finally {
      _sharing.remove(slot);
    }
  }

  Future<String> _upload(
    String slot,
    Uint8List? bytes,
    String? previous,
  ) async {
    final data = <String, Object>{
      'previous': previous ?? '',
      'bytes': bytes?.length ?? 0,
    };
    var version = 'removed';
    if (bytes != null) {
      if (bytes.isEmpty || bytes.length > 1 << 20) {
        throw const FormatException();
      }
      final signed = await api.workspace(slot: slot, data: data);
      final req = http.Request('PUT', _imageUri(signed, slot))
        ..followRedirects = false
        ..headers['Content-Type'] = _type(slot)
        ..bodyBytes = bytes;
      final res = await api.client
          .send(req)
          .timeout(const Duration(seconds: 15));
      await res.stream.drain<void>().timeout(const Duration(seconds: 5));
      version = res.headers['x-amz-version-id'] ?? '';
      if (res.statusCode != 200 ||
          version.isEmpty ||
          version == 'removed' ||
          version == 'null') {
        throw const FormatException();
      }
    }
    await api.workspace(slot: slot, data: {...data, 'version': version});
    return version;
  }

  String _type(String slot) =>
      slot.startsWith('cover-') ? 'image/jpeg' : 'image/png';

  Uri _imageUri(Map signed, String slot) {
    final uri = Uri.parse(signed['url'] as String);
    final ext = slot.startsWith('cover-') ? 'jpg' : 'png';
    if (uri.scheme != 'https' ||
        uri.host != 'storage.yandexcloud.net' ||
        uri.port != 443 ||
        uri.userInfo.isNotEmpty ||
        uri.hasFragment ||
        !RegExp(
          r'^/[a-z0-9.-]+/videos/workspace/[a-f0-9]{64}/[^/]+$',
        ).hasMatch(uri.path) ||
        uri.pathSegments.last != '$slot.$ext' ||
        !RegExp(
          r'^[a-f0-9]{64}$',
        ).hasMatch(uri.queryParameters['X-Amz-Signature'] ?? '')) {
      throw const FormatException();
    }
    return uri;
  }

  Future<Uint8List> _download(String slot, String version) async {
    final signed = await api.workspace(slot: slot);
    final uri = _imageUri(signed, slot);
    if (signed['version'] != version ||
        uri.queryParameters['versionId'] != version) {
      throw const FormatException();
    }
    final req = http.Request('GET', uri)..followRedirects = false;
    final res = await api.client.send(req).timeout(const Duration(seconds: 15));
    final data = BytesBuilder(copy: false);
    await for (final chunk in res.stream.timeout(const Duration(seconds: 10))) {
      if (res.statusCode != 200 ||
          res.headers['content-type'] != _type(slot) ||
          data.length + chunk.length > 1 << 20) {
        throw const FormatException();
      }
      data.add(chunk);
    }
    if (data.isEmpty) throw const FormatException();
    return data.takeBytes();
  }
}
