import 'dart:io';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

enum VideoPreview { cover, strip }

final _pending = <String, Future<File?>>{};

Future<File?> videoPreview(
  String id,
  VideoPreview kind,
  Future<String?> Function() source,
) {
  if ((!Platform.isAndroid && !Platform.isMacOS) ||
      !RegExp(r'^[a-f0-9]{32}$').hasMatch(id)) {
    return Future.value();
  }
  final key = '${kind.name}-$id.jpg';
  return _pending.putIfAbsent(key, () async {
    try {
      final dir = await getApplicationCacheDirectory();
      final file = File('${dir.path}/$key');
      if (await file.exists() && await file.length() > 0) return file;
      final path = await source();
      if (path == null) return null;
      final bytes = await const MethodChannel('media_knowledge/cover')
          .invokeMethod<Uint8List>(
            kind == VideoPreview.cover ? 'preview' : 'strip',
            path,
          );
      if (bytes == null || bytes.isEmpty) return null;
      final temp = File('${file.path}.part');
      await temp.writeAsBytes(bytes);
      return await temp.rename(file.path);
    } catch (_) {
      // Offline playback, unsupported codecs and cache errors must not block editing.
      return null;
    } finally {
      _pending.remove(key);
    }
  });
}
