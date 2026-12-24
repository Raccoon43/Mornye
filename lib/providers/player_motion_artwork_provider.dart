import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:mornye/providers/download_history_provider.dart';
import 'package:mornye/providers/music_player_provider.dart';
import 'package:mornye/providers/settings_provider.dart';
import 'package:mornye/services/motion_artwork_folder.dart';
import 'package:mornye/services/motion_artwork_store.dart';
import 'package:mornye/services/network_stream_quality.dart';
import 'package:mornye/services/playable_media.dart';
import 'package:mornye/services/spotify_sync_service.dart';
import 'package:mornye/utils/logger.dart';
import 'package:mornye/utils/string_utils.dart';

typedef PlayerArtworkAlbum = ({String album, String artist});

final motionArtworkStoreProvider = Provider((ref) => MotionArtworkStore());

final motionArtworkFolderProvider = Provider((ref) => MotionArtworkFolder());

/// An album and the song, or one of its songs, whose folder may hold the
/// album's `cover.mp4`.
typedef PlayerArtworkSong = ({String album, String artist, String source});

/// A song for the players' artwork: its title also finds its Spotify Canvas.
typedef PlayerCanvasSong = ({
  String album,
  String artist,
  String source,
  String title,
});

/// Player and local album pages read artwork saved by downloads or re-enrich.
/// Opening either must never search extensions or download more artwork.
final playerMotionArtworkProvider = FutureProvider.autoDispose
    .family<MotionArtwork?, PlayerArtworkAlbum>((ref, album) async {
      if (!ref.watch(settingsProvider.select((s) => s.motionArtworkEnabled))) {
        return null;
      }
      if (album.album.trim().isEmpty || album.artist.trim().isEmpty) {
        return null;
      }
      return ref.watch(motionArtworkStoreProvider).find(album);
    });

/// The artwork for a song: a `cover.mp4` in its folder first, since that
/// one belongs to exactly this album and is the user's own file, then the
/// artwork saved for the album.
final songMotionArtworkProvider = FutureProvider.autoDispose
    .family<MotionArtwork?, PlayerArtworkSong>((ref, song) async {
      if (!ref.watch(settingsProvider.select((s) => s.motionArtworkEnabled))) {
        return null;
      }
      final (beside, saved) = await (
        ref.watch(motionArtworkFolderProvider).find(song.source),
        ref.watch(
          playerMotionArtworkProvider((
            album: song.album,
            artist: song.artist,
          )).future,
        ),
      ).wait;
      return beside ?? saved;
    });

/// What the phone has for a song: its saved motion cover or a Canvas saved
/// earlier, else the Spotify id to ask for one by.
final _savedSongMotionProvider = FutureProvider.autoDispose
    .family<({MotionArtwork? artwork, String? spotifyId}), PlayerCanvasSong>((
      ref,
      song,
    ) async {
      final saved = await ref.watch(
        songMotionArtworkProvider((
          album: song.album,
          artist: song.artist,
          source: song.source,
        )).future,
      );
      if (saved != null ||
          !ref.mounted ||
          song.source.isEmpty ||
          !ref.read(settingsProvider).motionArtworkEnabled) {
        return (artwork: saved, spotifyId: null);
      }
      var id = spotifyTrackIds[song.source];
      if (id == null) {
        final remembered = (await _canvasIds())[song.source];
        if (remembered is String && isSpotifyTrackId(remembered)) {
          id = remembered;
        }
      }
      if (id == null && ref.mounted) {
        // Songs from the library or a restored queue: the download's id.
        final item = await ref
            .read(downloadHistoryProvider.notifier)
            .getByFilePathAsync(song.source);
        if (isSpotifyTrackId(item?.spotifyId)) id = item!.spotifyId;
      }
      // A Canvas saved earlier plays with no Spotify sign-in or network.
      if (id != null) {
        final file = File('${(await _canvasCache()).path}/$id.mp4');
        if (await file.exists()) {
          unawaited(_playedNow(file));
          return (artwork: MotionArtwork(file.uri.toString()), spotifyId: id);
        }
      }
      return (artwork: null, spotifyId: id);
    });

