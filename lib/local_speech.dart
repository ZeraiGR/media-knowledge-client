import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path_provider/path_provider.dart';
import 'record_timeline.dart';

class LocalSpeech {
  static const _hash =
      '60ed5bc3dd14eea856493d334349b405782ddcaf0028d4b5df4088345fba2efe';
  static const _bytes = 147951465;
  static const _url =
      'https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/ggml-base.bin';
  static final _executable =
      '${File(Platform.resolvedExecutable).parent.path}/MediaSpeech';
  static final available =
      Platform.isMacOS &&
      supportedVersion(Platform.operatingSystemVersion) &&
      File(_executable).existsSync();

  static bool supportedVersion(String version) {
    final parts = RegExp(r'(\d+)\.(\d+)').firstMatch(version);
    if (parts == null) return false;
    final major = int.parse(parts[1]!);
    return major > 13 || major == 13 && int.parse(parts[2]!) >= 3;
  }

  LocalSpeech()
    : _worker = _executable,
      _directory = getApplicationSupportDirectory;

  @visibleForTesting
  LocalSpeech.forTest(this._worker, this._directory);

  final String _worker;
  final Future<Directory> Function() _directory;
  Process? _process;
  HttpClient? _client;
  bool _cancelled = false;
  bool get cancelled => _cancelled;

  void cancel() {
    _cancelled = true;
    _client?.close(force: true);
    _process?.kill();
  }

  void _check() {
    if (_cancelled) throw const FormatException();
  }

  Future<File> _weights(
    Future<bool> Function() confirm,
    void Function(double) progress,
  ) async {
    final dir = await _directory();
    final target = File('${dir.path}/whisper-base.bin');
    if (await target.exists() &&
        (await sha256.bind(target.openRead()).first).toString() == _hash) {
      return target;
    }
    _check();
    if (!await confirm()) {
      cancel();
      throw const FormatException();
    }
    _check();
    final temp = await dir.createTemp('speech-');
    try {
      final file = File('${temp.path}/download');
      _check();
      final client = _client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 20);
      final request = await client.getUrl(Uri.parse(_url));
      final response = await request.close().timeout(
        const Duration(seconds: 30),
      );
      if (response.statusCode != 200) throw const FormatException();
      var size = 0;
      final sink = file.openWrite();
      try {
        await sink.addStream(
          response.timeout(const Duration(seconds: 30)).map((block) {
            _check();
            size += block.length;
            if (size > _bytes) throw const FormatException();
            progress(size / _bytes);
            return block;
          }),
        );
      } finally {
        await sink.close();
      }
      if (size != _bytes ||
          (await sha256.bind(file.openRead()).first).toString() != _hash) {
        throw const FormatException();
      }
      _check();
      return await file.rename(target.path);
    } finally {
      _client?.close(force: true);
      await temp.delete(recursive: true);
    }
  }

  Future<List<Annotation>> run(
    String file,
    int duration,
    Future<bool> Function() confirm,
    void Function(double) download,
    void Function(double) progress,
  ) async {
    final weights = await _weights(confirm, download);
    _check();
    progress(0);
    final process = _process = await Process.start(_worker, [
      file,
      weights.path,
    ]);
    if (_cancelled) process.kill();
    try {
      final log = process.stderr.drain<void>();
      final result = await readCues(process.stdout, duration, progress);
      await log;
      final code = await process.exitCode;
      _check();
      if (code == 3 || code == 4) return [];
      if (code != 0) throw const FormatException();
      return result;
    } finally {
      process.kill();
      _process = null;
    }
  }

  static Future<List<Annotation>> readCues(
    Stream<List<int>> stream,
    int duration,
    void Function(double) progress,
  ) async {
    final result = <Annotation>[];
    await for (final line
        in stream.transform(utf8.decoder).transform(const LineSplitter())) {
      final event = jsonDecode(line);
      if (event is int) {
        progress((event / duration).clamp(0, 1));
      } else if (event is Map<String, dynamic> &&
          event['ms'] is int &&
          event['ms'] >= 0 &&
          event['ms'] < duration &&
          event['name'] is String &&
          (event['name'] as String).trim().isNotEmpty) {
        result.add(event);
      }
    }
    return result;
  }
}
