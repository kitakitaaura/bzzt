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
./bzzt max                the loudest buzz it can make, for 3 seconds
make && ./bzzt notify     feel it when a build finishes (add --now to skip the wait for a finger)
```

## Feel what you hear

```sh
./bzzt listen
```

It vibrates along with whatever the Mac is playing, until Ctrl-C. Bass and sudden sounds swell in softly and
fade out as the sound does. Both are measured against how loud things have been lately, so quiet and loud sources
both work. It only vibrates while a finger is on the trackpad, unless you add `--now`. `--strength` and `--hz` apply
here too, and `--verbose` prints each sudden sound and its delay.

It also recognises some sounds, with the sound recogniser built into macOS, and lets them die away differently:

- Gunshots and explosions end short if they have little bass, and rumble on if they have a lot.
- Thunder rumbles longest. Breaking glass ends shortest.
- Everything else, such as music and talking, feels the way it would without the recogniser.

A name for a sound comes about half a second after it, or about a second for thunder. So a hit never waits for one, and a
lone gunshot feels like any other hit. bzzt remembers a gunshot, explosion or breaking glass for 3 seconds, so the next
ones get their own feel.

It makes mistakes. In tests with single recordings played alone, it named 16 of 20 gunshots, 12 of 15 breaking glasses and
11 of 15 thunderclaps, and 12 of 20 clips labelled as explosions, though many of those held other sounds. Many gunshots
are missed under talking, and then feel like any other hit. It has not been tried on a real film or game. `--verbose` prints
what it hears.

Clicks share the motor with the buzz, which would drown them. bzzt watches how hard your finger presses, stops the
buzz just before a click, and lets it swell back about a tenth of a second later. If a click comes too suddenly for
that, bzzt plays a strong click itself. Pressing hard without clicking can make the buzz dip for a moment. `--verbose`
prints the finger pressure before each click it missed, and `predictor.swift` holds the numbers to change.

### Steer it

While `listen` runs, bzzt has an icon in the menu bar. Click it for a strength slider, Pause and Quit. The trackpad buzzes
as you drag, so you feel the new strength even when nothing is playing. After Quit, a copy that starts at login stays off
until the next login.

The vibration also follows the volume of the built-in speakers, so quiet music doesn't leave the motor audible. The strength
you set is what you get at 65% volume. Below that it gets softer, by half as many dB as the music, and much faster below
about 19%. When muted, it doesn't vibrate at all. Above 65% it gets a little stronger. With headphones or other speakers it
stays as you set it. "Follow Speaker Volume" in the menu turns this off, and `Feel` in `feel.swift` holds the
numbers.

The same settings work from any Terminal window. `listen` remembers them the next time it starts:

```text
./bzzt pause              stop listening, until you say otherwise
./bzzt pause 30           the same, for 30 minutes
./bzzt resume             listen again
./bzzt strength 0.3       softer or stronger, 0 to 1, at 65% volume
./bzzt strength default   back to 0.44
./bzzt status             whether it is running or paused, and how strong it is
```

At 0.44 the strongest bass is already near the most the motor can do, so higher settings mostly lift the quieter parts.
`strength` changes only `listen`. If you started that with `--strength` or `--loud`, those win, and the
slider is greyed out.

### Permission and delay

Needs macOS 14.2 or later. The first time, macOS asks whether bzzt may record system audio, and it may ask again
after you rebuild. If you said no, allow it in System Settings > Privacy & Security > Screen & System Audio
Recording. bzzt examines the sound in memory and never saves or sends it. It doesn't use the microphone.

A swell starts about 50 ms after you hear its sound (37 to 53 ms), on the Mac below. That was measured from test sounds
sent at known times to the first motor command, less the 16 ms that macOS says the speakers add. About 41 ms of the
delay before subtracting comes from macOS handing over the audio. macOS holds back 1024 samples whatever the sample
rate, so bzzt captures at 192 kHz to get through them faster. That saves about 19 ms over 44.1 kHz. The delay can be up
to about 20 ms shorter for apps that were already playing when `listen` started.

### Keep the permission after a rebuild

macOS ties the permission to bzzt's signature. Without a certificate, every build gets a new one, so macOS may ask again. A
certificate of your own fixes that. It is free and needs no Apple account:

1. Open Keychain Access and choose Keychain Access > Certificate Assistant > Create a Certificate.
2. Name it exactly `bzzt`, with Identity Type "Self Signed Root" and Certificate Type "Code Signing".
3. Tick "Let me override defaults", so you can set the validity period to 3650 days. Leave everything else as it is.
4. Run `make -B`, or `make -B autostart` if `listen` starts at login. If macOS asks about the key, choose Always Allow.

macOS asks for the sound permission once more. After that, rebuilds keep it.

### Start at login

```sh
make autostart    # run listen in the background now, and at every login
make autostop     # stop it, and stop starting it
```

It runs the copy in this folder, so run `make autostart` again if you rebuild or move it. Only one `listen` runs at a time.
If one is already running when you log in or turn this on, the background one waits and then takes over.

`listen` uses about 12 MB of memory until it first hears something, then about 35 MB, because it loads the sound recogniser.
With bass playing, it uses about 10 to 20% of one processor core while a finger is on the trackpad, and
less than half of that when none is.
The patterns use about 3 MB.

## What to expect

You only feel it while touching the trackpad. It is weaker than a phone, because the motor moves a sheet of
glass fixed in a laptop, not a whole phone in your hand.

## How it works

`MultitouchSupport` is the private framework macOS uses for the trackpad.

- By default, buzzes are a train of the motor's own bell-shaped pulses, 120 a second, that fade in and out. Sine tones
  come out of this motor full of overtones, which the laptop's body amplifies between 200 and 500 Hz into a harsh,
  glassy sound. Measured with the microphone on the Mac below, bell pulses were about 10 to 15 dB quieter to the ear
  for a similar shake. They are quietest at 120 and 130 Hz, and past a strength of 30 (of the motor's 70) it stalls.
- `--loud`, taps, and buzzes above 150 Hz use sine tones. The driver stores a tone's length and wavelength in one byte
  each, in 1/24 ms steps, so one call lasts at most 10.6 ms and the lowest tone is about 94 Hz. Anything longer is cut
  without an error. bzzt sends whole cycles back to back so the motor never pauses.
- `--loud` plays buzzes at 170 Hz and 0.75 strength, the most this motor sustains without stalling, and uses the click waveforms built into macOS for most taps.

The patterns are approximations made by hand, not Apple's own iPhone haptics. They sit in one table at the top
of `main.swift`, below the quiet and loud settings, so they are easy to change.

- `listen` reads the system's sound through a Core Audio tap. `detector.swift` decides what counts as bass or a sudden
  sound, `recogniser.swift` names it, and `Feel` in `feel.swift` sets how it all feels. After the Mac
  sleeps, `listen` connects to the trackpad again, because it may stop reporting touches. `make test` checks them against
  made-up sounds.

## Limits

- The framework is private and undocumented, so a macOS update could break this.
- Tested only on a MacBook Pro (Mac16,1, M4) with macOS 15.6.1. Magic Trackpads are untested.
- Strength never goes past the motor's normal maximum.

## Credit

The way of playing tones on the motor comes from [nospeaker](https://github.com/os6/nospeaker) by Cody
Collier (MIT), which makes the trackpad talk.

## Graphs

![Timelines of six patterns. Ring is one long buzz that fades in and out, notify is two short buzzes, heartbeat is pairs of beats, and the rest are taps.](docs/patterns.png)

![A drum and bass loop above the vibration it causes. Each drum hit or bass note starts a swell that fades with it.](docs/listen.png)

The vibration is worked out by bzzt's own code from a made-up loop, not measured on the glass. The exact shape of each
pulse is approximate in all of these graphs.

![Finger pressure rises before a click. bzzt notices 30 ms ahead, stops the buzz, and lets it swell back 110 ms after the click.](docs/clicks.png)

The pressure is from one real press. The buzz is worked out from bzzt's rules for it.

![Bell pulses sounded 10, 15 and 12 dB quieter than sine tones at strengths 0.25, 0.35 and 0.5.](docs/quieter.png)

Each point is the middle of three rounds, and the bars show their spread. The shake differed by up to 6 dB between the
two.

![Noise for the same shake against frequency. Soft pulses are lowest at 120 and 130 Hz and stay below sine tones from 100 to 150 Hz.](docs/frequency.png)

Measured with steady buzzes: soft pulses at full strength, sine tones at 0.3. At bzzt's default strength the gap is
smaller. `uv run --with matplotlib docs/graphs.py` redraws all of these.