/// The Canvas of a song with nothing saved, fetched while Spotify is
/// connected. Takes seconds.
final _spotifyCanvasProvider = FutureProvider.autoDispose
    .family<MotionArtwork?, PlayerCanvasSong>((ref, song) async {
      final saved = await ref.watch(_savedSongMotionProvider(song).future);
      if (saved.artwork != null ||
          !ref.mounted ||
          !ref.read(settingsProvider).motionArtworkEnabled) {
        return null;
      }
      final wifiOnly = ref.watch(
        settingsProvider.select((s) => s.canvasWifiOnly),
      );
      if (wifiOnly && await onMobileData()) return null;
      if (!ref.mounted) return null;
      var id = saved.spotifyId;
      final connected = await spotifySyncService.ensureConnected();
      if (!ref.mounted) return null;
      if (!connected) {
        // A song already playing when the user connects Spotify looks again.
        void retry() => ref.invalidateSelf();
        spotifySyncService.connection.addListener(retry);
        ref.onDispose(
          () => spotifySyncService.connection.removeListener(retry),
        );
        return null;
      }
      // Songs downloaded from other sources: Spotify search by title.
      if (id == null && song.title.isNotEmpty && song.artist.isNotEmpty) {
        await Future<void>.delayed(const Duration(seconds: 1));
        if (!ref.mounted) return null;
        id = await spotifySyncService.findTrackId(song.title, song.artist);
        if (id != null && song.source.isNotEmpty) {
          unawaited(_rememberCanvasId(song.source, id));
        }
      }
      if (id == null || !ref.mounted) return null;
      // Songs skipped past quickly never ask Spotify.
      await Future<void>.delayed(const Duration(seconds: 1));
      if (!ref.mounted) return null;
      final cache = await _canvasCache();
      final file = await spotifySyncService.canvasFile(id, cache);
      if (file == null) return null;
      unawaited(trimCanvasCache(cache));
      if (!ref.mounted) return null;
      // Song rows show the motion badge for Canvases already saved.
      ref.invalidate(songHasMotionArtworkProvider);
      return MotionArtwork(file);
    });

/// The mini and full player's artwork: the song's saved motion cover, else
/// its Spotify Canvas. Both players watch this same provider so they share
/// one decoder.
///
/// They keep the last song's clip until this answers, so a song whose
/// Canvas is still being fetched already answers that it has none. Looking
/// again keeps the known answer, so the players do not rebuild for it.
final playerSongMotionArtworkProvider = Provider.autoDispose
    .family<AsyncValue<MotionArtwork?>, PlayerCanvasSong>((ref, song) {
      final saved = ref.watch(_savedSongMotionProvider(song));
      final known = saved.value;
      if (known == null) {
        return saved.isLoading && !saved.hasError
            ? const AsyncLoading()
            : const AsyncData(null);
      }
      return AsyncData(
        known.artwork ?? ref.watch(_spotifyCanvasProvider(song)).value,
      );
    });

/// The up-next song's artwork, readied while the current song plays so a
/// skip shows it at once. Its Canvas is fetched early on Wi-Fi only: a song
/// that is then skipped must not cost mobile data.
final nextSongMotionArtworkProvider = FutureProvider.autoDispose
    .family<MotionArtwork?, PlayerCanvasSong>((ref, song) async {
      final saved = await ref.watch(_savedSongMotionProvider(song).future);
      if (saved.artwork != null || !ref.mounted) return saved.artwork;
      if (await onMobileData() || !ref.mounted) return null;
      return ref.watch(_spotifyCanvasProvider(song).future);
    });

Future<void> _playedNow(File canvas) async {
  try {
    await canvas.setLastModified(DateTime.now());
  } on FileSystemException {
    // Only the order Canvases are trimmed in depends on it.
  }
}

/// Deletes the Canvases played longest ago once all of them take more than
/// [maxBytes].
@visibleForTesting
Future<void> trimCanvasCache(
  Directory cache, {
  int maxBytes = 300 << 20,
}) async {
  try {
    final clips = <(File, FileStat)>[
      await for (final entry in cache.list())
        if (entry is File && entry.path.endsWith('.mp4'))
          (entry, await entry.stat()),
    ]..sort((a, b) => b.$2.modified.compareTo(a.$2.modified));
    var total = 0;
    for (final (file, stat) in clips) {
      total += stat.size;
      if (total > maxBytes) await file.delete();
    }
  } on FileSystemException catch (error) {
    AppLogger('CanvasCache').w('Trim failed: $error');
  }
}

Future<Directory> _canvasCache() async =>
    Directory('${(await getTemporaryDirectory()).path}/spotify_canvas');

const _canvasIdsKey = 'spotify_canvas_ids';

/// Spotify ids found by title search, by song source, so a saved Canvas
/// plays after a restart without searching (or signing in) again.
Future<Map<String, Object?>> _canvasIds() async {
  final raw = (await SharedPreferences.getInstance()).getString(_canvasIdsKey);
  if (raw == null) return {};
  try {
    final ids = jsonDecode(raw);
    return ids is Map<String, Object?> ? ids : {};
  } on FormatException {
    return {};
  }
}

Future<void> _rememberCanvasId(String source, String id) async {
  final ids = await _canvasIds()
    ..[source] = id;
  // shortcut: forgets the oldest past 2000 songs; use a table if more matter.
  while (ids.length > 2000) {
    ids.remove(ids.keys.first);
  }
  await (await SharedPreferences.getInstance()).setString(
    _canvasIdsKey,
    jsonEncode(ids),
  );
}

