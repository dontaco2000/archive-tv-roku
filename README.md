# Archive TV for Roku

A retro "satellite TV" channel for Roku. It turns free video from the [Internet Archive](https://archive.org) into **89 live, clock-synced channels** (cartoons, old sitcoms, movies, game shows, news, music, sports, and more) with a channel guide, On Demand, a Cumulus weather channel, and a phone remote. No server, no account, no subscription: it runs entirely on the Roku.

This is the Roku port of [Archive TV](https://github.com/dontaco2000/archive-tv) (Windows, Android TV / Fire TV, Linux).

> **Disclaimer.** Archive TV is an unofficial, independent, free project. **All video and audio comes from the Internet Archive (archive.org) and its uploaders.** Archive TV only lists and plays it; nothing is hosted or stored by this project. It is **not affiliated with or endorsed by the Internet Archive**, and **we are not responsible for the content**. Some channels (for example stand-up comedy and horror) can include **mature content**. Use **Parental lock** in the menu to lock channels behind a PIN. Roku is a trademark of Roku, Inc.; this project is not affiliated with Roku.

## What you get

- 89 channels that "air" on the clock: tune in and you join whatever is playing right now, mid-show, like real TV.
- A channel guide, favorites, hide/show channels, last channel, sleep timer, and parental lock (PIN).
- **On Demand**: pick any channel and play a show from its start, or search by title (type with the on-screen keyboard or your phone).
- **Cumulus**, a local weather channel (channel 51) with current conditions, hourly forecast, today, the extended forecast and weather alerts, over smooth-jazz music. It uses the same look as the Windows app.
- A **phone remote**: open a web page on your phone (same Wi-Fi) to use a remote, change the weather ZIP, and search On Demand.

## Requirements

- A Roku with **developer mode** (tested only on a Roku Express, HD). This is a sideloaded channel, not in the Roku Channel Store.
- A computer on the same Wi-Fi to upload the channel, and an internet connection on the Roku (video streams from archive.org).

## Install

1. Download `ArchiveTV-Roku.zip` from the [latest release](../../releases/latest).
2. Turn on developer mode on your Roku: with the Roku remote press **Home 3 times, Up 2 times, Right, Left, Right, Left, Right**. Enable the installer, accept the terms, set a password, and let the Roku restart. Note the IP address it shows.
3. On a computer on the same network, open `http://<your-roku-ip>` in a browser and sign in with user `rokudev` and your password.
4. Click **Upload**, choose `ArchiveTV-Roku.zip`, then **Install**.
5. Open **Archive TV** from the Roku home screen.

Developer mode keeps **one** sideloaded channel at a time; installing another replaces it.

## First run

- The weather channel asks for your **ZIP code** the first time you tune it (US ZIP codes). You can change it later: **OK, then Weather ZIP** (or from the phone remote).
- Video needs a moment to start (it is streamed from the Internet Archive). If a show cannot play on your Roku, it is skipped automatically.

## Using it

| Roku remote | Does |
|---|---|
| **Up / Down** (or fast-forward / rewind) | next / previous channel |
| **OK** or **\* (Options)** | open the menu |
| **Replay** | show the info banner |
| **Back** | go back / close |

The menu has: Channel guide, Info banner, Last channel, favorites, On Demand (with search), Sleep timer, Hide/show channels, Parental lock, "Wrong show here (hide it)", Weather ZIP, Phone remote, and About.

**Phone remote:** open the menu, choose **Phone remote**, and open the address it shows (like `http://192.168.1.50:8765`) on your phone. It works only on your home Wi-Fi, has no password, and only while the app is open. Anyone on your network who knows the address could use it. For a scannable QR code, see "Build your own" below.

## How it works

The channel list and each channel's show list were baked into the package when it was built. At runtime the Roku works out what is "on" from its clock (a shuffle seeded by channel and date), asks archive.org for the video file, and seeks to the live position. Weather comes from [Open-Meteo](https://open-meteo.com) (forecast), the [National Weather Service](https://www.weather.gov) (US alerts) and [zippopotam.us](https://zippopotam.us) (ZIP to location). Nothing else is contacted.

## Limits

- The lineup is a snapshot. If an uploader removes a video from the Archive, it is skipped when it fails to play. New releases refresh the lineup.
- The schedule is worked out on the Roku itself, so it does **not** match the schedule of the Windows/Android/Plex versions of Archive TV.
- Not included from the other versions: captions, A/V sync, volume leveling, the 15-minute guide grid, number-pad channel entry, and the late-night "adult mode". The programs the other versions air only late at night (rated R) are **left out** of this one entirely.
- Tested only on a Roku Express. Other models should work but are untested.

## Privacy

Your settings (favorites, PIN, ZIP, etc.) are stored only on your Roku. The Roku contacts archive.org (video), and open-meteo.com, api.weather.gov and zippopotam.us (weather, using your ZIP and its location). This project has no server and collects nothing.

## Build your own

The `channel/` folder is the unpacked channel. `tools/package.py` zips it, and can add a QR code for your Roku's address or upload it for you:

```
python tools/package.py                                   # ArchiveTV-Roku.zip
python tools/package.py --qr-ip 192.168.1.50              # also a QR code for the phone remote (pip install segno)
python tools/package.py --install 192.168.1.50 --password YOURPASSWORD
```

Give your Roku a fixed address (a DHCP reservation in your router) so the QR code stays valid.

## Credits and licenses

- Video and audio: the **Internet Archive** and its uploaders. This project is not affiliated with them.
- Weather: **Weather data by [Open-Meteo.com](https://open-meteo.com)** (CC BY 4.0); alerts from the US National Weather Service; ZIP lookup by zippopotam.us.
- Font: **Liberation Sans**, copyright Red Hat, Inc. / Google, under the [SIL Open Font License 1.1](https://openfontlicense.org) ([source](https://github.com/liberationfonts/liberation-fonts)).
- Archive TV, its channel art, and this port are free software under the **GNU GPL v3** (see `LICENSE`). If you port this to another platform, please share your port as a fork of this project.
