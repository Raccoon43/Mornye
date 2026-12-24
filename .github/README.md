# Mornye, Raccoon43's version

An unofficial Android version of [Mornye](https://github.com/mornyeapp/Mornye), the open-source music app built with Flutter and Rust. It keeps everything in the original and adds extras for the car, Spotify Canvas, streaming and lyrics.

**[Download the latest build](https://github.com/Raccoon43/Mornye/releases)** for arm64 phones with Android 7 or newer. It is based on Mornye 5.5.5.

<p align="center">
  <img src="pictures/canvas.png" width="30%" alt="A song's Canvas filling the player">
  <img src="pictures/player.png" width="30%" alt="The player with a song's cover">
  <img src="pictures/lyrics.png" width="30%" alt="Lyrics that follow the song">
</p>

A Canvas in the player, a normal cover, and lyrics that follow the song. The song shown is made up; a real Canvas is a moving video.

## What this version adds

### Android Auto
- Shuffle at the top of every album, artist, Loved and playlist
- A repeat button, and the current lyric line under the song's title
- A Canvas screen that plays the song's video, only while the car is parked

### Spotify Canvas
- Shows a song's Spotify Canvas as its moving cover, in the full player and the mini player
- Finds the Canvas of songs from other sources by title and artist
- Keeps each Canvas on the phone, so it plays again without a connection

### Streaming
- **Play now** plays a song from search without adding it to your library
- **Save stream** keeps the song you are streaming

### Lyrics
- Writes down the words of songs that have no lyrics, using AI
- Times plain lyrics to the music, word by word
- Adds Groq to the AI providers

### Library and sound
- Copies your Spotify playlists into the library, or imports them from a file
- Looks up animated album covers and marks the albums and songs that have one
- Can show the whole cover in the player instead of cropping it
- Headphone correction from AutoEq in the equalizer

## Good to know

- **Installing:** this version is signed with a different key, so it cannot be installed over the original app. Make a backup in the app, uninstall the original, then install this one and restore.
- **Spotify features:** Canvas and playlist copying use the private interface of Spotify's web player, which Spotify does not allow for other apps. They may stop working at any time and could put your Spotify account at risk. Both stay off until you sign in.
- **Builds:** every release here is a pre-release for Android. There are no iPhone or computer builds of this version.
- **Problems:** please do not report problems with this version to the original project.

## Everything else

The [original README](../README.md) covers the rest of the app and how to build it. All credit for Mornye goes to its author and contributors. This version has the same license, [LGPL-3.0](../LICENSE), and is not affiliated with the original project, Spotify, Google or AutoEq.
