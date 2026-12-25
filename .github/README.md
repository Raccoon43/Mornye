# Mornye, Raccoon43's version

An unofficial Android version of [Mornye](https://github.com/mornyeapp/Mornye), the open-source music app built with Flutter and Rust. It keeps everything in the original and adds extras for the car, Spotify Canvas, streaming and lyrics.

**[Download the latest release](https://github.com/Raccoon43/Mornye/releases/latest)** for arm64 phones with Android 7 or newer. It is based on Mornye 5.6.0.

<p align="center">
  <img src="pictures/canvas.png" width="23%" alt="A song's Canvas filling the player">
  <img src="pictures/player.png" width="23%" alt="The player with a song's cover">
  <img src="pictures/lyrics.png" width="23%" alt="Lyrics that follow the song">
  <img src="pictures/ai.png" width="23%" alt="The AI Translation page with a Continue with ChatGPT row">
</p>

A Canvas in the player, a normal cover, lyrics that follow the song, and signing in to ChatGPT for AI lyrics. The song shown is made up; a real Canvas is a moving video.

## What this version adds

### Android Auto
- Shuffle at the top of every album, artist, Loved and playlist
- A repeat button, and the current lyric line under the song's title
- A Canvas screen that plays the song's video, only while the car is parked

### Spotify Canvas
- Shows a song's Spotify Canvas as its moving cover, in the full player and the mini player
- Finds the Canvas of songs from other sources by title and artist
- Keeps Canvases on the phone, so they play again without a connection. Together they stay under 300 MB; the oldest go first
- Can wait for Wi-Fi before it downloads a Canvas

### Streaming
- **Play now** plays a song from search without adding it to your library
- **Save to library** keeps the song you are streaming, without downloading it twice

### Lyrics
- Translates lyrics with your ChatGPT Plus or Pro plan, or with Claude, Gemini and others through OpenRouter. You sign in, so there is no API key to copy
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
- **Builds:** take the release marked Latest. Pre-releases are test builds in between. From build 195 on, the app offers new builds of both kinds by itself. There are no iPhone or computer builds of this version.
- **AI sign-in:** new in build 195. It passed automated tests, but nobody has tried it with a real account yet. If the page keeps loading after you sign in, close it and go back to Mornye. Both sign-ins only translate lyrics: writing them down from a song, or timing them, needs an API key for OpenAI, Groq or Gemini. OpenRouter uses its own credits.
- **Problems:** please do not report problems with this version to the original project.

## Everything else

The [original README](../README.md) covers the rest of the app and how to build it. All credit for Mornye goes to its author and contributors. This version has the same license, [LGPL-3.0](../LICENSE), and is not affiliated with the original project, Spotify, Google or AutoEq.
