# reel

YouTube in a quiet window: your account, no ads, one player. Written in [Blood](https://github.com/anomalyco/blood) for macOS.

- **Account:** sign in with a code on Google's own page. The token is kept in the Keychain. Home, subscriptions and history are yours, and what you watch is reported back so it shows up in your history.
- **No ads:** `yt-dlp` finds the video's plain stream, which has no ads in it, and AVPlayer plays it.
- **Full screen:** the picture grows from its place to the display on one spring. Press again halfway and it turns around from where it is.

| Key | Does |
|---|---|
| Space | play or pause |
| F | full screen, and back |
| ← → | 10 seconds back or on |
| Esc | leave full screen, then the video |

## Build

Needs Blood 0.0.19, the Xcode Command Line Tools and `brew install yt-dlp deno`.

```sh
blood test
./app.sh          # build/Reel.app
build/Reel.app/Contents/MacOS/reel --preview /tmp 'some words'   # the screens as PNGs, from a real search
```

## Where things are

| File | Holds |
|---|---|
| `main.blood` | the state, the messages and the window loop |
| `browse.blood`, `watch.blood` | the two screens |
| `stage.blood` | full screen |
| `youtube.blood`, `account.blood` | YouTube's TV API, sign in and history |
| `work.blood` | the worker threads |
| `mac/av.m` | AVPlayer, HTTPS and the display's refresh signal, behind C calls |
