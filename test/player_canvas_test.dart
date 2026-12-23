import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/providers/player_motion_artwork_provider.dart';
import 'package:mornye/services/motion_artwork_folder.dart';
import 'package:mornye/services/playable_media.dart';
import 'package:mornye/services/spotify_sync_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a song has no motion cover until Spotify answers', () async {
    const id = '0123456789ABCDEFGHIJab';
    final root = await Directory.systemTemp.createTemp('canvas-');
    addTearDown(() => root.delete(recursive: true));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => root.path,
        );
    SharedPreferences.setMockInitialValues({'spotify_web_was_connected': true});
    final login = Completer<SpotifyWebSession?>();
    spotifySyncService.quietLogin = () => login.future;
    spotifyTrackIds['song.flac'] = id;
    addTearDown(() {
      spotifySyncService
        ..quietLogin = null
        ..disconnect();
      spotifyTrackIds.clear();
    });
    final container = ProviderContainer(
      overrides: [
        motionArtworkFolderProvider.overrideWithValue(
          MotionArtworkFolder(directory: () async => root),
        ),
        playerMotionArtworkProvider.overrideWith((ref, album) async => null),
      ],
    );
    addTearDown(container.dispose);
    final shown = container.listen(
      playerSongMotionArtworkProvider((
        album: 'Album',
        artist: 'Artist',
        source: 'song.flac',
        title: 'Song',
      )),
      (_, _) {},
    );
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 500 && !done(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }

    // Spotify is still signing in, yet the players drop the last clip.
    await until(() => shown.read().hasValue);
    expect(login.isCompleted, isFalse);
    expect(shown.read().isLoading, isFalse);
    expect(shown.read().value, isNull);

    final canvas = File('${root.path}/spotify_canvas/$id.mp4')
      ..createSync(recursive: true);
    login.complete(const SpotifyWebSession(token: 'test'));
    await until(() => shown.read().value != null);
    expect(shown.read().value?.source, canvas.uri.toString());
  });
}
