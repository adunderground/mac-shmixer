# mac-shmixer

A Windows-style volume mixer for the Mac menu bar: a volume slider, mute, level meter and output device for every app.

- Uses macOS's own audio taps, so there is no driver to install.
- An app's sound is only rerouted when you lower it, mute it or pick another output for it. The rest play as usual.
- Remembers each app's settings and opens at login. The gear menu can turn off opening at login and reset all apps.

## Install

Needs macOS 14.4 or later and Apple's command line tools (`xcode-select --install`).

    ./install.sh

macOS then asks to allow system audio recording. That is how the app receives each app's sound to change its volume; nothing is saved. The app is signed only for your own Mac, so macOS asks again after every rebuild.

## Code

- `Sources/RenderCore`: the real-time audio callback (C)
- `Sources/MacShmixer/Engine.swift`: one audio tap and output per app
- `Sources/MacShmixer/Mixer.swift`: apps, devices and saved settings
- `Sources/MacShmixer/PanelView.swift`: the panel

For checks: `--draw-sample out.png [--dark] [--colour]` draws the panel with sample apps, and `--log file` writes audio levels once a second.
