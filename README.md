<p align="center"><img src="assets/icon.png" width="128" alt="Crescendo icon"></p>

<h1 align="center">Crescendo</h1>

<p align="center">Control your Audient iD14 MKII with your Mac's volume keys and menu bar.<br>
Steruj głośnością Audient iD14 MKII klawiszami Maca i z górnego paska.</p>

---

> A fork of [Crescendo by Siebe Cooreman](https://github.com/SiebeCooreman/crescendo), who wrote the app
> and did the hard part. This version adds a menu bar control, a selectable volume limit and Polish.

## Po polsku

macOS nie potrafi zmieniać głośności iD14 MKII: klawisze pokazują przekreślony głośnik. Ten mały,
darmowy program steruje tą samą głośnością co duża gałka.

- **Klawisze** ciszej, głośniej i wyciszenie (16 kroków, z paskiem na ekranie).
- **Ikonka na górnym pasku:** suwak, Głośniej, Ciszej, Wycisz.
- **Limit:** domyślnie -20 dB (bezpiecznie). W menu „Maksimum z Maca” możesz wybrać -10 albo 0 dB.
  Przy 0 dB bywa bardzo głośno, uważaj na uszy i głośniki.

**Instalacja:** pobierz `.dmg` z [Releases](../../releases), przeciągnij Crescendo do Programów i otwórz.
Program nie jest notaryzowany przez Apple, więc za pierwszym razem wejdź w **Ustawienia systemowe →
Prywatność i ochrona → Otwórz mimo to**. Potem daj mu zgodę na dostępność (na macOS 27:
**Override System Protections**). To szeroki dostęp do Maca, potrzebny do łapania klawiszy.

## In English

macOS can't change the volume of an Audient iD14 MKII: the volume keys show the crossed-out speaker.
Crescendo turns the interface's own monitor volume, the same one the big knob controls.

- **Volume keys** and mute, in 16 steps with an on-screen bar.
- **Menu bar icon** with a slider, Louder, Quieter and Mute.
- **Limit:** -20 dB by default. Pick -10 or 0 dB under "Maximum from the Mac". 0 dB can be very loud.
- **Remembers your volume** when you unplug the iD14 and plug it back in.
- **No virtual audio device:** audio goes straight to the iD14. No network access.

## Install

1. Download `Crescendo-x.y.z.dmg` from [Releases](../../releases) and drag Crescendo to Applications.
2. Open it. The build isn't notarised, so go to **System Settings → Privacy & Security** and click
   **Open Anyway**.
3. Allow Crescendo to use Accessibility (on macOS 27: **Override System Protections**). This is broad
   access to your Mac; it is needed to see the volume keys.

## Requirements

- An **Audient iD14 MKII** (USB product ID `0x0008`). Other iD models aren't supported yet.
- macOS 13 Ventura or later, Apple Silicon or Intel. Tested on macOS 27.

## How it works

The iD14 MKII is a USB audio class device. Its monitor section answers vendor-specific class requests
that macOS's own audio driver never uses. Crescendo sends those requests through IOKit to the
interface's spare DFU interface, which no driver claims, so playback is never interrupted.

| What           | Request                                                          |
| -------------- | ---------------------------------------------------------------- |
| Monitor volume | unit `0x36`, selector `0x12`, int16 in 1/256 dB (`0x8000` = off) |
| Monitor mute   | unit `0x36`, selector `0x04`, 1 byte                             |

Safety: before every change Crescendo reads the current level, so a knob turn is never overwritten,
and nothing goes above the limit you pick (−20 dB unless you change it).

The protocol was reverse engineered by the Linux projects [MixiD](https://github.com/TheOnlyJoey/MixiD),
[BiD](https://github.com/baakhoff/BiD) and [Monix](https://github.com/sKuhLight/monix). Crescendo
wouldn't exist without their work.

## Build from source

Needs the Xcode command line tools (`xcode-select --install`).

```sh
./build.sh      # build/Crescendo.app and build/Crescendo-<version>.dmg
./install.sh    # builds, then installs to /Applications and starts it
./test.sh       # checks the volume step maths
```

Builds are signed ad-hoc, so macOS asks for the Accessibility permission again after every rebuild.
Sign with your own certificate to keep it: `SIGN_IDENTITY="Apple Development: Your Name" ./install.sh`.

`Crescendo --read` prints the current monitor volume and mute state, handy to check that your iD14
is reachable:

```sh
/Applications/Crescendo.app/Contents/MacOS/Crescendo --read
```

## Uninstall

1. Choose **Quit Crescendo** in its menu.
2. Remove it from **System Settings → General → Login Items** and **Privacy & Security → Accessibility**.
3. Delete `/Applications/Crescendo.app`.

## License

MIT. Crescendo is an independent project, not affiliated with or endorsed by Audient. Audient and iD14
are trademarks of Audient Ltd.
