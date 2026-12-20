import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:media_knowledge/updates.dart';

Map<String, dynamic> manifest(String version, {String? url}) => {
  'schemaVersion': 1,
  'version': version,
  'packages': {
    'android': {
      'url':
          url ??
          'https://github.com/ZeraiGR/media-knowledge-client/releases/download/v$version/app.apk',
      'sha256': 'a' * 64,
    },
  },
};

void main() {
  const source = 'https://github.com/ZeraiGR/media-knowledge-client/releases';
  for (final code in [403, 429]) {
    test(
      'Rate limit $code: resolve the public tag before downloading',
      () async {
        final requests = <String>[];
        final client = MockClient((request) async {
          requests.add(request.url.toString());
          if (request.url.host == 'api.github.com') {
            return http.Response(
              '{}',
              code,
              headers: {'x-ratelimit-remaining': '0'},
            );
          }
          if (request.url.toString() == '$source/latest') {
            expect(request.followRedirects, isFalse);
            return http.Response(
              '',
              302,
              headers: {'location': '$source/tag/v0.1.20'},
            );
          }
          return http.Response(jsonEncode(manifest('0.1.20')), 200);
        });
        expect(
          (await checkForUpdate(client, '0.1.19', 'android'))?.version,
          '0.1.20',
        );
        expect(requests, [
          releases,
          '$source/latest',
          '$source/download/v0.1.20/update-manifest.json',
        ]);
      },
    );
  }

  test('Unrelated 403 is an error without additional requests', () async {
    var calls = 0;
    final client = MockClient((request) async {
      calls++;
      return http.Response('{}', 403);
    });
    await expectLater(
      checkForUpdate(client, '0.1.19', 'android'),
      throwsFormatException,
    );
    expect(calls, 1);
  });

  test(
    'Reject an external redirect, prerelease and mismatched fallback manifest',
    () async {
      for (final location in [
        'https://example.org/tag/v0.1.20',
        '$source/tag/v0.1.20-beta.1',
        '$source/tag/v0.1.21',
      ]) {
        final client = MockClient((request) async {
          if (request.url.host == 'api.github.com') {
            return http.Response('{}', 429);
          }
          if (request.url.toString() == '$source/latest') {
            return http.Response('', 302, headers: {'location': location});
          }
          expect(
            request.url.toString(),
            '$source/download/v0.1.21/update-manifest.json',
          );
          return http.Response(jsonEncode(manifest('0.1.20')), 200);
        });
        await expectLater(
          checkForUpdate(client, '0.1.19', 'android'),
          throwsFormatException,
        );
      }
    },
  );

  test('Offers only a newer stable package for the current platform', () {
    expect(
      AppUpdate.parse(manifest('0.2.0'), '0.1.0', 'android')?.version,
      '0.2.0',
    );
    expect(AppUpdate.parse(manifest('0.1.0'), '0.1.0', 'android'), isNull);
    expect(AppUpdate.parse(manifest('0.0.9'), '0.1.0', 'android'), isNull);
    expect(
      AppUpdate.parse(manifest('0.2.0-beta.1'), '0.1.0', 'android'),
      isNull,
    );
    expect(AppUpdate.parse(manifest('0.2.0'), '0.1.0', 'ios'), isNull);
  });
  test('Rejects downloads outside the trusted release', () {
    for (final url in [
      'http://github.com/file',
      'https://evil.example/app.apk',
      'https://github.com/other/repo/app.apk',
    ]) {
      expect(
        () => AppUpdate.parse(manifest('0.2.0', url: url), '0.1.0', 'android'),
        throwsFormatException,
      );
    }
  });
  test('Missing first release is a normal state', () async {
    final client = MockClient((_) async => http.Response('{}', 404));
    expect(await checkForUpdate(client, '0.1.0', 'android'), isNull);
  });
  test('Rejects manifest with version different from release tag', () async {
    final client = MockClient(
      (request) async => request.url.host == 'api.github.com'
          ? http.Response(
              jsonEncode({
                'tag_name': 'v0.3.0',
                'assets': [
                  {
                    'name': 'update-manifest.json',
                    'browser_download_url':
                        'https://github.com/ZeraiGR/media-knowledge-client/releases/download/v0.3.0/update-manifest.json',
                  },
                ],
              }),
              200,
            )
          : http.Response(jsonEncode(manifest('0.2.0')), 200),
    );
    expect(checkForUpdate(client, '0.1.0', 'android'), throwsFormatException);
  });
}
