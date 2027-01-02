# reel

YouTube in a quiet window: your account, what's new from your subscriptions, no ads, one player. Written in [Blood](https://github.com/anomalyco/blood) for macOS.

- **New:** what each channel you subscribe to put up since the last video of theirs you watched. When you haven't watched any of a subscription's latest videos, it shows the last two weeks. Mark a channel seen, here or on its own page, to clear it until its next video.
- **Your library down the side:** history, Watch Later, playlists with a row of videos each, and every subscription with its count of new videos. For You has YouTube's recommendations. Pin a playlist, in its row or on its own page, to keep it in the side above the subscriptions.
- **Details and comments, when you want them:** a panel beside the video, which moves over and keeps playing. Like, subscribe, save to a playlist, jump between chapters, read and write comments.
- **Transcript:** what is said, beside the video, going along with it. Click a line to go there. Scroll away to read on, and *Back to now* returns.
- **Related, as a scientist means it:** videos that dispute the one you watch, tested what it says, or see it from another field, each with its reason and opened where it matters. YouTube's recommendations have no part in it. [pi](https://pi.dev) looks for them when you ask, searching and reading transcripts through reel, while you keep watching, and reel keeps what it finds.
- **Play along on a piano:** plug in a MIDI piano and press P on any piano video. It stops just before each chord, so you hear nothing of it until you play it, and doesn't stop at all when you play a little ahead. The notes come down to a keyboard under the picture, blue for the left hand and orange for the right. Practice one hand, slow it down, or repeat a part. reel hears the notes in the video's sound, and in a tutorial with falling notes it also reads them and the hands off the picture. It starts after about ten seconds the first time, and at once from then on.
- **The piano on your phone:** a web app with only the falling notes and the keys, for a phone on the music stand. The piano is plugged into the Mac, which tells the phone of every key. Share a video to it from YouTube, or send the open one from reel, and the song is there about a minute later.
- **Chapters on the bar:** each has its time and title under the line where there is room, and pointing at the line shows the one there. When YouTube has made no chapters, reel takes them from the times listed in the description.
- **A look ahead:** point at the line to see a small picture of the video at that moment.
- **Account:** reel is for one signed in person. You sign in once, on Google's own page, and the player, the lists and the comments all use that login. It stays in reel's own WebKit store, apart from your browsers. When Google wants a new sign in, the lists show a button for it. `reel signout` forgets it.
- **The real player:** YouTube asks for proof that a player is genuine and signed in, and only its own page can give it. So the page plays, up to 4K, and `mac/page.js` shows nothing of it but the picture.
- **No ads:** advertisements are taken out of what YouTube sends the player, which can leave a wait of a few seconds before a video, and sponsored videos are left out of the lists.
- **Goes on where you stopped:** each video starts where this Mac left it, or else where your account says another device did.
- **Opens the way you left it:** the same page, with the way back from it, and the same video at its place, playing or paused, in the window or in the bar.
- **Look around while it plays:** the button in the corner, or going to any page, shrinks the video to a bar under the lists, where it plays on. Click the bar to return to it. After 5 seconds there it streams at 480p or less. Back in the window the best quality returns within a minute, and the sound plays on through both changes.
- **When a video ends:** its picture moves up and stays in view. The panel comes in beside it, to like, save or comment, and a row of its channel's videos rises under it, what you haven't watched first. Nothing plays by itself, and playing it again puts everything back.
- **Full screen:** the picture grows from its place to the display on one spring. Press again halfway and it turns around from where it is. When the video ends it returns to the window.

| Key | Does |
|---|---|
| Space, or a click on the picture | play or pause |
| F, or a double click | full screen, and back |
| I | the panel beside the video, and away again |
| ← → | back or on by `skip` seconds |
| P | play along on a piano, and stop that |
| ← →, playing along | back a chord, or past one that won't come right |
| R, M, playing along | repeat from here, then up to here, then no more; the video's sound off and on |
| Esc | leave full screen, then the video, which plays on, then the page |
| ⌘1 to ⌘5 | New, For You and the library, in the order of the side |
| ⌘6 to ⌘9 | the first four pinned playlists |
| ⌘F, ⌘R | search, and ask YouTube again |

The play, next and previous media keys work too, as do headphones and Control Center.

## From the command line

`reel` controls the open window, and opens it when needed. `reel help` lists the commands.

```sh
reel show new; reel list    # what's new
reel show music             # a playlist you pinned, by part of its name
reel channel tango          # a subscription of yours, by part of its name
reel search tiny desk
reel open https://youtu.be/e4TFD2PfVPw
reel pause; reel seek +30; reel full
reel status --json
```

A command that can't be done says why on stderr and exits with 1.

## On the phone

Reel answers the phone app on port 47321 of this Mac only. Tailscale takes it to your own devices, over HTTPS, without which Chrome installs no app:

```sh
tailscale serve --bg 47321    # once; it stays, and prints the address
```

Open the address in Chrome on the phone and choose *Install app* in its menu. Reel has to be open on the Mac to play and for new songs.

## Settings

`~/.config/reel/settings.toml`, or under `$XDG_CONFIG_HOME`. The app only reads it, so it can live in version control; Juan's is in his dotfiles. Every key is optional. `reel settings` prints the ones in effect and names anything wrong with the file, and `reel reload` applies a change. `settings.blood` says what each key means.

## Build

Needs Blood and the Xcode Command Line Tools, 16.3 or later. The Related tab also needs pi, signed in. The piano's notes need yt-dlp, and `./app.sh` makes the network that hears them with uv, the first time only.

```sh
blood test
./app.sh              # build/Reel.app
./app.sh --install    # ~/Applications/Reel.app, and reel in ~/.local/bin
./app.sh --test       # a silent copy beside it, signed out, with its data in build/test
reel --preview /tmp 'some words'   # the screens as PNGs, from a real search and your account
reel --save history answer.json    # YouTube's answer for a page of your account
reel --parse answer.json           # the videos in a saved answer
reel --notes e4TFD2PfVPw           # the notes the piano in a video plays
```

## Where things are

| File | Holds |
|---|---|
| `main.blood` | the state, the messages and the window loop |
| `browse.blood`, `watch.blood` | the two screens |
| `library.blood` | your subscriptions, what is new from each, and how a page is laid out |
| `beside.blood`, `details.blood` | the panel beside the video, and what YouTube knows of it |
| `ending.blood` | the end of a video, and what to go on to |
| `transcript.blood` | what is said in the video, and the list that goes along with it |
| `perspectives.blood` | other views on a video: running pi, and the list of what it found |
| `perspectives.md`, `perspectives.ts` | what pi is asked, and the only two tools it gets |
| `notes.blood` | the notes a piano video plays, by their sound |
| `sight.blood` | the notes a tutorial shows, by its picture |
| `phone.blood`, `phone/` | what the phone asks for, and its web app (`bun test ./phone`) |
| `practice.blood` | playing along: where the video stops, and the keyboard |
| `aside.blood` | the bar the video plays on in while you look around |
| `stage.blood` | full screen |
| `glimpse.blood` | the small picture over the line: which frame, and where |
| `youtube.blood` | the lists: YouTube's TV API |
| `work.blood` | the worker threads |
| `control.blood`, `settings.blood` | the command and the settings file |
| `mac/web.m`, `mac/page.js` | YouTube's page: the login, the picture, no ads |
| `mac/piano.m` | MIDI, a video's sound and pictures, and the network that hears the piano |
| `mac/piano.py` | where that network comes from |
| `mac/icon.swift` | the scene the icon is rendered from |
| `mac/host.m` | HTTPS, the display's refresh signal and the window's frame |
