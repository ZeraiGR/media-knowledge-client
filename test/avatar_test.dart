import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_knowledge/chat_forms.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('media_knowledge/video');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory dir;
  String? selected;
  setUp(() async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    dir = await Directory.systemTemp.createTemp('avatar-test-');
    selected = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'pickAvatar');
      return selected;
    });
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
    await dir.delete(recursive: true);
  });

  test(
    'decode the frame before releasing its descriptor and remove the copy',
    () async {
      final recorder = ui.PictureRecorder();
      ui.Canvas(
        recorder,
      ).drawColor(const ui.Color(0xffcc8033), ui.BlendMode.src);
      final picture = recorder.endRecording();
      final source = await picture.toImage(1024, 768);
      picture.dispose();
      final png = await source.toByteData(format: ui.ImageByteFormat.png);
      source.dispose();
      final copy = File('${dir.path}/avatar.tmp');
      selected = copy.path;
      for (var i = 0; i < 3; i++) {
        await copy.writeAsBytes(Uint8List.sublistView(png!));
        final bytes = await pickAvatar();
        expect(await copy.exists(), isFalse);
        final codec = await ui.instantiateImageCodec(bytes!);
        final frame = await codec.getNextFrame();
        expect((frame.image.width, frame.image.height), (256, 192));
        frame.image.dispose();
        codec.dispose();
      }
    },
  );

  test(
    'cancel returns no replacement, unreadable input leaves no copy',
    () async {
      expect(await pickAvatar(), isNull);
      final copy = await File(
        '${dir.path}/invalid.tmp',
      ).writeAsString('not a photo');
      selected = copy.path;
      await expectLater(pickAvatar(), throwsA(isA<Exception>()));
      expect(await copy.exists(), isFalse);
    },
  );
}
