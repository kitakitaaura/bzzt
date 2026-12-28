# bzzt

**makes your macbook's trackpad vibrate with your music.**

the trackpad has a small motor that makes its clicks. bzzt uses that motor to play the bass from whatever your mac is
playing. you feel it when your finger is on the trackpad.

![the sound of a drum and bass loop on top, and the vibration it makes below. each hit swells in, then fades out.](docs/listen.png)

## try it

you need a macbook with a force touch trackpad and macos 14.2 or later. with [homebrew](https://brew.sh):

```sh
brew install kitakitaaura/tap/bzzt
bzzt listen
```

it builds on your mac, which takes under a minute.

or build it yourself. you need apple's command line tools (`xcode-select --install`). then, in this folder:

```sh
make
./bzzt listen
```

macos asks if bzzt can record your mac's sound. say yes, play something with bass, and rest a finger on the trackpad.
press ctrl-c to stop.

the sound never leaves your mac. bzzt doesn't save it, and it doesn't use the microphone.

## what it does

- vibrates with bass, drums and sudden sounds
- gives kick drums in music an extra push
- vibrates longer for thunder and big explosions, and shorter for breaking glass
- pauses when you click, so you can still feel the click
- gets softer when you turn the speakers down, and stops when you mute them
- only runs the motor while a finger is on the trackpad

## change how it feels

while bzzt listens, it has an icon in the menu bar. click it for a strength slider, a pause button, and a switch for
following the volume. the trackpad vibrates as you drag the slider.

you can also use the terminal:

```text
bzzt pause              stop for now
bzzt pause 30           stop for 30 minutes
bzzt resume             start again
bzzt strength 0.3       softer or stronger, from 0 to 1
bzzt strength default   back to 0.44
bzzt status             show if it's running, and how strong
```

if you built it yourself, type `./bzzt` in this folder. to type `bzzt` from any folder, run `make install`. it puts a
copy in `~/.local/bin`, so run it again after you rebuild. if the terminal can't find `bzzt`, that folder isn't in your
path.

## start at login

with homebrew:

```sh
brew services start bzzt    # start now, and every time you log in
brew services stop bzzt     # stop, and stay off
```

if you built it yourself:

```sh
make autostart    # start now, and every time you log in
make autostop     # stop, and stay off
```

it runs from this folder. if you move the folder or rebuild, run `make autostart` again.

## patterns

bzzt can also play patterns, like a phone does:

```text
bzzt                    incoming call
bzzt notify             two short buzzes
bzzt heartbeat          pairs of beats
bzzt demo               all of them, one by one
bzzt max                the strongest buzz, for 3 seconds
```

to feel when a build is done:

```sh
make && bzzt success
```

it waits for your finger first. add `--now` to skip the wait.

`bzzt --help` shows the rest.

## if macos keeps asking about sound

macos may ask again after each update or rebuild, because each build has a new signature. if you build it yourself, you
can fix that with your own certificate. it's free, and you don't need an apple account.

1. open keychain access. in the menu bar, pick keychain access > certificate assistant > create a certificate.
2. name it `bzzt`, all lowercase. pick "self signed root" and "code signing".
3. tick "let me override defaults" and make it last 3650 days. leave the rest alone.
4. run `make -B autostart`, or just `make -B` if you don't start it at login. if macos asks about the key, pick "always
   allow".

macos asks about sound one last time, and then it should stop.

if you said no by mistake, turn bzzt on in system settings > privacy & security > screen & system audio recording.

## limits

- it's weaker than a phone. a phone shakes as a whole, but this motor only moves the glass.
- you feel each sound about 50 ms after you hear it. most of that is macos.
- it sometimes gets a sound wrong.
- it's only been tested on one mac, an m4 macbook pro with macos 15.6.1.
- it uses a private part of macos, so an update could break it.

more details are in [how it works](docs/how-it-works.md).

## credit

the way bzzt plays tones on the motor comes from [nospeaker](https://github.com/os6/nospeaker) by cody collier.

## license

mit. see [license](LICENSE).
