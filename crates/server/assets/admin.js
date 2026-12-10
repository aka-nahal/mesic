// Mesic admin: theme, sidebar drawer, menus, command palette, toasts, confirm dialogs, loading
// feedback, htmx glue, responsive tables, the drag-and-drop uploader and small helpers.
// No inline scripts or styles (CSP): everything hooks onto classes and data- attributes.
// Public API: window.Mesic = { toast(msg, type), confirm(msg, opts) -> Promise<bool>, setTheme(pref) }.
(function () {
  "use strict";
  var doc = document, root = doc.documentElement;

  function store(k, v) {
    try {
      if (v === undefined) return localStorage.getItem(k);
      if (v === null) localStorage.removeItem(k); else localStorage.setItem(k, v);
    } catch (e) { /* storage blocked */ }
    return null;
  }
  function el(tag, cls, text) {
    var n = doc.createElement(tag);
    if (cls) n.className = cls;
    if (text != null) n.textContent = text;
    return n;
  }
  function icon(name) { var s = el("span", "i i-" + name); s.setAttribute("aria-hidden", "true"); return s; }
  function each(sel, fn, scope) { Array.prototype.forEach.call((scope || doc).querySelectorAll(sel), fn); }
  var narrowMq = window.matchMedia("(max-width: 760px)");
  var darkMq = window.matchMedia("(prefers-color-scheme: dark)");

  // ---------- theme: system / light / dark, saved in localStorage (theme.js applies it early) ----------
  function applyTheme(pref) {
    if (pref === "light" || pref === "dark") root.setAttribute("data-theme", pref);
    else { pref = "system"; root.removeAttribute("data-theme"); }
    var dark = pref === "dark" || (pref === "system" && darkMq.matches);
    each("[data-theme-set]", function (b) {
      b.setAttribute("aria-checked", String(b.getAttribute("data-theme-set") === pref));
    });
    each('meta[name="theme-color"]', function (m) { m.setAttribute("content", dark ? "#0f0d10" : "#faf9fb"); });
  }
  function setTheme(pref) {
    store("mesic.theme", pref === "light" || pref === "dark" ? pref : null);
    applyTheme(pref);
  }
  darkMq.addEventListener && darkMq.addEventListener("change", function () { applyTheme(store("mesic.theme")); });
  doc.addEventListener("click", function (e) {
    var b = e.target.closest && e.target.closest("[data-theme-set]");
    if (b) setTheme(b.getAttribute("data-theme-set"));
    var t = e.target.closest && e.target.closest("[data-theme-toggle]");
    if (t) {
      var dark = root.getAttribute("data-theme") === "dark" || (!root.hasAttribute("data-theme") && darkMq.matches);
      setTheme(dark ? "light" : "dark");
    }
  });

  // ---------- sidebar: collapsible rail on desktop, drawer on phones ----------
  var lastFocus = null;
  function drawerOpen() { return doc.body.classList.contains("drawer-open"); }
  function setDrawer(open) {
    var side = doc.getElementById("sidebar"), scrim = doc.querySelector(".scrim"), frame = doc.querySelector(".frame");
    if (!side) return;
    doc.body.classList.toggle("drawer-open", open);
    if (scrim) scrim.hidden = !open;
    if (frame) frame.inert = open;
    syncToggle();
    if (open) {
      lastFocus = doc.activeElement;
      var first = side.querySelector(".nav a.on") || side.querySelector("a, button");
      if (first) setTimeout(function () { first.focus(); }, 50);
    } else if (lastFocus && lastFocus.focus) { lastFocus.focus(); lastFocus = null; }
  }
  function syncToggle() {
    each("[data-sidebar-toggle]", function (b) {
      var expanded = narrowMq.matches ? drawerOpen() : root.getAttribute("data-sidebar") !== "collapsed";
      b.setAttribute("aria-expanded", String(expanded));
    });
  }
  doc.addEventListener("click", function (e) {
    if (!e.target.closest) return;
    if (e.target.closest("[data-sidebar-toggle]")) {
      if (narrowMq.matches) setDrawer(!drawerOpen());
      else {
        var collapsed = root.getAttribute("data-sidebar") === "collapsed";
        if (collapsed) root.removeAttribute("data-sidebar"); else root.setAttribute("data-sidebar", "collapsed");
        store("mesic.sidebar", collapsed ? null : "collapsed");
        syncToggle();
      }
    } else if (e.target.closest("[data-drawer-close]")) setDrawer(false);
  });
  narrowMq.addEventListener && narrowMq.addEventListener("change", function () { if (!narrowMq.matches && drawerOpen()) setDrawer(false); syncToggle(); });

  // ---------- dropdown menus: <div class="menu"><button data-menu-button aria-controls=id> + <div class="menu-list" id hidden> ----------
  function menuOf(btn) {
    var id = btn.getAttribute("aria-controls");
    return (id && doc.getElementById(id)) || btn.nextElementSibling;
  }
  function menuItems(list) { return Array.prototype.slice.call(list.querySelectorAll('[role^="menuitem"], .menu-item, a, button')); }
  function closeMenus(except, refocus) {
    each("[data-menu-button][aria-expanded=true]", function (b) {
      if (b === except) return;
      b.setAttribute("aria-expanded", "false");
      var l = menuOf(b);
      if (l) l.hidden = true;
      if (refocus) b.focus();
    });
  }
  doc.addEventListener("click", function (e) {
    var b = e.target.closest && e.target.closest("[data-menu-button]");
    if (b) {
      var list = menuOf(b), open = b.getAttribute("aria-expanded") === "true";
      closeMenus(b);
      b.setAttribute("aria-expanded", String(!open));
      if (list) {
        list.hidden = open;
        if (!open) {
          var items = menuItems(list), cur = list.querySelector('[aria-checked="true"]') || items[0];
          if (cur && e.detail === 0) cur.focus(); // keyboard activation: move into the menu
        }
      }
      return;
    }
    var inMenu = e.target.closest && e.target.closest(".menu-list");
    if (!inMenu || e.target.closest("[role^=menuitem], .menu-item")) closeMenus(null, !!inMenu);
  });
  doc.addEventListener("keydown", function (e) {
    var list = e.target.closest && e.target.closest(".menu-list");
    if (!list) return;
    var items = menuItems(list), i = items.indexOf(e.target);
    if (e.key === "ArrowDown") { e.preventDefault(); items[(i + 1) % items.length].focus(); }
    else if (e.key === "ArrowUp") { e.preventDefault(); items[(i - 1 + items.length) % items.length].focus(); }
    else if (e.key === "Home") { e.preventDefault(); items[0].focus(); }
    else if (e.key === "End") { e.preventDefault(); items[items.length - 1].focus(); }
    else if (e.key === "Tab") closeMenus();
  });

  // ---------- toasts ----------
  var recent = {};
  function toast(msg, type, opts) {
    if (!msg) return null;
    type = type || "ok";
    opts = opts || {};
    var key = type + ":" + msg;
    if (recent[key]) return null; // the same message is already showing
    var box = doc.getElementById("toasts");
    if (!box) { box = el("div", "toasts"); box.id = "toasts"; box.setAttribute("aria-live", "polite"); doc.body.appendChild(box); }
    var t = el("div", "toast " + type);
    if (type === "err") t.setAttribute("role", "alert");
    var ic = el("span", "flash-icon"); ic.setAttribute("aria-hidden", "true");
    var close = el("button", "flash-close"); close.type = "button"; close.setAttribute("aria-label", "Dismiss");
    close.appendChild(icon("x"));
    t.appendChild(ic); t.appendChild(el("span", "toast-text", msg)); t.appendChild(close);
    box.appendChild(t);
    recent[key] = true;
    var timer;
    function dismiss() {
      clearTimeout(timer);
      delete recent[key];
      t.classList.add("leaving");
      setTimeout(function () { t.remove(); }, 220);
    }
    close.addEventListener("click", dismiss);
    var ms = opts.timeout != null ? opts.timeout : (type === "err" ? 9000 : 5000);
    function arm() { if (ms > 0) timer = setTimeout(dismiss, ms); }
    t.addEventListener("mouseenter", function () { clearTimeout(timer); });
    t.addEventListener("mouseleave", arm);
    arm();
    return dismiss;
  }
  // HX-Trigger: {"toast": "Saved"} or {"toast": {"message": "...", "type": "err"}}; also CustomEvent "mesic:toast".
  function onToastEvent(e) {
    var d = e.detail;
    if (d && d.value !== undefined) d = d.value;
    if (typeof d === "string") toast(d);
    else if (d) toast(d.message || d.msg, d.type);
  }
  doc.addEventListener("toast", onToastEvent);
  doc.addEventListener("mesic:toast", onToastEvent);
  // <div data-toast="Saved" data-toast-type="ok" hidden></div> in a page or swapped fragment shows a toast once.
  function scanToasts(scope) {
    each("[data-toast]:not(button):not(a)", function (n) {
      toast(n.getAttribute("data-toast"), n.getAttribute("data-toast-type") || "ok");
      n.removeAttribute("data-toast");
    }, scope);
  }
  // [data-dismiss] removes its flash / callout / [data-dismissible] parent.
  doc.addEventListener("click", function (e) {
    var b = e.target.closest && e.target.closest("[data-dismiss]");
    if (!b) return;
    var box = b.closest(".flash, .callout, [data-dismissible]");
    if (!box) return;
    box.classList.add("leaving");
    setTimeout(function () { box.remove(); }, 200);
  });

  // ---------- confirm dialog (styled, replaces window.confirm) ----------
  var dlg = null;
  function confirmDialog(message, opts) {
    opts = opts || {};
    if (!window.HTMLDialogElement || !doc.createElement("dialog").showModal) {
      return Promise.resolve(window.confirm(message));
    }
    if (!dlg) {
      dlg = el("dialog", "modal confirm");
      dlg.setAttribute("aria-labelledby", "cf-title");
      dlg.setAttribute("aria-describedby", "cf-text");
      var f = el("form"); f.method = "dialog";
      var body = el("div", "modal-body");
      var ic = el("span", "modal-icon"); ic.appendChild(icon("alert"));
      var txt = el("div");
      var h = el("h2", "modal-title"); h.id = "cf-title";
      var p = el("p"); p.id = "cf-text";
      txt.appendChild(h); txt.appendChild(p);
      body.appendChild(ic); body.appendChild(txt);
      var foot = el("div", "modal-foot");
      var no = el("button", "btn", "Cancel"); no.value = "cancel"; no.type = "submit";
      var yes = el("button", "btn primary", "Confirm"); yes.value = "ok"; yes.type = "submit";
      foot.appendChild(no); foot.appendChild(yes);
      f.appendChild(body); f.appendChild(foot); dlg.appendChild(f);
      doc.body.appendChild(dlg);
      dlg.addEventListener("click", function (e) { if (e.target === dlg) dlg.close("cancel"); }); // backdrop
    }
    var danger = !!opts.danger;
    dlg.querySelector(".modal-icon").className = "modal-icon" + (danger ? " danger" : "");
    dlg.querySelector("#cf-title").textContent = opts.title || (danger ? "Are you sure?" : "Please confirm");
    dlg.querySelector("#cf-text").textContent = message;
    var yesBtn = dlg.querySelector('button[value="ok"]'), noBtn = dlg.querySelector('button[value="cancel"]');
    yesBtn.textContent = opts.ok || "Confirm";
    yesBtn.className = "btn " + (danger ? "danger solid" : "primary");
    dlg.returnValue = "";
    dlg.showModal();
    (danger ? noBtn : yesBtn).focus();
    return new Promise(function (resolve) {
      dlg.addEventListener("close", function done() {
        dlg.removeEventListener("close", done);
        resolve(dlg.returnValue === "ok");
      });
    });
  }
  function confirmOpts(src, submitter) {
    var label = submitter && (submitter.getAttribute("data-confirm-ok") || submitter.textContent.trim());
    return {
      title: src.getAttribute("data-confirm-title") || undefined,
      ok: src.getAttribute("data-confirm-ok") || (label && label.length < 28 ? label : undefined),
      danger: src.hasAttribute("data-confirm-danger") || !!(submitter && submitter.classList.contains("danger"))
    };
  }
  // <form data-confirm="..."> or <button data-confirm="..."> (also with form="id") asks before submitting.
  doc.addEventListener("submit", function (e) {
    var form = e.target, sub = e.submitter || null;
    var src = (sub && sub.hasAttribute("data-confirm")) ? sub : (form.hasAttribute("data-confirm") ? form : null);
    if (!src || form._mesicConfirmed) { form._mesicConfirmed = false; return; }
    e.preventDefault();
    e.stopImmediatePropagation();
    confirmDialog(src.getAttribute("data-confirm"), confirmOpts(src, sub || form.querySelector("[type=submit], button:not([type])"))).then(function (ok) {
      if (!ok) return;
      form._mesicConfirmed = true;
      if (form.requestSubmit) form.requestSubmit(sub && sub.form === form ? sub : undefined);
      else form.submit();
    });
  }, true);
  // <a data-confirm="..."> links too.
  doc.addEventListener("click", function (e) {
    var a = e.target.closest && e.target.closest("a[data-confirm]");
    if (!a || a._mesicConfirmed) { if (a) a._mesicConfirmed = false; return; }
    e.preventDefault();
    confirmDialog(a.getAttribute("data-confirm"), confirmOpts(a, a)).then(function (ok) {
      if (ok) { a._mesicConfirmed = true; a.click(); }
    });
  }, true);
  // hx-confirm uses the same dialog.
  doc.addEventListener("htmx:confirm", function (e) {
    if (!e.detail || !e.detail.question) return;
    e.preventDefault();
    var elt = e.detail.elt;
    confirmDialog(e.detail.question, confirmOpts(elt, elt)).then(function (ok) { if (ok) e.detail.issueRequest(true); });
  });

  // ---------- loading feedback: top bar + busy buttons ----------
  var bar = null, pending = 0, barTimer;
  function barEl() { return bar || (bar = doc.getElementById("loadbar")); }
  function startBar() {
    var b = barEl(); if (!b) return;
    clearTimeout(barTimer);
    b.classList.remove("done");
    void b.offsetWidth; // restart the transition
    b.classList.add("on");
  }
  function endBar() {
    var b = barEl(); if (!b) return;
    b.classList.remove("on");
    b.classList.add("done");
    barTimer = setTimeout(function () { b.classList.remove("done"); }, 600);
  }
  function resetBusy() {
    pending = 0;
    var b = barEl(); if (b) b.classList.remove("on", "done");
    each(".is-loading", function (n) { n.classList.remove("is-loading"); n.removeAttribute("aria-busy"); });
  }
  window.addEventListener("pageshow", resetBusy);
  // Full page navigations: same-origin links and plain form posts.
  doc.addEventListener("click", function (e) {
    if (e.defaultPrevented || e.button !== 0 || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return;
    var a = e.target.closest && e.target.closest("a[href]");
    if (!a || a.target || a.hasAttribute("download") || a.hasAttribute("hx-get") || a.hasAttribute("data-confirm")) return;
    var href = a.getAttribute("href");
    if (!href || href.charAt(0) === "#" || a.origin !== location.origin) return;
    if (a.pathname === location.pathname && a.search === location.search && a.hash) return;
    startBar();
  });
  doc.addEventListener("submit", function (e) {
    var form = e.target, sub = e.submitter;
    setTimeout(function () {
      if (e.defaultPrevented || form.hasAttribute("hx-post") || form.hasAttribute("hx-get") || form.method === "dialog") return;
      if ((form.getAttribute("target") || "") !== "") return;
      startBar();
      if (sub && sub.tagName === "BUTTON" && !sub.hasAttribute("data-no-busy")) {
        sub.classList.add("is-loading");
        sub.setAttribute("aria-busy", "true");
        setTimeout(function () { sub.classList.remove("is-loading"); sub.removeAttribute("aria-busy"); }, 20000);
      }
    }, 0);
  });

  // ---------- htmx glue ----------
  function isPolling(elt) {
    var t = elt && elt.getAttribute && elt.getAttribute("hx-trigger");
    return !!(t && /(^|[\s,])every\s/.test(t));
  }
  function isQuiet(elt) { return isPolling(elt) || !!(elt && elt.closest && elt.closest("[data-quiet]")); }
  // Polling pauses while the tab is hidden (opt out with data-poll-hidden). When the tab is shown
  // again "mesic:visible" fires on <body>: add `mesic:visible from:body` to hx-trigger to refresh at once.
  doc.addEventListener("htmx:beforeRequest", function (e) {
    var elt = e.detail && e.detail.elt;
    if (doc.hidden && isPolling(elt) && !elt.hasAttribute("data-poll-hidden")) { e.preventDefault(); return; }
    if (!isQuiet(elt)) { pending++; startBar(); }
  });
  doc.addEventListener("htmx:afterRequest", function (e) {
    if (isQuiet(e.detail && e.detail.elt)) return;
    pending = Math.max(0, pending - 1);
    if (!pending) endBar();
  });
  doc.addEventListener("visibilitychange", function () {
    if (!doc.hidden && window.htmx) window.htmx.trigger(doc.body, "mesic:visible");
  });
  function toLogin(xhr) {
    return !!(xhr && xhr.responseURL && /\/admin\/login(?:[?#]|$)/.test(xhr.responseURL));
  }
  // Resolves true when the admin session is gone (a page request lands on the login page).
  function sessionGone() {
    if (!window.fetch) return Promise.resolve(false);
    return fetch("/admin/upload", { credentials: "same-origin", cache: "no-store" })
      .then(function (r) { return /\/admin\/login(?:[?#]|$)/.test(r.url); }, function () { return false; });
  }
  // An expired session redirects htmx requests to the login page: go there instead of swapping it in.
  doc.addEventListener("htmx:beforeSwap", function (e) {
    if (toLogin(e.detail.xhr) && location.pathname !== "/admin/login") {
      e.detail.shouldSwap = false;
      location.assign("/admin/login");
    }
  });
  var failedQuiet = false;
  doc.addEventListener("htmx:responseError", function (e) {
    var elt = e.detail.elt, s = e.detail.xhr ? e.detail.xhr.status : 0;
    if (isQuiet(elt)) { if (failedQuiet) return; failedQuiet = true; }
    toast("Request failed" + (s ? " (" + s + ")" : "") + ". Try again or check the logs.", "err");
  });
  doc.addEventListener("htmx:sendError", function (e) {
    if (isQuiet(e.detail.elt)) { if (failedQuiet) return; failedQuiet = true; }
    toast("Network error: the server could not be reached.", "err");
  });
  doc.addEventListener("htmx:afterOnLoad", function (e) {
    if (isQuiet(e.detail.elt) && e.detail.successful) failedQuiet = false;
  });
  doc.addEventListener("htmx:load", function (e) { enhance(e.detail.elt); });

  // ---------- command palette (Ctrl/Cmd+K or "/") ----------
  var pal = null, palItems = [], palSel = 0;
  function navEntries() {
    var out = [], group = "";
    each(".side .nav > *", function (n) {
      if (n.classList.contains("nav-group")) { group = n.textContent.trim(); return; }
      if (n.tagName !== "A") return;
      var key = n.getAttribute("href").replace(/^\/admin\/?/, "") || "dashboard";
      out.push({ label: n.textContent.trim(), group: group || "Overview", icon: key, href: n.getAttribute("href") });
    });
    out.push({ label: "Start a library scan", group: "Action", icon: "scan", run: function () {
      var f = doc.querySelector('.topbar form[action="/admin/scan"]'); if (f) f.requestSubmit(); else location.assign("/admin/scan");
    } });
    out.push({ label: "Run the setup wizard", group: "Action", icon: "bolt", href: "/admin/setup" });
    out.push({ label: "Light theme", group: "Theme", icon: "sun", run: function () { setTheme("light"); } });
    out.push({ label: "Dark theme", group: "Theme", icon: "moon", run: function () { setTheme("dark"); } });
    out.push({ label: "System theme", group: "Theme", icon: "monitor", run: function () { setTheme("system"); } });
    out.push({ label: "Log out", group: "Account", icon: "logout", run: function () {
      var f = doc.querySelector('form[action="/admin/logout"]'); if (f) f.requestSubmit();
    } });
    return out;
  }
  function openPalette() {
    if (!window.HTMLDialogElement) return;
    if (!pal) {
      pal = el("dialog", "modal palette");
      pal.setAttribute("aria-label", "Jump to");
      var top = el("div", "palette-search");
      top.appendChild(icon("search"));
      var inp = el("input"); inp.type = "text"; inp.placeholder = "Jump to a page or action…";
      inp.setAttribute("aria-label", "Search pages and actions"); inp.setAttribute("role", "combobox");
      inp.setAttribute("aria-controls", "pal-list"); inp.setAttribute("aria-expanded", "true"); inp.setAttribute("autocomplete", "off");
      top.appendChild(inp);
      var list = el("ul", "palette-list"); list.id = "pal-list"; list.setAttribute("role", "listbox");
      var foot = el("div", "palette-foot");
      [["↑", ""], ["↓", " to move"], ["Enter", " to open"], ["Esc", " to close"]].forEach(function (k) {
        foot.appendChild(el("span", "kbd", k[0]));
        if (k[1]) foot.appendChild(el("span", null, k[1]));
      });
      pal.appendChild(top); pal.appendChild(list); pal.appendChild(foot);
      doc.body.appendChild(pal);
      inp.addEventListener("input", function () { renderPalette(inp.value); });
      inp.addEventListener("keydown", function (e) {
        if (e.key === "ArrowDown") { e.preventDefault(); selPalette(palSel + 1); }
        else if (e.key === "ArrowUp") { e.preventDefault(); selPalette(palSel - 1); }
        else if (e.key === "Enter") { e.preventDefault(); runPalette(palSel); }
      });
      list.addEventListener("click", function (e) {
        var li = e.target.closest("li[data-i]"); if (li) runPalette(Number(li.getAttribute("data-i")));
      });
      list.addEventListener("mousemove", function (e) {
        var li = e.target.closest("li[data-i]"); if (li) selPalette(Number(li.getAttribute("data-i")), true);
      });
      pal.addEventListener("click", function (e) { if (e.target === pal) pal.close(); });
    }
    var input = pal.querySelector("input");
    input.value = "";
    renderPalette("");
    closeMenus();
    pal.showModal();
    input.focus();
  }
  function renderPalette(q) {
    var list = pal.querySelector(".palette-list");
    q = q.trim().toLowerCase();
    // Rank: label starts with the query, then contains it, then group contains it, then a loose
    // in-order match of the letters in the label.
    function score(it) {
      if (!q) return it.group === "Theme" || it.group === "Account" ? 0 : 1;
      var l = it.label.toLowerCase();
      if (l.indexOf(q) === 0) return 4;
      if (l.indexOf(" " + q) >= 0) return 3.5;
      if (l.indexOf(q) >= 0) return 3;
      if (it.group.toLowerCase().indexOf(q) >= 0) return 2;
      for (var i = 0, j = 0; j < l.length && i < q.length; j++) if (l[j] === q[i]) i++;
      return i === q.length ? 1 : 0;
    }
    palItems = navEntries().map(function (it, n) { return { it: it, s: score(it), n: n }; })
      .filter(function (x) { return x.s > 0; })
      .sort(function (a, b) { return b.s - a.s || a.n - b.n; })
      .map(function (x) { return x.it; });
    list.textContent = "";
    palItems.forEach(function (it, i) {
      var li = el("li"); li.id = "pal-" + i; li.setAttribute("role", "option"); li.setAttribute("data-i", i);
      li.appendChild(icon(it.icon)); li.appendChild(el("span", null, it.label)); li.appendChild(el("span", "grp", it.group));
      list.appendChild(li);
    });
    if (!palItems.length) list.appendChild(el("li", "none", "Nothing found"));
    selPalette(0);
  }
  function selPalette(i, noScroll) {
    if (!palItems.length) return;
    palSel = (i + palItems.length) % palItems.length;
    each(".palette-list li[data-i]", function (li) {
      var on = Number(li.getAttribute("data-i")) === palSel;
      li.setAttribute("aria-selected", String(on));
      if (on && !noScroll) li.scrollIntoView({ block: "nearest" });
    }, pal);
    pal.querySelector("input").setAttribute("aria-activedescendant", "pal-" + palSel);
  }
  function runPalette(i) {
    var it = palItems[i]; if (!it) return;
    pal.close();
    if (it.run) it.run();
    else { startBar(); location.assign(it.href); }
  }
  doc.addEventListener("click", function (e) {
    if (e.target.closest && e.target.closest("[data-palette-open]")) { e.preventDefault(); openPalette(); }
  });
  doc.addEventListener("keydown", function (e) {
    var typing = /^(INPUT|TEXTAREA|SELECT)$/.test(e.target.tagName) || e.target.isContentEditable;
    if ((e.key === "k" || e.key === "K") && (e.ctrlKey || e.metaKey) && doc.querySelector(".side .nav")) {
      e.preventDefault();
      if (pal && pal.open) pal.close(); else openPalette();
    } else if (e.key === "/" && !typing && !e.ctrlKey && !e.metaKey && doc.querySelector(".side .nav") && !(pal && pal.open)) {
      e.preventDefault();
      openPalette();
    } else if (e.key === "Escape") {
      if (doc.querySelector("[data-menu-button][aria-expanded=true]")) closeMenus(null, true);
      else if (drawerOpen()) setDrawer(false);
    }
  });

  // ---------- page helpers ----------
  // <input type="checkbox" class="select-all" data-group="name"> toggles the checkboxes named `name`.
  doc.addEventListener("change", function (e) {
    var t = e.target;
    if (!t.classList || !t.classList.contains("select-all")) return;
    var name = t.getAttribute("data-group");
    each('input[type=checkbox][name="' + name + '"]', function (b) { if (!b.disabled) b.checked = t.checked; });
  });

  // <button data-copy="id"> copies the value (input) or text of element #id.
  doc.addEventListener("click", function (e) {
    var b = e.target.closest && e.target.closest("button[data-copy]");
    if (!b) return;
    var t = doc.getElementById(b.getAttribute("data-copy"));
    if (!t) return;
    var text = t.value != null ? t.value : t.textContent;
    function done(ok) {
      toast(ok ? "Copied to the clipboard." : "Press Ctrl+C to copy.", ok ? "ok" : "info", { timeout: 2500 });
      if (!b._label) b._label = b.innerHTML;
      b.textContent = ok ? "Copied" : "Press Ctrl+C";
      setTimeout(function () { b.innerHTML = b._label; }, 1500);
    }
    function fallback() {
      if (t.select) t.select();
      else {
        var r = doc.createRange();
        r.selectNodeContents(t);
        var sel = window.getSelection();
        sel.removeAllRanges();
        sel.addRange(r);
      }
      var ok = false;
      try { ok = doc.execCommand("copy"); } catch (err) { /* unsupported */ }
      done(ok);
    }
    if (navigator.clipboard && window.isSecureContext) {
      navigator.clipboard.writeText(text).then(function () { done(true); }, fallback);
    } else fallback();
  });

  // table.responsive: give every cell its column name (data-label) for the stacked phone layout.
  function labelTables(scope) {
    var tables = [];
    if (scope.matches && scope.matches("table.responsive")) tables.push(scope);
    each("table.responsive", function (t) { tables.push(t); }, scope);
    tables.forEach(function (t) {
      if (!t.tHead || !t.tHead.rows.length) return;
      var heads = [];
      Array.prototype.forEach.call(t.tHead.rows[0].cells, function (th) {
        var label = th.getAttribute("data-label");
        if (label == null) label = th.textContent.trim();
        for (var k = 0; k < (th.colSpan || 1); k++) heads.push(label);
      });
      Array.prototype.forEach.call(t.tBodies, function (tb) {
        Array.prototype.forEach.call(tb.rows, function (tr) {
          var col = 0;
          Array.prototype.forEach.call(tr.cells, function (td) {
            if (!td.hasAttribute("data-label") && td.colSpan < heads.length) td.setAttribute("data-label", heads[col] || "");
            col += td.colSpan || 1;
          });
        });
      });
    });
  }
  // <div class="meter" data-value="40"> width without inline styles.
  function meters(scope) {
    each(".meter[data-value]", function (m) {
      var v = Math.max(0, Math.min(100, Number(m.getAttribute("data-value")) || 0));
      m.style.setProperty("--v", v);
      m.setAttribute("role", "progressbar");
      m.setAttribute("aria-valuenow", v); m.setAttribute("aria-valuemin", 0); m.setAttribute("aria-valuemax", 100);
    }, scope);
  }
  function enhance(scope) {
    if (!scope || !scope.querySelectorAll) return;
    labelTables(scope);
    meters(scope);
    scanToasts(scope);
  }

  // ---------- uploader ----------
  function fmtSize(n) {
    var u = ["B", "KB", "MB", "GB"], i = 0;
    while (n >= 1024 && i < u.length - 1) { n /= 1024; i++; }
    return (i ? n.toFixed(1) : n) + " " + u[i];
  }

  function initUpload() {
    var drop = doc.getElementById("drop");
    if (!drop || drop.getAttribute("data-ready")) return;
    drop.setAttribute("data-ready", "1");
    var input = doc.getElementById("files");
    var list = doc.getElementById("uploads");
    var summary = doc.getElementById("summary");
    var exts = (drop.getAttribute("data-exts") || "").split(",");
    var max = Number(drop.getAttribute("data-max"));
    var queue = [], active = 0, ok = 0, failed = 0, expired = false;

    drop.addEventListener("click", function () { input.click(); });
    drop.addEventListener("keydown", function (e) {
      if (e.key === "Enter" || e.key === " ") { e.preventDefault(); input.click(); }
    });
    ["dragenter", "dragover"].forEach(function (ev) {
      drop.addEventListener(ev, function (e) { e.preventDefault(); drop.classList.add("over"); });
    });
    ["dragleave", "drop"].forEach(function (ev) {
      drop.addEventListener(ev, function (e) { e.preventDefault(); drop.classList.remove("over"); });
    });
    drop.addEventListener("drop", function (e) { add(e.dataTransfer.files); });
    input.addEventListener("change", function () { add(input.files); input.value = ""; });

    function add(files) {
      if (expired) return;
      for (var i = 0; i < files.length; i++) {
        var f = files[i];
        var row = el("div", "up");
        var name = el("div", "n", f.name);
        name.title = f.name;
        var size = el("div", "st", fmtSize(f.size));
        var right = el("div");
        var bar = el("div", "bar");
        var fill = el("div");
        bar.appendChild(fill);
        var st = el("div", "st", "queued");
        right.appendChild(bar);
        right.appendChild(st);
        row.appendChild(name); row.appendChild(size); row.appendChild(right);
        list.appendChild(row);
        var item = { file: f, bar: bar, fill: fill, st: st };
        var ext = (f.name.split(".").pop() || "").toLowerCase();
        if (f.name.indexOf(".") < 0 || exts.indexOf(ext) < 0) { fail(item, "not an audio file"); continue; }
        if (f.size > max) { fail(item, "too large"); continue; }
        queue.push(item);
      }
      summary.textContent = "";
      pump();
    }

    function fail(item, msg) {
      failed++;
      item.bar.classList.add("fail");
      item.st.className = "st err";
      item.st.textContent = msg;
    }

    function pump() {
      while (!expired && active < 2 && queue.length) start(queue.shift());
      if (!active && !queue.length && (ok || failed)) {
        summary.textContent = "";
        summary.appendChild(el("span", null, ok + " uploaded, " + failed + " failed. "));
        if (ok) {
          summary.appendChild(el("span", "muted", "A library scan was started; new tracks appear when it finishes. "));
          var a = el("a", null, "Open library →");
          a.href = "/admin/library";
          summary.appendChild(a);
          toast(ok + (ok === 1 ? " file" : " files") + " uploaded." + (failed ? " " + failed + " failed." : ""), failed ? "warn" : "ok");
        }
      }
    }

    // The session ran out: XHR follows the redirect to the login page (status 200, responseURL
    // /admin/login), so a 302 is never seen. Stop the queue and send the user to log in.
    function sessionExpired(item) {
      if (expired) { fail(item, "session expired"); return; }
      expired = true;
      fail(item, "session expired");
      while (queue.length) fail(queue.shift(), "not sent: session expired");
      toast("Your session expired. Log in again, then upload the remaining files.", "err", { timeout: 0 });
      setTimeout(function () { location.assign("/admin/login"); }, 2500);
    }

    function start(item) {
      active++;
      item.st.textContent = "0%";
      var xhr = new XMLHttpRequest();
      xhr.open("POST", "/admin/upload?name=" + encodeURIComponent(item.file.name));
      xhr.setRequestHeader("Content-Type", "application/octet-stream");
      xhr.upload.onprogress = function (e) {
        if (!e.lengthComputable) return;
        var p = Math.round((e.loaded / e.total) * 100);
        item.fill.style.width = p + "%";
        item.st.textContent = p < 100 ? p + "%" : "processing…";
      };
      xhr.onload = function () {
        active--;
        if (toLogin(xhr) || xhr.status === 401) { sessionExpired(item); pump(); return; }
        if (xhr.status === 201) {
          ok++;
          var r = {};
          try { r = JSON.parse(xhr.responseText); } catch (e) { /* ignore */ }
          item.fill.style.width = "100%";
          item.bar.classList.add("done");
          item.st.className = "st ok";
          item.st.textContent = "done" + (r.path ? " → " + r.path : "");
        } else {
          var msg = "failed (" + xhr.status + ")";
          try { msg = JSON.parse(xhr.responseText).error || msg; } catch (e) { /* ignore */ }
          fail(item, msg);
        }
        pump();
      };
      // A logged-out upload is answered with a redirect before the body is read, which the browser
      // usually reports as a network error: ask the server whether the session is still valid.
      xhr.onerror = function () {
        active--;
        sessionGone().then(function (gone) {
          if (gone) sessionExpired(item); else fail(item, "network error");
          pump();
        });
      };
      xhr.send(item.file);
    }
  }

  // Entrance animations are scoped to body.enter (admin.css). Drop the class once they have
  // played so HTMX polling, SSE and search swaps don't replay them.
  function settle() {
    setTimeout(function () { doc.body.classList.remove("enter"); }, 1200);
  }

  function init() {
    applyTheme(store("mesic.theme"));
    syncToggle();
    enhance(doc.body);
    initUpload();
    settle();
  }
  window.Mesic = { toast: toast, confirm: confirmDialog, setTheme: setTheme };
  if (doc.readyState === "loading") doc.addEventListener("DOMContentLoaded", init);
  else init();
})();

// === pages: overview (begin) ===
// === pages: overview (end) ===

// === pages: library (begin) ===
// === pages: library (end) ===

// === pages: people (begin) ===
// === pages: people (end) ===

// === pages: system (begin) ===
// === pages: system (end) ===