/// Keeps Android Auto's parked-only Canvas screen on the playing song while
/// that screen is open.
///
/// Riverpod refreshes providers with the app's frames, and those stop while
/// the phone is locked or shows another app, as on most drives. So this
/// listens to the player itself and awaits the lookup.
final carCanvasProvider = Provider<void>((ref) {
  PlayerCanvasSong? playing;
  ProviderSubscription<Object?>? held;
  var turn = 0;
  var looking = false;

  Future<void> show() async {
    final mine = ++turn;
    looking = false;
    held?.close();
    held = null;
    if (!await _carCanvasOpen() || mine != turn) return;
    // Nothing while looking, so the last song's clip stops.
    writeCarMotionArtwork(null);
    final song = playing;
    if (song == null) return;
    held = ref.listen(_songMotionProvider(song), (_, _) {});
    looking = true;
    try {
      final artwork = await ref.read(_songMotionProvider(song).future);
      if (mine == turn) writeCarMotionArtwork(artwork?.source);
    } catch (error) {
      if (mine == turn) AppLogger('CarCanvas').w('Lookup failed: $error');
    } finally {
      if (mine == turn) looking = false;
    }
  }

  final songs = ref.watch(musicPlayerRuntimeProvider).mediaItemEvents().listen((
    item,
  ) {
    final song = item == null
        ? null
        : (
            album: item.album ?? '',
            artist: item.artist ?? '',
            source: item.extras?['source']?.toString() ?? '',
            title: item.title,
          );
    if (song == playing) return;
    playing = song;
    unawaited(show());
  });
  // The car opens or closes its screen, or the user connects Spotify.
  StreamSubscription<Object?>? screen;
  unawaited(() async {
    try {
      final dir = await _canvasCache();
      await dir.create(recursive: true);
      if (!ref.mounted) return;
      screen = dir
          .watch()
          .where((event) => event.path.endsWith('/$_carOpenFile'))
          .listen((_) => unawaited(show()), onError: (_) {});
    } on FileSystemException {
      // The next song looks for the car's screen anyway.
    }
  }());
  // A lookup that signed in by itself goes on.
  void again() {
    if (!looking) unawaited(show());
  }

  spotifySyncService.connection.addListener(again);
  ref.onDispose(() {
    turn++;
    held?.close();
    unawaited(songs.cancel());
    unawaited(screen?.cancel());
    spotifySyncService.connection.removeListener(again);
  });
});

/// [song]'s artwork once every lookup is done.
final _songMotionProvider = FutureProvider.autoDispose
    .family<MotionArtwork?, PlayerCanvasSong>((ref, song) async {
      final saved = await ref.watch(_savedSongMotionProvider(song).future);
      if (saved.artwork != null || !ref.mounted) return saved.artwork;
      return ref.watch(_spotifyCanvasProvider(song).future);
    });

const _carOpenFile = 'car';

/// CanvasCarScreen leaves its process id here while it is open, so a file
/// left behind by a killed app does not count.
Future<bool> _carCanvasOpen() async {
  try {
    final open = File('${(await _canvasCache()).path}/$_carOpenFile');
    return (await open.readAsString()).trim() == '$pid';
  } on FileSystemException {
    return false;
  }
}

Future<void> _carWrite = Future.value();

/// Hands CanvasCarScreen the source through `spotify_canvas/now`; empty
/// stops the car's video.
void writeCarMotionArtwork(String? source) {
  _carWrite = _carWrite.then((_) async {
    try {
      final dir = await _canvasCache();
      await dir.create(recursive: true);
      final next = File('${dir.path}/now.tmp');
      await next.writeAsString(source ?? '');
      await next.rename('${dir.path}/now');
    } catch (error) {
      AppLogger('CarMotionArtwork').w('Write failed: $error');
    }
  });
}

/// A song row's motion badge: its album's saved animated cover, or a
/// Spotify Canvas saved from playing it. Never asks Spotify or extensions.
final songHasMotionArtworkProvider = FutureProvider.autoDispose
    .family<bool, ({String album, String artist, String? spotifyId})>((
      ref,
      song,
    ) async {
      if (!ref.watch(settingsProvider.select((s) => s.motionArtworkEnabled))) {
        return false;
      }
      final id = song.spotifyId;
      if (isSpotifyTrackId(id) &&
          await File('${(await _canvasCache()).path}/$id.mp4').exists()) {
        return true;
      }
      final album = await ref.watch(
        playerMotionArtworkProvider((
          album: song.album,
          artist: song.artist,
        )).future,
      );
      return album != null;
    });

/// Optional video is kept outside audio tags, after the metadata write succeeds.
Future<void> saveReEnrichedMotionArtwork(
  ProviderContainer container, {
  required Map<String, dynamic> metadata,
  required String albumName,
  required String artistName,
}) async {
  final source = normalizeRemoteHttpUrl(metadata['header_video']?.toString());
  if (source == null) return;
  final album = (
    album:
        normalizeOptionalString(metadata['album_name']?.toString()) ??
        albumName,
    artist:
        normalizeOptionalString(metadata['artist_name']?.toString()) ??
        artistName,
  );
  try {
    final artwork = await container
        .read(motionArtworkStoreProvider)
        .save(album, resolveSource: () async => source);
    if (artwork != null) {
      container.invalidate(playerMotionArtworkProvider(album));
    }
  } catch (error) {
    final log = AppLogger('ReEnrichMotionArtwork');
    log.w('Optional artwork save failed: $error');
  }
}
