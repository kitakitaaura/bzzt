# bzzt

iPhone-style vibration on a MacBook's trackpad.

A Force Touch trackpad doesn't click. A small motor shakes the glass so that it feels like a click. bzzt
drives that motor directly, for longer buzzes and for patterns like the ones a phone plays.

## Run it

Needs a Force Touch trackpad and Apple's Command Line Tools (`xcode-select --install`).

```sh
make
./bzzt
```

Rest a finger on the trackpad and it starts. `make install` copies it to `~/.local/bin`.

```text
./bzzt                    incoming call
./bzzt notify             two short buzzes
./bzzt success            any pattern by name; --help lists them
./bzzt demo               every pattern in turn
./bzzt tune               the same buzz at several settings
./bzzt --hz 150           ring at the frequency you liked
./bzzt --loud             stronger, and much easier to hear
make && ./bzzt notify     feel it when a build finishes (add --now to skip the wait for a finger)
```

## Feel what you hear

```sh
./bzzt listen
```

It vibrates along with whatever the Mac is playing, until Ctrl-C. Bass and sudden sounds swell in softly and
fade out as the sound does. Both are measured against how loud things have been lately, so quiet and loud sources
both work. `--strength` and `--hz`
apply here too, and `--verbose` prints each sudden sound and its delay.

Clicks share the motor with the buzz, which would drown them. bzzt watches how hard your finger presses, stops the
buzz just before a click, and lets it swell back about a tenth of a second later. If a click comes too suddenly for
that, bzzt plays a strong click itself.

Needs macOS 14.2 or later. The first time, macOS asks whether bzzt may record system audio, and it may ask again
after you rebuild. If you said no, allow it in System Settings > Privacy & Security > Screen & System Audio
Recording. bzzt examines the sound in memory and never saves or sends it. It doesn't use the microphone.

A swell starts about 27 to 40 ms after its sound, measured on the Mac below. macOS takes 23 ms of that to hand
over the audio.

## What to expect

You only feel it while touching the trackpad. It is weaker than a phone, because the motor moves a sheet of
glass fixed in a laptop, not a whole phone in your hand.

## How it works

`MultitouchSupport` is the private framework macOS uses for the trackpad.

- Buzzes are sine tones. The driver stores a tone's length and wavelength in one byte each, in 1/24 ms steps, so
  one call lasts at most 10.6 ms and the lowest tone is about 94 Hz. Anything longer is cut without an error.
  bzzt sends whole cycles back to back so the motor never pauses.
- By default they are low (120 Hz), at 0.4 strength, and fade in and out. Ears are much less sensitive to low
  tones, and abrupt edges are heard as clicks. Taps are one or two cycles of a low tone.
- `--loud` plays buzzes at 170 Hz and 0.75 strength, the most this motor sustains without stalling, and uses the click waveforms built into macOS for most taps.

The patterns are approximations made by hand, not Apple's own iPhone haptics. They sit in one table at the top
of `main.swift`, below the quiet and loud settings, so they are easy to change.

- `listen` reads the system's sound through a Core Audio tap. `detector.swift` decides what counts as bass or a sudden
  sound, `Feel` in `listen.swift` sets how they feel, and `make test` checks the detector against made-up sounds.

## Limits

- The framework is private and undocumented, so a macOS update could break this.
- Tested only on a MacBook Pro (Mac16,1, M4) with macOS 15.6.1. Magic Trackpads are untested.
- Strength never goes past the motor's normal maximum.

## Credit

The way of playing tones on the motor comes from [nospeaker](https://github.com/os6/nospeaker) by Cody
Collier (MIT), which makes the trackpad talk.
