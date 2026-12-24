import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mornye/constants/app_info.dart';
import 'package:mornye/services/update_checker.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, Object?> _build(String tag) => {
  'tag_name': tag,
  'prerelease': true,
  'body': 'Notes for $tag',
  'html_url': 'https://github.com/release/$tag',
  'assets': [
    {
      'name': 'Mornye-${tag.substring(1)}-arm64.apk',
      'browser_download_url': 'https://github.com/release/$tag/arm64.apk',
      'digest': 'sha256:${'a' * 64}',
    },
  ],
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    root = Directory.systemTemp.createTempSync('fork-update-');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => root.path,
        );
  });
  tearDown(() => root.deleteSync(recursive: true));

  Future<UpdateInfo?> check(
    List<String> tags, {
    String? installed = '5.5.5-194',
    void Function(Uri uri)? onRequest,
  }) => UpdateChecker(
    installedVersion: installed,
    isAndroid: true,
    supportedAbis: const ['arm64-v8a'],
    client: MockClient((request) async {
      onRequest?.call(request.url);
      return http.Response(jsonEncode([for (final t in tags) _build(t)]), 200);
    }),
  ).checkForUpdate();

  test(
    'offers a newer build of the same version, though a pre-release',
    () async {
      Uri? asked;
      final update = await check([
        'v5.5.5-195',
        'v5.5.5-194',
      ], onRequest: (uri) => asked = uri);
      expect(asked?.path, contains(AppInfo.androidUpdateRepo));
      expect(update?.version, '5.5.5-195');
      expect(update?.apkDownloadUrl, endsWith('v5.5.5-195/arm64.apk'));
      // The original app's forced update never applies to these builds.
      expect(update?.releasesBehind, 0);
    },
  );

  test('compares builds as numbers and versions first', () async {
    expect(await check(['v5.5.5-194']), isNull);
    expect(await check(['v5.5.5-99']), isNull);
    expect((await check(['v5.5.5-1000']))?.version, '5.5.5-1000');
    expect((await check(['v5.6.0-12']))?.version, '5.6.0-12');
    expect(await check(['v5.4.0-999']), isNull);
  });

  test('skips test builds', () async {
    final update = await check(['v5.9.0-300-test', 'v5.5.5-195']);
    expect(update?.version, '5.5.5-195');
  });

  test('the installed build defaults to this one', () async {
    final own = 'v${AppInfo.version}-${AppInfo.buildNumber}';
    expect(await check([own], installed: null), isNull);
  });

  test('the shown version and build match pubspec.yaml', () {
    expect(
      File('pubspec.yaml').readAsStringSync(),
      contains('\nversion: ${AppInfo.version}+${AppInfo.buildNumber}\n'),
    );
  });
}
