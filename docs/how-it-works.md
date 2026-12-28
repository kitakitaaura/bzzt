# How bzzt works

The details behind the [README](../README.md).

## The motor

`MultitouchSupport` is the private framework macOS uses for the trackpad.

- By default, buzzes are a train of the motor's own bell-shaped pulses, 120 a second, that fade in and out. Sine tones
  come out of this motor full of overtones, which the laptop's body amplifies between 200 and 500 Hz into a harsh,
  glassy sound. Measured with the microphone on an M4 MacBook Pro, bell pulses were about 10 to 15 dB quieter to the ear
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

## The sounds it knows

bzzt recognises some sounds, with the sound recogniser built into macOS, and lets them die away differently:

- Gunshots and explosions end short if they have little bass, and rumble on if they have a lot.
- Thunder rumbles longest. Breaking glass ends shortest.
- Everything else, such as music and talking, feels the way it would without the recogniser.

A name for a sound comes about half a second after it, or about a second for thunder. So a hit never waits for one, and a
lone gunshot feels like any other hit. bzzt remembers a gunshot, explosion or breaking glass for 3 seconds, so the next
ones get their own feel.

It makes mistakes. In tests with single recordings played alone, it named 16 of 20 gunshots, 12 of 15 breaking glasses and
11 of 15 thunderclaps, and 12 of 20 clips labelled as explosions, though many of those held other sounds. Many gunshots
are missed under talking, and then feel like any other hit. `--verbose` prints what it hears.

## Kick drums

A held bass note hides a kick from the check for sudden sounds, which wants a sound to nearly double. So `KickFinder` in
`detector.swift` looks only below 100 Hz, and asks how far the bass has climbed in the last few hundredths of a second.
Each kick gets a quick push, and the bass drops by up to 30% after it so the next one stands out too.

Kicks count only while the recogniser hears music, which takes about 2 seconds at the start of a song. Talking, and films
without music, feel the way they would without this. A bass note that starts suddenly can also feel like a kick.

This was tuned on two songs whose drums were available on their own, and on two mixes made from real kicks, at strength 0.44.
There, 72 to 99% of kicks at least doubled the buzz just before them, where 29 to 91% did without it. The push begins
about as late as any other swell (see Delay), but a kick that a bass note partly cancels can take 20 ms longer.

## Clicks

Clicks share the motor with the buzz, which would drown them. bzzt watches how hard your finger presses, stops the
buzz just before a click, and lets it swell back about a tenth of a second later. If a click comes too suddenly for
that, bzzt plays a strong click itself. Pressing hard without clicking can make the buzz dip for a moment. `--verbose`
prints the finger pressure before each click it missed, and `predictor.swift` holds the numbers to change.

## Strength and volume

The vibration follows the volume of the built-in speakers, so quiet music doesn't leave the motor audible. The strength
you set is what you get at 65% volume. Below that it gets softer, by half as many dB as the music, and much faster below
about 19%. When muted, it doesn't vibrate at all. Above 65% it gets a little stronger. With headphones or other speakers it
stays as you set it. "Follow Speaker Volume" in the menu turns this off, and `Feel` in `feel.swift` holds the
numbers.

At 0.44 the strongest bass is already near the most the motor can do, so higher settings mostly lift the quieter parts.
`strength` changes only `listen`. If you started that with `--strength` or `--loud`, those win, and the
slider is greyed out.

## Delay

A swell starts about 50 ms after you hear its sound (37 to 53 ms), on an M4 MacBook Pro. That was measured from test sounds
sent at known times to the first motor command, less the 16 ms that macOS says the speakers add. About 41 ms of the
delay before subtracting comes from macOS handing over the audio. macOS holds back 1024 samples whatever the sample
rate, so bzzt captures at 192 kHz to get through them faster. That saves about 19 ms over 44.1 kHz. The delay can be up
to about 20 ms shorter for apps that were already playing when `listen` started.

## Memory and processor

`listen` uses about 12 MB of memory until it first hears something, then about 35 MB, because it loads the sound recogniser.
With bass playing, it uses about 10 to 20% of one processor core while a finger is on the trackpad, and
less than half of that when none is.
The patterns use about 3 MB.

## Limits

- The framework is private and undocumented, so a macOS update could break this.
- Tested only on a MacBook Pro (Mac16,1, M4) with macOS 15.6.1. Magic Trackpads are untested.
- Strength never goes past the motor's normal maximum.

## Graphs

![Timelines of six patterns. Ring is one long buzz that fades in and out, notify is two short buzzes, heartbeat is pairs of beats, and the rest are taps.](patterns.png)

![A drum and bass loop above the vibration it causes. Each drum hit or bass note starts a swell that fades with it.](listen.png)

The vibration is worked out by bzzt's own code from a made-up loop, not measured on the glass. The exact shape of each
pulse is approximate in all of these graphs.

![Finger pressure rises before a click. bzzt notices 30 ms ahead, stops the buzz, and lets it swell back 110 ms after the click.](clicks.png)

The pressure is from one real press. The buzz is worked out from bzzt's rules for it.

![Bell pulses sounded 10, 15 and 12 dB quieter than sine tones at strengths 0.25, 0.35 and 0.5.](quieter.png)

Each point is the middle of three rounds, and the bars show their spread. The shake differed by up to 6 dB between the
two.

![Noise for the same shake against frequency. Soft pulses are lowest at 120 and 130 Hz and stay below sine tones from 100 to 150 Hz.](frequency.png)

Measured with steady buzzes: soft pulses at full strength, sine tones at 0.3. At bzzt's default strength the gap is
smaller. `uv run --with matplotlib docs/graphs.py` redraws all of these.
