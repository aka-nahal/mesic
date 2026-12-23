/* Mesic landing page motion.
   GSAP 3 + ScrollTrigger + SplitText with Lenis smooth scroll (all vendored in /vendor).
   Without the libraries, or with prefers-reduced-motion, the page stays a plain stacked layout:
   tabs and the section rail still work, nothing is pinned, scrubbed or looped. */
(function () {
  'use strict';

  var html = document.documentElement;
  var $ = function (s, r) { return (r || document).querySelector(s); };
  var $$ = function (s, r) { return Array.prototype.slice.call((r || document).querySelectorAll(s)); };
  var clamp = function (v, a, b) { return v < a ? a : v > b ? b : v; };
  var reduce = window.matchMedia && matchMedia('(prefers-reduced-motion: reduce)').matches;
  var libs = window.gsap && window.ScrollTrigger && window.SplitText && window.Lenis;
  var motion = !reduce && libs && html.classList.contains('motion');

  if (!motion) html.classList.remove('motion');
  window.__motionReady = true;

  /* ------------------------------------------------------------------ tabs (always on) */
  function tabs(buttons, panels, onChange) {
    buttons.forEach(function (btn, i) {
      // one Tab stop per tab list; arrows, Home and End move between its tabs
      btn.tabIndex = btn.classList.contains('is-on') ? 0 : -1;
      btn.addEventListener('keydown', function (e) {
        var n = buttons.length;
        var to = { ArrowRight: (i + 1) % n, ArrowLeft: (i + n - 1) % n, Home: 0, End: n - 1 }[e.key];
        if (to === undefined || e.ctrlKey || e.altKey || e.metaKey) return;
        e.preventDefault();
        buttons[to].focus();
        buttons[to].click();
      });
      btn.addEventListener('click', function () {
        buttons.forEach(function (b, j) {
          var on = i === j;
          b.classList.toggle('is-on', on);
          b.setAttribute('aria-selected', on ? 'true' : 'false');
          b.tabIndex = on ? 0 : -1;
          if (panels && panels[j]) {
            panels[j].hidden = !on;
            panels[j].classList.toggle('is-on', on);
          }
        });
        if (panels && panels[i] && motion) {
          gsap.fromTo(panels[i], { autoAlpha: 0, y: 10 }, { autoAlpha: 1, y: 0, duration: .45, ease: 'power3.out' });
        }
        if (onChange) onChange(i, btn);
      });
    });
  }

  // streaming tiers: the caption follows the chosen circle
  var tierCap = $('.tier-cap');
  var tierTails = [116, 401, 687, 972];
  tabs($$('.tier'), null, function (i, btn) {
    tierCap.textContent = btn.getAttribute('data-cap');
    tierCap.style.setProperty('--tail', tierTails[i]);
    if (motion) gsap.fromTo(tierCap, { autoAlpha: .4 }, { autoAlpha: 1, duration: .35, ease: 'power2.out' });
  });
  tabs($$('.demo-tab'), $$('.demo-view'));
  tabs($$('.panel-tab'), $$('.panel-card'));
  tabs($$('.price-tab'), $$('.glass-pane'));

  /* ------------------------------------------------------------------ credits dialog (always on) */
  var credits = $('#credits');
  var creditsBtn = $('.foot-credits');
  if (credits && creditsBtn && credits.showModal) {
    creditsBtn.addEventListener('click', function () { credits.showModal(); });
    credits.addEventListener('click', function (e) { if (e.target === credits) credits.close(); }); // backdrop click
  }

  /* ------------------------------------------------------------------ rail + header state */
  var nav = $('#nav');
  var rail = $('#rail');
  var railLinks = $$('#rail a');
  var featureSubs = ['streaming', 'lyrics', 'together', 'offline', 'admin', 'now-playing'];
  var railTargets = [
    ['streaming', '#streaming'], ['lyrics', '#lyrics'], ['together', '#together'], ['offline', '#offline'],
    ['admin', '#admin'], ['now-playing', '#now-playing'], ['features', '#apps'],
    ['use-cases', '#use-cases'], ['use-cases', '#self-host'], ['download', '#download'], ['faq', '#faq']
  ].map(function (t) { return { key: t[0], el: $(t[1]) }; });
  var current = '';

  function setRail(key) {
    if (key === current) return;
    current = key;
    var sub = featureSubs.indexOf(key) > -1;
    railLinks.forEach(function (a) {
      var k = a.getAttribute('data-rail');
      var on = k === key || (sub && k === 'features') || (!key && k === 'features');
      a.classList.toggle('is-cur', on);
      if (on && motion) { a.classList.remove('pop'); void a.offsetWidth; a.classList.add('pop'); }
    });
  }

  function darkAt(y) {
    // is the point y (px from the viewport top) over a deep pink ground?
    var vh = innerHeight;
    var f = $('#features').getBoundingClientRect();
    var layerOn = motion ? html.classList.contains('dark-layer') : (f.top <= y && f.bottom > y);
    if (layerOn && f.bottom > y) return true;
    var d = $('#now-playing').getBoundingClientRect();
    if (d.top <= y && d.bottom - 320 > y) return true;
    var s = $('#self-host').getBoundingClientRect();
    if (s.top + 260 <= y && s.bottom > y) return true;
    var pr = $('#download').getBoundingClientRect();
    if (pr.top <= y && pr.top + (innerWidth < 992 ? 120 : 220) > y) return true;
    var boxes = [$('.panel'), $('.start-card')];
    for (var i = 0; i < boxes.length; i++) {
      var b = boxes[i].getBoundingClientRect();
      if (b.top <= y && b.bottom > y && b.left < innerWidth - 100) return true;
    }
    return false;
  }

  function chrome() {
    if (motion) updateLayer();
    var mid = innerHeight / 2;
    var key = '';
    railTargets.forEach(function (t) {
      var r = t.el.getBoundingClientRect();
      if (r.top <= mid && r.bottom > mid) key = t.key;
    });
    if (!key && scrollY > 200) {
      var first = $('#streaming').getBoundingClientRect().top;
      key = first > mid ? 'features' : current;
    }
    setRail(key || 'features');
    nav.classList.toggle('on-dark', darkAt(36));
    var phone = innerWidth < 992;
    rail.classList.toggle('on-dark', darkAt(phone ? innerHeight - 31 : mid));
    // hide the rail wherever it would sit over content: the start card, the self-host card
    // track while it is pinned, and any use-case card that slides under it
    var start = $('#start').getBoundingClientRect();
    var dev = $('#self-host').getBoundingClientRect();
    var rr = rail.getBoundingClientRect();
    var over = $$('.ucard').some(function (c) {
      var b = c.getBoundingClientRect();
      return b.right > rr.left && b.left < rr.right && b.bottom > rr.top && b.top < rr.bottom;
    });
    // on phones the rail is a chip in the corner: keep it off the download links
    var dl = $('.price-box').getBoundingClientRect();
    var hide = phone ? dl.top < innerHeight && dl.bottom > innerHeight - 60 : (start.top < innerHeight * .55 || (dev.top <= 0 && dev.bottom > innerHeight * .5) || over);
    rail.classList.toggle('is-hidden', hide);
    if (motion) {
      nav.classList.toggle('is-on', phone || scrollY > 480);
      rail.classList.toggle('is-on', scrollY > (phone ? 300 : 380));
    }
  }

  if (!motion) {
    // plain page: same state, driven by native scroll, no animation
    var ticking = false;
    addEventListener('scroll', function () {
      if (ticking) return;
      ticking = true;
      requestAnimationFrame(function () { ticking = false; chrome(); });
    }, { passive: true });
    addEventListener('resize', chrome);
    chrome();
    return;
  }

  /* ================================================================== motion */
  gsap.registerPlugin(ScrollTrigger, SplitText);

  var lenis = new Lenis({ lerp: 0.1, smoothWheel: true });
  window.__lenis = lenis;
  lenis.on('scroll', ScrollTrigger.update);
  gsap.ticker.add(function (t) { lenis.raf(t * 1000); });
  gsap.ticker.lagSmoothing(0);
  $$('a[href^="#"]').forEach(function (a) {
    a.addEventListener('click', function (e) {
      var id = a.getAttribute('href');
      var el = id.length > 1 && $(id);
      if (!el) return;
      e.preventDefault();
      lenis.scrollTo(id === '#top' ? 0 : el, { offset: id === '#top' ? 0 : -20, duration: 1.4 });
      // what a plain link would do too: put the section in the address and move focus there
      if (location.hash !== id) history.pushState(null, '', id);
      if (!el.hasAttribute('tabindex')) el.setAttribute('tabindex', '-1');
      el.focus({ preventScroll: true });
    });
  });

  // one global per-frame pass for state that depends on several sections
  ScrollTrigger.create({ start: 0, end: 'max', onUpdate: chrome, onRefresh: chrome });

  /* ---------------- line reveals: each line rises from its mask as it enters, leaves as it exits */
  var lineSets = [];
  $$('.rv').forEach(function (el) {
    SplitText.create(el, {
      type: 'lines', mask: 'lines', linesClass: 'rv-line', autoSplit: true,
      onSplit: function (self) {
        self.masks.forEach(function (m) { m.classList.add('rv-mask'); });
        var set = { el: el, lines: self.lines };
        lineSets = lineSets.filter(function (s) { return s.el !== el; }).concat(set);
        updateLines(set);
      }
    });
  });
  function updateLines(set) {
    var vh = innerHeight;
    set.lines.forEach(function (line) {
      var r = line.parentNode.getBoundingClientRect();
      var enter = clamp((vh - r.top) / (vh * .42), 0, 1);  // 0 at the bottom edge, 1 a little below mid screen
      var exit = clamp(-r.top / (r.height + 60), 0, 1);     // leaves once it passes the top edge
      var y = (1 - enter) * 100 - exit * 100;
      line.style.transform = 'translate3d(0,' + y.toFixed(2) + '%,0)';
    });
  }
  ScrollTrigger.create({ start: 0, end: 'max', onUpdate: function () { lineSets.forEach(updateLines); }, onRefresh: function () { lineSets.forEach(updateLines); } });

  /* ---------------- fades: in as a block enters, out as it leaves through the top */
  var fades = $$('.rv-fade').map(function (el) {
    var row = el.parentNode.classList.contains('lyrics-thumbs');
    return { el: el, delay: row ? Array.prototype.indexOf.call(el.parentNode.children, el) * 40 : 0 };
  });
  function updateFades() {
    var vh = innerHeight;
    fades.forEach(function (f) {
      var r = f.el.getBoundingClientRect();
      var inn = clamp((vh - r.top - f.delay) / (vh * .3), 0, 1);
      var out = clamp(r.bottom / (vh * .35), 0, 1);
      f.el.style.opacity = Math.min(inn, out).toFixed(3);
    });
  }
  ScrollTrigger.create({ start: 0, end: 'max', onUpdate: updateFades, onRefresh: updateFades });

  /* ---------------- fixed deep pink layer behind the five features */
  function updateLayer() {
    var bgfix = $('.bgfix'), features = $('#features');
    var vh = innerHeight;
    var r = features.getBoundingClientRect();
    var inn = clamp((vh * .72 - r.top) / (vh * .32), 0, 1);  // white until the section is ~70% up, full by 40%
    var out = clamp(r.bottom / (vh * .3), 0, 1);              // the demo panel below paints the same pink
    var o = Math.min(inn, out);
    bgfix.style.opacity = o.toFixed(3);
    html.classList.toggle('dark-layer', o > .5);
  }
  ScrollTrigger.create({ start: 0, end: 'max', onUpdate: updateLayer, onRefresh: updateLayer });

  /* ---------------- orbs: slow drift tied to scroll, brighter over the deep pink */
  var orbs = $('.orbs'), o1 = $('.orbs .o1'), o2 = $('.orbs .o2');
  ScrollTrigger.create({
    start: 0, end: 'max',
    onUpdate: function () {
      var s = scrollY, w = innerWidth / 1440;
      gsap.set(o1, { x: (Math.sin(s / 1500) * 320 - 200) * w, y: (Math.cos(s / 1100) * 80 + 60) * w, scale: 1 + Math.sin(s / 900) * .07 });
      gsap.set(o2, { x: (Math.cos(s / 1300) * 260 + 120) * w, y: (Math.sin(s / 1700) * 120 - 60) * w, scale: 1 - Math.sin(s / 800) * .06 });
      var hero = s < 500;
      orbs.style.opacity = html.classList.contains('dark-layer') ? 1 : (hero ? 0 : .35);
    }
  });

  /* ---------------- letter rows (top) and footer wordmark: opposite drift with scroll */
  $$('.letters .letter-row').forEach(function (row, i) {
    gsap.fromTo(row, { x: function () { return (i ? -2795 : -50) * innerWidth / 1440; } }, {
      x: function () { return (i ? -2436 : -397) * innerWidth / 1440; }, ease: 'none',
      scrollTrigger: { trigger: '.letters', start: 'top bottom', end: 'bottom top', scrub: true, invalidateOnRefresh: true }
    });
  });
  $$('.foot-word .letter-row').forEach(function (row, i) {
    gsap.fromTo(row, { x: function () { return (i ? -150 : -151) * innerWidth / 1440; } }, {
      x: function () { return (i ? -20 : -281) * innerWidth / 1440; }, ease: 'none',
      scrollTrigger: { trigger: '.foot', start: 'top bottom', end: 'max', scrub: true, invalidateOnRefresh: true }
    });
  });

  /* ---------------- use-case marquee rows: their CSS drift plus a scroll offset */
  $$('.uses-row').forEach(function (row, i) {
    gsap.fromTo(row, { x: 0 }, {
      x: function () { return (i ? 1 : -1) * 0.067 * (innerHeight + $('#use-cases').offsetHeight); }, ease: 'none',
      scrollTrigger: { trigger: '#use-cases', start: 'top bottom', end: 'bottom top', scrub: true, invalidateOnRefresh: true }
    });
  });

  /* ---------------- self-host: sticky frame, the card track rises then runs sideways */
  var track = $('.dev-track');
  var devHead = $('.dev-head');
  function devMap(s, d) {
    // s = px scrolled since the section top reached the viewport top; d = desktop?
    var vw = innerWidth, vh = innerHeight, tw = track.scrollWidth, endX = vw - tw;
    if (!d) {
      var total = $('#self-host').offsetHeight - vh;
      var p = clamp((s - 200) / (total - 400), 0, 1);
      return { x: vw + (endX - vw) * p, y: 0, head: 1 - clamp((s - 200) / 900, 0, 1) * .6 };
    }
    var k = vw / 1440;
    var ease = function (t) { return t * t * (3 - 2 * t); };
    var y = vh * (1 - ease(clamp((s - 476) / 2500, 0, 1)));
    var x;
    if (s < 476) x = vw;
    else if (s < 2476) x = vw - (vw - 815 * k) * ((s - 476) / 2000);
    else if (s < 2976) x = 815 * k - (815 - 463) * k * ((s - 2476) / 500);
    else x = 463 * k + (endX - 463 * k) * clamp((s - 2976) / 2065, 0, 1);
    return { x: x, y: y, head: 1 };
  }
  ScrollTrigger.create({
    trigger: '#self-host', start: 'top top', end: 'bottom bottom',
    onUpdate: function () {
      var d = innerWidth >= 992;
      var s = -$('#self-host').getBoundingClientRect().top;
      var m = devMap(s, d);
      gsap.set(track, { x: m.x, y: m.y });
      devHead.style.opacity = m.head;
    },
    onRefresh: function (self) { self.vars.onUpdate(); }
  });

  /* ---------------- hero (desktop): pinned 495px; the title shrinks, the wordmark lands as the logo */
  var mm = gsap.matchMedia();
  mm.add('(min-width: 992px)', function () {
    var title = $('.hero-title-in');
    var split = SplitText.create(title, { type: 'words', wordsClass: 'w' });
    var words = split.words.slice().reverse();
    var k = innerWidth / 1440;
    var wm = $('.hero-wm');
    gsap.set(wm, { x: 28.8, y: 30, scale: 5.472, opacity: 0 });
    var tl = gsap.timeline({ defaults: { ease: 'none' }, scrollTrigger: { trigger: '.hero-track', start: 'top top', end: '+=700', scrub: true } });
    tl.to(title, { scale: .3046, duration: 495 }, 0)
      .to(words, { opacity: 0, filter: 'blur(10px)', duration: 80, stagger: 120 / Math.max(1, words.length - 1) }, 90)
      .fromTo(wm, { opacity: 0 }, { opacity: 1, duration: 150 }, 150)
      .fromTo(wm, { scale: 5.472 }, { scale: 3.93, duration: 200 }, 0)
      .to(wm, { scale: 1, duration: 240 }, 200)
      .fromTo(wm, { y: 30 }, { y: 9, duration: 150 }, 300)
      .to(wm, { opacity: 0, duration: 50 }, 470)
      // the title box shrinks too, so the menu under it rises with it
      .fromTo('.hero-menu', { x: 0, y: 0 }, { x: 43.8 * k, y: -(106 + 137 * k), duration: 495 }, 0)
      .fromTo('.hero-copy', { y: 450, opacity: 0 }, { y: 0, opacity: 1, duration: 200 }, 0)
      .fromTo('.hero-img', { y: 0 }, { y: -300, duration: 300 }, 0)
      .to('.hero-img', { y: -383, duration: 195, ease: 'power2.out' }, 300)
      .fromTo('.arc.a1', { x: 0, y: 0 }, { x: 340 * k, y: -73, duration: 300 }, 0)
      .to('.arc.a1', { x: 562 * k, y: -90, duration: 300 }, 300)
      .fromTo('.arc.a2', { x: 0, y: 0 }, { x: -310 * k, y: 154, duration: 300 }, 0)
      .to('.arc.a2', { x: -511 * k, y: 189, duration: 300 }, 300)
      .fromTo('.wm', { opacity: 1 }, { opacity: .1, duration: 300 }, 0)
      .to('.wm', { opacity: 0, duration: 100 }, 300)
      .set({}, {}, 700);
    return function () { split.revert(); gsap.set(wm, { clearProps: 'all' }); };
  });

  /* ---------------- small loops: the lyric line moves on, the scan bar fills */
  var demoTimer = setInterval(function () {
    var view = $('.demo-view.is-on');
    if (!view) return;
    var lis = $$('li', view);
    var i = lis.findIndex(function (li) { return li.classList.contains('is-cur'); });
    lis.forEach(function (li) { li.classList.remove('is-cur'); });
    lis[(i + 1) % lis.length].classList.add('is-cur');
  }, 2200);
  gsap.fromTo('.log-track i', { scaleX: 0 }, { scaleX: 1, duration: 6, ease: 'none', repeat: -1, repeatDelay: 1.2 });
  window.addEventListener('pagehide', function () { clearInterval(demoTimer); });

  /* ---------------- FAQ rows fade in one after another */
  gsap.from('.qa', { opacity: 0, y: 12, duration: .6, ease: 'power2.out', stagger: .06,
    scrollTrigger: { trigger: '.faq-panel', start: 'top 85%', once: true } });

  if (document.fonts && document.fonts.ready) document.fonts.ready.then(function () { ScrollTrigger.refresh(); });
  addEventListener('load', function () { ScrollTrigger.refresh(); });
})();
