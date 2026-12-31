(() => {
  if (location.host !== 'www.youtube.com') return;
  // Advertisements come as fields of the player's answer. Without them the player has none to show.
  const ads = ['adPlacements', 'adSlots', 'playerAds', 'adBreakHeartbeatParams'];
  let asked = 0, held = false, again = 0, seen = false, settled = false, moves = 0, moved_at = 0, captioned = false, loaded_at = 0, first;
  const strip = (o) => {
    if (!o || typeof o !== 'object') return o;
    if (Array.isArray(o)) { o.forEach(strip); return o; }
    if (asked && 'adSlots' in o) held = true;
    for (const k of ads) delete o[k];
    if (o.playerResponse) strip(o.playerResponse);
    return o;
  };
  const parse = JSON.parse;
  JSON.parse = function (...a) { return strip(parse.apply(this, a)); };
  const json = Response.prototype.json;
  Response.prototype.json = async function () { return strip(await json.call(this)); };
  // Taking an advertisement out isn't enough: YouTube then holds the video back for as long as the
  // advertisement would have run. So ask for the video without any. The answer that comes with the
  // page was made before anyone could ask, so the player is told to load the video once more.
  const stringify = JSON.stringify;
  JSON.stringify = function (o, ...rest) {
    const playing = o && o.playbackContext && o.playbackContext.contentPlaybackContext;
    if (playing) { playing.isInlinePlaybackNoAd = true; asked++; }
    return stringify.call(this, o, ...rest);
  };
  Object.defineProperty(window, 'ytInitialPlayerResponse', { configurable: true, get: () => first, set: (v) => { first = strip(v); } });

  // Playing goes on when the window is on a workspace out of sight, or the screen is locked. The page
  // would wait to be looked at.
  Object.defineProperty(document, 'hidden', { get: () => false });
  Object.defineProperty(document, 'visibilityState', { get: () => 'visible' });
  for (const e of ['visibilitychange', 'webkitvisibilitychange', 'pagehide', 'blur']) {
    window.addEventListener(e, (x) => { if (x.target === document || x.target === window) x.stopImmediatePropagation(); }, true);
  }

  const start = window.__reelStart || { volume: 100, most: 0 };
  // The copy that ./app.sh --test starts. macOS gives the media keys to the last player that could be
  // heard, so this one is muted from before it plays.
  if (start.silent) {
    const media = HTMLMediaElement.prototype, mute = Object.getOwnPropertyDescriptor(media, 'muted').set, play = media.play;
    Object.defineProperty(media, 'muted', { configurable: true, get: () => true, set() { mute.call(this, true); } });
    media.play = function () { mute.call(this, true); return play.call(this); };
  }
  // A video that was left paused comes back paused. The player only loads by playing, so until its first
  // picture it does that unheard. It also plays by itself once or twice after that picture, when it has
  // gone to its place, so the pause holds until the player has left it alone for a while.
  let hushed = !!start.paused, held_at = 0;
  if (hushed) {
    const media = HTMLMediaElement.prototype, play = media.play;
    media.play = function () { if (hushed) this.muted = true; return play.call(this); };
  }
  const unhush = () => { hushed = false; const v = video(); if (v) v.muted = false; };
  const reel = window.__reel = {
    volume: start.volume, most: start.most, want: !start.paused, captions: !!start.captions,
    caption(on) { reel.captions = on; document.documentElement.classList.toggle('reel-captions', on); },
    // Playing along on a piano: the video stops at `hold` by itself, and goes on once that is moved. To reel it
    // plays all the while, and only waits.
    hold: null, held: false, pace: 1,
    // From `hush` on it is silent, so nobody hears the notes before playing them. `loud` is the volume to go back to.
    hush: 0, loud: null,
    // Where a seek goes, until it is there. Until then the video still says the old time, and a pause would cancel it.
    goal: null, goal_at: 0,
    play(on) { reel.want = on; if (on && hushed) unhush(); if (reel.held) { if (!on) tick(); return; } const p = player(), v = video(); if (v) { if (on && p && p.playVideo && over(p, v)) p.playVideo(); else if (on) v.play(); else v.pause(); } },
    seek(t) { const p = player(); if (p && p.seekTo) { reel.goal = t; reel.goal_at = performance.now(); p.seekTo(t, true); } settled = true; },
  };
  // YouTube's apps for a TV can't post comments, so this does it the way this page would.
  reel.post = async (way, body) => {
    const key = (document.cookie.match(/(?:^|; )(?:SAPISID|__Secure-3PAPISID)=([^;]+)/) || [])[1];
    if (!key || !window.ytcfg) return 'signin';
    const now = Math.floor(Date.now() / 1000);
    const sum = await crypto.subtle.digest('SHA-1', new TextEncoder().encode(now + ' ' + key + ' ' + location.origin));
    const hash = [...new Uint8Array(sum)].map((b) => b.toString(16).padStart(2, '0')).join('');
    const answer = await fetch('/youtubei/v1/' + way + '?prettyPrint=false', {
      method: 'POST', credentials: 'include',
      headers: { 'Content-Type': 'application/json', Authorization: 'SAPISIDHASH ' + now + '_' + hash, 'X-Goog-AuthUser': String(ytcfg.get('SESSION_INDEX') || 0), 'X-Origin': location.origin },
      body: stringify({ context: ytcfg.get('INNERTUBE_CONTEXT'), ...body }),
    });
    if (answer.status === 401 || answer.status === 403) return 'signin';
    return answer.ok && !(await answer.text()).includes('STATUS_FAILED') ? 'ok' : 'refused ' + answer.status;
  };
  // After a seek the stream can stop a few hundredths of a second before the end. The video element then never
  // says that it ended. YouTube's player mostly does, as its state 0, and else the video waits there for ever.
  let short = false, short_at = 0;
  const over = (p, v) => v.ended || short || (seen && !!p.getPlayerState && p.getPlayerState() === 0);
  const say = (m) => window.webkit.messageHandlers.reel.postMessage(m);
  const player = () => document.getElementById('movie_player');
  const video = () => document.querySelector('#movie_player video.html5-main-video') || document.querySelector('#movie_player video');

  // Only the picture: the page around it is invisible and the player fills the view.
  const style = document.createElement('style');
  style.textContent = 'html,body{background:#000!important;overflow:hidden!important}' +
    'body *{visibility:hidden!important}' +
    '#movie_player{position:fixed!important;inset:0!important;width:100vw!important;height:100vh!important;z-index:2147483647!important}' +
    '#movie_player,#movie_player .html5-video-container,#movie_player video{visibility:visible!important}' +
    '#movie_player .html5-video-container{position:absolute!important;inset:0!important;width:100%!important;height:100%!important}' +
    '#movie_player video{position:absolute!important;left:0!important;top:0!important;width:100%!important;height:100%!important;object-fit:contain!important}' +
    'html.reel-captions #movie_player .caption-window,html.reel-captions #movie_player .caption-window *{visibility:visible!important}';
  const addStyle = () => (document.head || document.documentElement).appendChild(style);
  if (document.documentElement) addStyle(); else document.addEventListener('readystatechange', addStyle, { once: true });

  let sized = '', best = '', skipped = 0;
  const lines = { highres: 4320, hd2160: 2160, hd1440: 1440, hd1080: 1080, hd720: 720, large: 480, medium: 360, small: 240, tiny: 144 };
  const tick = (event) => {
    const p = player(), v = video();
    if (!p || !v) return;
    if (!reel.loaded && p.loadVideoById && start.id) { reel.loaded = true; loaded_at = performance.now(); p.loadVideoById(start.id, start.at || 0); return; }
    // An answer with a slot for an advertisement comes with a wait of about five seconds. YouTube
    // decides anew each time, so asking again is quicker than waiting.
    // The same goes for a video of which nothing has come after a few seconds.
    const waited = performance.now() - loaded_at;
    if (v.readyState >= 2) seen = true;
    if (!seen && (held || waited > 4000) && again < 6) {
      held = false;
      moves = 0;
      again++;
      loaded_at = performance.now();
      p.loadVideoById(start.id, start.at || 0);
      return;
    }
    // YouTube starts a long video 20 seconds before the place it is given, sometimes only once it has
    // begun, so watch over the first moments and put it right.
    if (start.at && !settled) {
      const off = Math.abs(v.currentTime - start.at) > 5;
      const now = performance.now();
      if (off && v.readyState >= 1 && now - moved_at > 800 && moves < 4) { moves++; moved_at = now; p.seekTo(start.at, true); }
      if (off && now - loaded_at < 8000) return;
      if (v.readyState >= 3 && !v.paused && v.currentTime > start.at + 1.5) settled = true;
    }
    if (hushed && v.readyState >= 2) {
      if (!v.paused || !held_at) { v.pause(); held_at = performance.now(); }
      else if (performance.now() - held_at > 1500) unhush();
    }
    const size = innerWidth + 'x' + innerHeight;
    // The player picks its quality by the size it thinks it has.
    if (sized !== size) { sized = size; window.dispatchEvent(new Event('resize')); }
    v.disablePictureInPicture = true;
    if (p.getAvailableQualityLevels && p.setPlaybackQualityRange) {
      const has = p.getAvailableQualityLevels().filter((x) => lines[x]);
      const q = has.find((x) => !reel.most || lines[x] <= reel.most) || has[has.length - 1];
      // One quality is there from the first picture, but asking for one means a new stream, and a stop in
      // the sound. So that is only for the start. From then on it is a range, which the player moves to in
      // the stream it has, once it has played what is loaded. It ignores a range until it is back on auto.
      // A paused video would start playing at the change, so that waits until it plays.
      if (q && q !== best && (!best || !v.paused)) {
        if (!best) p.setPlaybackQualityRange(q, q);
        else { p.setPlaybackQualityRange('auto', 'auto'); p.setPlaybackQualityRange(has[Math.min(has.indexOf(q) + 1, has.length - 1)], q); }
        best = q;
      }
    }
    // YouTube keeps this choice per browser and not in the account, so for reel the settings file has it.
    if (document.documentElement.classList.contains('reel-captions') !== reel.captions) reel.caption(reel.captions);
    if (!reel.captions && p.getOption && p.setOption && (p.getOption('captions', 'track') || {}).languageCode) p.setOption('captions', 'track', {});
    if (reel.captions && !captioned && p.toggleSubtitlesOn) { captioned = true; p.toggleSubtitlesOn(); }
    const auto = document.querySelector('.ytp-autonav-toggle-button[aria-checked="true"]');
    if (auto) auto.click();
    // A last resort for an advertisement that got through: go to its end.
    const ad = p.classList.contains('ad-showing');
    if (ad && isFinite(v.duration) && v.duration > 0) { skipped++; v.muted = true; v.currentTime = v.duration; document.querySelector('.ytp-skip-ad-button,.ytp-ad-skip-button-modern,.ytp-ad-skip-button')?.click(); }
    // Signed out, YouTube asks about cookies, and plays nothing until it is answered.
    if (start.silent) { document.querySelector('ytd-consent-bump-v2-lightbox button[aria-label^="Reject"]')?.click(); }
    else if (!ad && !hushed && reel.loud === null && p.setVolume && p.getVolume) { if (p.isMuted && p.isMuted()) p.unMute(); if (Math.round(p.getVolume()) !== reel.volume) p.setVolume(reel.volume); }
    if (isFinite(v.duration) && v.duration > 0 && v.duration - v.currentTime < 0.25) {
      if (!v.paused && v.readyState < 3) { short_at = short_at || performance.now(); if (performance.now() - short_at > 600) { short = true; v.pause(); } }
    } else { short = false; short_at = 0; }
    const r = p.getPlayerResponse ? p.getPlayerResponse() : null, s = (r && r.playabilityStatus) || {};
    // "Video paused. Continue watching?"
    const ask = document.querySelector('yt-confirm-dialog-renderer #confirm-button button, yt-confirm-dialog-renderer #confirm-button');
    if (ask && ask.closest('tp-yt-paper-dialog')?.style.display !== 'none' && v.paused && reel.want === true) { ask.click(); v.play(); }
    if (!ad && p.setPlaybackRate && v.playbackRate !== reel.pace) p.setPlaybackRate(reel.pace);
    const waits = reel.held && reel.want;
    say({ event: event || '', t: v.currentTime, d: isFinite(v.duration) ? v.duration : 0, paused: v.paused && !waits, held: waits, pace: v.playbackRate, ended: over(p, v), ready: v.readyState,
      w: v.videoWidth, h: v.videoHeight, ad, skipped, asked, n: start.n, again, status: s.status || '', reason: s.reason || '',
      id: (p.getVideoData && p.getVideoData().video_id) || '', title: (p.getVideoData && p.getVideoData().title) || '', author: (p.getVideoData && p.getVideoData().author) || '',
      frames: v.getVideoPlaybackQuality ? v.getVideoPlaybackQuality().totalVideoFrames : 0,
      quality: (p.getPlaybackQuality && p.getPlaybackQuality()) || '' });
  };
  for (const e of ['play', 'playing', 'pause', 'ended', 'seeked', 'waiting', 'loadeddata']) document.addEventListener(e, (x) => { if (x.target === video()) tick(e); }, true);
  setInterval(tick, 250);
  // A note is a few hundredths of a second, so this looks more often than the rest.
  setInterval(() => {
    if (reel.hold === null && !reel.held && reel.loud === null) return;
    const v = video();
    if (!v || hushed) return;
    if (reel.goal !== null) {
      if ((v.seeking || Math.abs(v.currentTime - reel.goal) > 1) && performance.now() - reel.goal_at < 10000) return;
      reel.goal = null;
    }
    if (reel.hold !== null && v.currentTime >= reel.hush) {
      if (reel.loud === null) { reel.loud = v.volume; v.volume = 0; }
    } else if (reel.loud !== null) { v.volume = reel.loud; reel.loud = null; }
    if (reel.hold !== null && v.currentTime >= reel.hold) {
      if (!v.paused) { reel.held = true; v.pause(); tick('held'); }
    } else if (reel.held) {
      reel.held = false;
      if (reel.want) v.play();
      tick('released');
    }
  }, 8);
  // Quicker while there is nothing to see yet.
  const eager = setInterval(() => { const v = video(); if (v && v.readyState >= 2) clearInterval(eager); else tick(); }, 50);
})();
