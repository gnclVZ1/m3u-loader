# M3U Loader

A player for your own M3U playlists, on the TV, the Mac and the iPhone. No account, no ads, no tracking.

![Channels on the TV, with the picture still playing in a small window](docs/tv.jpg)

![The Mac app: groups, channels and the player side by side](docs/mac.jpg)

<p align="center">
  <img src="docs/iphone-player.jpg" width="290" alt="The iPhone app playing, with the channel list below">
  &nbsp;&nbsp;
  <img src="docs/iphone-list.jpg" width="290" alt="The iPhone app's list of groups">
</p>

M3U Loader is only a player and comes with no channels. Add playlists you are allowed to use.

## Download

| Device | File | Needs |
|---|---|---|
| TV | [M3U-Loader-tv.apk](../../releases/latest/download/M3U-Loader-tv.apk) | Google TV, or Android TV 8 or newer |
| Mac | [M3U-Loader-mac.zip](../../releases/latest/download/M3U-Loader-mac.zip) | macOS 13 or newer, Apple silicon or Intel |
| iPhone, iPad | [M3U-Loader-iphone.ipa](../../releases/latest/download/M3U-Loader-iphone.ipa) | iOS 16 or newer, and a computer to install it |

### TV

1. Install **Downloader** (by AFTVnews) from the Play Store on the TV.
2. Open it and type the code **`3405748`**. If a page says it is redirecting, wait a few seconds.
   The code stands for this address, which also works:
   `github.com/gnclVZ1/m3u-loader/releases/latest/download/M3U-Loader-tv.apk`
3. When the file is there, choose **Install**. The first time, the TV asks whether Downloader may install apps: choose **Settings**, switch Downloader on, and go back.

### Mac

1. Open the zip and drag **M3U Loader** into Applications.
2. Open it. macOS says it could not check the app, because it is not registered with Apple. Choose **Done**.
3. Go to **System Settings > Privacy & Security**, scroll down, and choose **Open Anyway**. This is needed only once.

### iPhone and iPad

Apple does not let an app file be installed straight from a website, so a computer has to put it on the phone.

1. Get [Sideloadly](https://sideloadly.io) or [AltStore](https://altstore.io) on a Mac or PC.
2. Connect the iPhone, choose the `.ipa` file and sign in with an Apple ID.
3. On the iPhone, trust the Apple ID in **Settings > General > VPN & Device Management**, and switch on **Developer Mode** in **Settings > Privacy & Security**.

With a free Apple ID the app stops opening after 7 days, until the same program renews it.

The iPhone version is new and still needs testing on real devices. If something is wrong, please open an issue.

## What it does

- Reads M3U and M3U8 playlists from a link, and signs in to playlist servers. The Mac and iPhone also open playlist files.
- Channels by group, with search, favorites and recently watched.
- The picture keeps playing in a small window while you look for something else. On the Mac and iPhone that window can also float over other apps.
- Plays MPEG-TS and HLS streams, up to 4K. On the Mac and iPhone, interlaced channels (1080i, 576i) are turned into smooth full pictures.
- TV only: XMLTV programme guides, HDHomeRun tuners, and shortcuts to the streaming apps you have.

| Mac key | |
|---|---|
| Space | Pause and play |
| Page Up, Page Down | Previous and next channel |
| F, Esc | Full screen, and back |
| P | Picture in picture |
| M | Sound off and on |

## Privacy

The apps talk only to the addresses you add, and to the addresses your playlists name for streams, logos and guides. Playlists and passwords are stored encrypted on the device. There is no other server, no account and no statistics.

Many playlist servers use plain `http`. With those, your login travels unprotected over the network, whichever player you use.

## Build it yourself

**TV:** JDK 17 and the Android SDK (platform 34).

```bash
cd android && ./gradlew assembleDebug
```

**Mac:** Apple's Command Line Tools; Xcode is not needed.

```bash
./apple/build-mac.sh
```

**iPhone:** open `apple/M3ULoader.xcodeproj` in Xcode 16 or newer, choose your Apple ID under **Signing & Capabilities**, and press Run. If Xcode says the bundle identifier is taken, change it to one of your own.

**Checks:** `./gradlew testDebugUnitTest` in `android`, and `./apple/test.sh`.

## Credits and licence

The TV version is based on [TV Hub](https://github.com/maxhayim) by maxhayim. The Mac and iPhone version is written for this project. Everything here is under the [MIT licence](LICENSE).
