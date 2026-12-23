# reel

YouTube in a quiet window: your account, no ads, one player. Written in [Blood](https://github.com/anomalyco/blood) for macOS.

- **Account:** sign in with a code on Google's own page. The token is kept in `~/Library/Application Support/reel/account.json`, which only you can read, and `reel signout` deletes it. Home, subscriptions and history are yours, and what you watch is reported back so it shows up in your history.
- **No ads:** signed in, YouTube hands the account the video's own files, up to 4K, and `stream.blood` writes the playlist AVPlayer streams them from. Signed out, or when YouTube doesn't give the account a usable file, `yt-dlp` finds the plain stream. Neither has ads in it, and sponsored videos are left out of the feeds.
- **Goes on where you stopped:** each video starts where this Mac left it, or else where your account says another device did.
- **Full screen:** the picture grows from its place to the display on one spring. Press again halfway and it turns around from where it is.

| Key | Does |
|---|---|
| Space | play or pause |
| F, or a double click | full screen, and back |
| ← → | back or on by `skip` seconds |
| Esc | leave full screen, then the video |

The play, next and previous media keys work too, as do headphones and Control Center.

## From the command line

`reel` controls the open window, and opens it when needed. `reel help` lists the commands.

```sh
reel search tiny desk
reel open https://youtu.be/e4TFD2PfVPw
reel pause; reel seek +30; reel full
reel status --json
```

A command that can't be done says why on stderr and exits with 1.

## Settings

`~/.config/reel/settings.toml`, or under `$XDG_CONFIG_HOME`. The app only reads it, so it can live in version control; Juan's is in his dotfiles. Every key is optional. `reel settings` prints the ones in effect and names anything wrong with the file, and `reel reload` applies a change. `settings.blood` says what each key means.

## Build

Needs Blood 0.0.19, the Xcode Command Line Tools and `brew install yt-dlp deno`.

```sh
blood test
./app.sh              # build/Reel.app
./app.sh --install    # ~/Applications/Reel.app, and reel in ~/.local/bin
reel --preview /tmp 'some words'   # the screens as PNGs, from a real search
reel --save history answer.json    # YouTube's answer for a page of your account
reel --parse answer.json           # the videos in a saved answer
reel --stream e4TFD2PfVPw          # whether your account gets a stream for a video
```

## Where things are

| File | Holds |
|---|---|
| `main.blood` | the state, the messages and the window loop |
| `browse.blood`, `watch.blood` | the two screens |
| `stage.blood` | full screen |
| `youtube.blood`, `account.blood` | YouTube's TV API, sign in and history |
| `stream.blood` | the account's streams |
| `work.blood` | the worker threads |
| `control.blood`, `settings.blood` | the command and the settings file |
| `mac/av.m` | AVPlayer, HTTPS and the display's refresh signal, behind C calls |
