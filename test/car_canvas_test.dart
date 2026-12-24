import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/providers/player_motion_artwork_provider.dart';
import 'package:mornye/services/motion_artwork_folder.dart';
import 'package:mornye/services/music_player_runtime.dart';
import 'package:mornye/services/playable_media.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Runtime extends Fake implements MusicPlayerRuntime {
  _Runtime(this.items);

  final Stream<MediaItem?> items;

  @override
  Stream<MediaItem?> mediaItemEvents() => items;
}

const _ids = {
  'one.flac': '1111111111111111111111',
  'two.flac': '2222222222222222222222',
};

MediaItem _song(String source) => MediaItem(
  id: source,
  title: source,
  artist: 'Artist',
  extras: {'source': source},
);

void main() {
  testWidgets('the car follows the song while the phone is locked', (
    tester,
  ) async {
    final root = Directory.systemTemp.createTempSync('car-canvas-');
    addTearDown(() => root.deleteSync(recursive: true));
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => root.path,
    );
    SharedPreferences.setMockInitialValues({});
    final cache = Directory('${root.path}/spotify_canvas')..createSync();
    String clip(String source) =>
        File('${cache.path}/${_ids[source]}.mp4').uri.toString();
    for (final MapEntry(key: source, value: id) in _ids.entries) {
      File('${cache.path}/$id.mp4').writeAsStringSync('clip');
      spotifyTrackIds[source] = id;
    }
    addTearDown(spotifyTrackIds.clear);
    // CanvasCarScreen leaves this while the car shows it.
    final open = File('${cache.path}/car')..writeAsStringSync('$pid');
    final now = File('${cache.path}/now');
    final items = StreamController<MediaItem?>.broadcast();
    addTearDown(items.close);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          musicPlayerRuntimeProvider.overrideWithValue(_Runtime(items.stream)),
          motionArtworkFolderProvider.overrideWithValue(
            MotionArtworkFolder(directory: () async => root),
          ),
          playerMotionArtworkProvider.overrideWith((ref, album) async => null),
        ],
        child: Consumer(
          builder: (_, ref, _) {
            ref.listen(carCanvasProvider, (_, _) {});
            return const SizedBox();
          },
        ),
      ),
    );
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    addTearDown(() {
      for (final state in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
    });
    expect(tester.binding.framesEnabled, isFalse);

    Future<void> until(String? source) async {
      String shown() => now.existsSync() ? now.readAsStringSync() : '';
      final want = source == null ? '' : clip(source);
      for (var i = 0; i < 200 && shown() != want; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      expect(shown(), want);
    }

    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    items.add(_song('one.flac'));
    await until('one.flac');
    items.add(_song('two.flac'));
    await until('two.flac');

    // With the car's screen closed no song is looked up for it.
    open.deleteSync();
    items.add(_song('one.flac'));
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    expect(now.readAsStringSync(), clip('two.flac'));

    // Opening it again shows the song that plays now.
    open.writeAsStringSync('$pid');
    await until('one.flac');
    items.add(null);
    await until(null);
  });

  test('trimming keeps the Canvases played last', () async {
    final cache = await Directory.systemTemp.createTemp('canvas-trim-');
    addTearDown(() => cache.delete(recursive: true));
    File file(String name) => File('${cache.path}/$name');
    for (final (i, name) in ['old.mp4', 'mid.mp4', 'new.mp4', 'now'].indexed) {
      file(name)
        ..writeAsBytesSync(List.filled(10, 0))
        ..setLastModifiedSync(DateTime(2026, 1, 1 + i));
    }
    await trimCanvasCache(cache, maxBytes: 25);
    expect(file('old.mp4').existsSync(), isFalse);
    expect(file('mid.mp4').existsSync(), isTrue);
    expect(file('new.mp4').existsSync(), isTrue);
    expect(file('now').existsSync(), isTrue);
  });
}
