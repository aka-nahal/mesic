// Mesic admin: theme, sidebar drawer, menus, command palette, toasts, confirm dialogs, loading
// feedback, htmx glue, responsive tables, the drag-and-drop uploader and small helpers.
// No inline scripts or styles (CSP): everything hooks onto classes and data- attributes.
// Public API: window.Mesic = { syncSelectAll(), toast(msg, type), confirm(msg, opts) -> Promise<bool>, setTheme(pref) }.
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

  // ---------- modal dialogs: keep Tab inside the open dialog, give focus back on close ----------
  // Native modal dialogs make the page inert, but Tab can still leave to the browser UI / <body>.
  function topModal() {
    var open = Array.prototype.filter.call(doc.querySelectorAll("dialog[open]"), function (d) {
      try { return d.matches(":modal"); } catch (err) { return true; }
    });
    return open[open.length - 1] || null;
  }
  function tabbables(box) {
    var sel = 'a[href], button:not([disabled]), input:not([disabled]):not([type=hidden]), select:not([disabled]), textarea:not([disabled]), summary, [tabindex]:not([tabindex="-1"])';
    return Array.prototype.filter.call(box.querySelectorAll(sel), function (n) {
      if (n.tabIndex < 0 || n.closest("[hidden], [inert]") || !n.getClientRects().length) return false;
      // Radio groups are one Tab stop: the checked radio (or the first one when none is).
      if (n.type === "radio" && n.name) {
        var group = box.querySelectorAll('input[type=radio][name="' + n.name + '"]');
        var checked = Array.prototype.filter.call(group, function (r) { return r.checked; })[0];
        return n === (checked || group[0]);
      }
      return true;
    });
  }
  doc.addEventListener("keydown", function (e) {
    if (e.key !== "Tab" || e.defaultPrevented) return;
    var d = topModal();
    if (!d) return;
    var list = tabbables(d), a = doc.activeElement;
    if (!list.length) { e.preventDefault(); return; }
    var first = list[0], last = list[list.length - 1];
    if (!d.contains(a)) { e.preventDefault(); (e.shiftKey ? last : first).focus(); }
    else if (e.shiftKey && a === first) { e.preventDefault(); last.focus(); }
    else if (!e.shiftKey && a === last) { e.preventDefault(); first.focus(); }
  });
  // Remember what had focus outside any dialog; restore it when the last dialog closes.
  var focusBeforeModal = null;
  doc.addEventListener("focusin", function (e) {
    if (!(e.target.closest && e.target.closest("dialog"))) focusBeforeModal = e.target;
  });
  doc.addEventListener("mousedown", function (e) {
    if (!topModal() && !(e.target.closest && e.target.closest("a[href], button, input, select, textarea, summary, label, [tabindex]"))) focusBeforeModal = null;
  });
  doc.addEventListener("close", function (e) {
    if (!(e.target instanceof Element) || e.target.tagName !== "DIALOG") return;
    setTimeout(function () {
      if (topModal()) return;
      var a = doc.activeElement;
      var lost = !a || a === doc.body || a === root || (a.closest && a.closest("dialog:not([open])"));
      var back = focusBeforeModal;
      if (lost && back && back.isConnected && back.focus && !back.closest("[hidden], [inert]")) back.focus();
    }, 0);
  }, true);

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
    // Rows hidden by a filter stay out: "all" means what is on screen.
    each('input[type=checkbox][name="' + name + '"]', function (b) { if (!b.disabled && !b.closest("[hidden]")) b.checked = t.checked; });
  });
  // The "select all" box follows the rows on screen: ticked, empty or in between.
  function syncSelectAll() {
    each(".select-all", function (all) {
      var n = 0, on = 0;
      each('input[type=checkbox][name="' + all.getAttribute("data-group") + '"]', function (b) {
        if (b.disabled || b.closest("[hidden]")) return;
        n++;
        if (b.checked) on++;
      });
      all.checked = n > 0 && on === n;
      all.indeterminate = on > 0 && on < n;
    });
  }
  doc.addEventListener("change", function (e) { if (e.target.type === "checkbox") syncSelectAll(); });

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
  // Sideways-scrolling strips (tabs, settings sections, segmented controls) fade at an edge
  // that has more to scroll, so a cut-off last tab reads as "scroll for more".
  var STRIPS = ".tabs, .set-nav, .segmented";
  function edgeCue(n) {
    var max = n.scrollWidth - n.clientWidth;
    n.classList.toggle("cue-l", max > 2 && n.scrollLeft > 2);
    n.classList.toggle("cue-r", max > 2 && n.scrollLeft < max - 2);
  }
  // A page opened on a tab that is scrolled out of the strip brings that tab into view.
  function showCurrent(n) {
    var on = n.querySelector(".on, [aria-current]");
    if (!on || n.scrollWidth <= n.clientWidth) return;
    var a = on.getBoundingClientRect(), b = n.getBoundingClientRect();
    if (a.left < b.left || a.right > b.right) n.scrollLeft += a.left - b.left - 16;
  }
  function strips(scope) {
    var list = [];
    if (scope.matches && scope.matches(STRIPS)) list.push(scope);
    each(STRIPS, function (n) { list.push(n); }, scope);
    list.forEach(function (n) {
      if (!n._cue) { n._cue = true; showCurrent(n); n.addEventListener("scroll", function () { edgeCue(n); }, { passive: true }); }
      edgeCue(n);
    });
  }
  var cueTimer;
  window.addEventListener("resize", function () {
    clearTimeout(cueTimer);
    cueTimer = setTimeout(function () { each(STRIPS, edgeCue); }, 100);
  });
  window.addEventListener("load", function () { each(STRIPS, edgeCue); }); // after web fonts / images
  // Changing a role is one click away in menus: ask first, and say what it does.
  function roleConfirms(scope) {
    each('form[action^="/admin/users/"][action$="/role"]:not([data-confirm])', function (f) {
      var r = f.querySelector('input[name="role"]'), up = r && r.value === "admin";
      f.setAttribute("data-confirm-title", up ? "Make admin?" : "Remove admin rights?");
      f.setAttribute("data-confirm", up
        ? "Admins can open this panel and manage all users, music and settings."
        : "They can no longer open this panel, and are signed out of all apps and browsers.");
    }, scope);
  }
  function enhance(scope) {
    if (!scope || !scope.querySelectorAll) return;
    roleConfirms(scope);
    labelTables(scope);
    meters(scope);
    scanToasts(scope);
    strips(scope);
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
    // dragenter/dragleave also fire when the pointer moves over the zone's children: count them
    // so the highlight stays on until the pointer really leaves the zone.
    var depth = 0;
    drop.addEventListener("dragenter", function (e) { e.preventDefault(); depth++; drop.classList.add("over"); });
    drop.addEventListener("dragover", function (e) { e.preventDefault(); drop.classList.add("over"); });
    drop.addEventListener("dragleave", function (e) {
      e.preventDefault();
      depth = Math.max(0, depth - 1);
      if (!depth) drop.classList.remove("over");
    });
    drop.addEventListener("drop", function (e) { e.preventDefault(); depth = 0; drop.classList.remove("over"); });
    drop.addEventListener("drop", function (e) { add(e.dataTransfer.files); });
    input.addEventListener("change", function () { add(input.files); input.value = ""; });

    function add(files) {
      if (expired) return;
      // A new batch after the previous one finished: count it on its own.
      if (!active && !queue.length) { ok = 0; failed = 0; }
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
        } else if (!expired) {
          toast(failed === 1 ? "The file could not be uploaded. See the list for the reason." : "None of the " + failed + " files could be uploaded. See the list for the reasons.", "err");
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

  // The one-time message (?msg=..&sig=..) is on screen now: drop it from the address, so a reload
  // or bookmark doesn't show it again.
  function dropFlash() {
    if (!window.URL || !history.replaceState) return;
    var u = new URL(location.href);
    if (!u.searchParams.has("msg") || !u.searchParams.has("sig")) return;
    u.searchParams.delete("msg"); u.searchParams.delete("sig");
    history.replaceState(history.state, "", u.pathname + u.search + u.hash);
  }

  // Counts and lists around a live scan are from the page load: fetch them again when it ends.
  var SCAN_PARTS = ".wiz-checks, .ov-scan-split .ov-kv, .ov-scan-lists";
  function watchScan() {
    var box = doc.querySelector('[sse-swap="status"]');
    if (!box || !doc.querySelector(SCAN_PARTS) || !window.fetch || !window.DOMParser) return;
    // Result of the last finished scan ("" while one runs). A short scan can start and end
    // between two updates, so compare the numbers too.
    function result() {
      var s = box.querySelector(".scan-stats");
      return box.querySelector(".is-running") || !s ? "" : s.textContent;
    }
    var last = result();
    new MutationObserver(function () {
      if (!box.querySelector(".scan-live")) return; // between two swaps
      var now = result(), changed = now !== last;
      last = now;
      if (now && changed) refreshScanParts();
    }).observe(box, { childList: true, subtree: true });
  }
  function refreshScanParts() {
    fetch(location.href, { credentials: "same-origin", cache: "no-store" }).then(function (r) {
      if (!r.ok || r.redirected) throw new Error("no page");
      return r.text();
    }).then(function (html) {
      var fresh = new DOMParser().parseFromString(html, "text/html").querySelectorAll(SCAN_PARTS);
      Array.prototype.forEach.call(doc.querySelectorAll(SCAN_PARTS), function (old, i) {
        if (!fresh[i] || fresh[i].className !== old.className) return;
        var n = doc.importNode(fresh[i], true);
        old.replaceWith(n);
        enhance(n);
      });
    }).catch(function () { /* the live numbers still show the result */ });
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
    dropFlash();
    watchScan();
    settle();
  }
  window.Mesic = { syncSelectAll: syncSelectAll, toast: toast, confirm: confirmDialog, setTheme: setTheme };
  if (doc.readyState === "loading") doc.addEventListener("DOMContentLoaded", init);
  else init();
})();

// === pages: overview (begin) ===
// Dashboard / stats / analysis helpers: segment widths of the storage bar ([data-w], no inline
// styles), chart readouts on hover, and live bars next to the radio weight inputs.
(function () {
  "use strict";
  var doc = document;
  function widths(scope) {
    var list = scope.querySelectorAll ? scope.querySelectorAll("[data-w]") : [];
    Array.prototype.forEach.call(list, function (s) {
      var v = Math.max(0, Math.min(100, Number(s.getAttribute("data-w")) || 0));
      s.style.setProperty("--w", v);
      s.hidden = v === 0;
    });
  }
  function readout(rect, on) {
    var fig = rect.closest("[data-chart]");
    var out = fig && fig.querySelector(".ov-readout");
    if (!out) return;
    var prev = fig.querySelector("rect.on");
    if (prev) prev.classList.remove("on");
    if (on) rect.classList.add("on");
    out.textContent = on ? rect.getAttribute("data-tip") : out.getAttribute("data-default");
    out.classList.toggle("on", on);
  }
  doc.addEventListener("mouseover", function (e) {
    var r = e.target.closest && e.target.closest("[data-chart] rect[data-tip]");
    if (r) readout(r, true);
  });
  doc.addEventListener("mouseout", function (e) {
    var r = e.target.closest && e.target.closest("[data-chart] rect[data-tip]");
    if (r && !(e.relatedTarget && e.relatedTarget.closest && e.relatedTarget.closest("[data-chart] rect") === r)) readout(r, false);
  });
  // Touch: tap a bar to read it.
  doc.addEventListener("click", function (e) {
    var r = e.target.closest && e.target.closest("[data-chart] rect[data-tip]");
    if (r) readout(r, !r.classList.contains("on"));
  });
  // <input data-meter="id"> keeps the .meter#id in step (weights 0-5 -> 0-100%).
  doc.addEventListener("input", function (e) {
    var t = e.target, id = t.getAttribute && t.getAttribute("data-meter");
    if (!id) return;
    var m = doc.getElementById(id);
    if (!m) return;
    var max = Number(t.getAttribute("max")) || 100;
    var v = Math.max(0, Math.min(100, Math.round((Number(t.value) || 0) * 100 / max)));
    m.setAttribute("data-value", v);
    m.style.setProperty("--v", v);
    m.setAttribute("aria-valuenow", v);
  });
  doc.addEventListener("htmx:load", function (e) { widths(e.detail.elt); });
  if (doc.readyState === "loading") doc.addEventListener("DOMContentLoaded", function () { widths(doc); });
  else widths(doc);
})();
// === pages: overview (end) ===

// === pages: library (begin) ===
// Library, upload, files and online lookup pages: selection bars, file filter/sort, unsaved-tag
// warning, upload queue stats, page-wide drop target and a hint before slow online lookups.
(function () {
  "use strict";
  var doc = document;
  function each(sel, fn, scope) { Array.prototype.forEach.call((scope || doc).querySelectorAll(sel), fn); }
  function toast(m, t, o) { if (window.Mesic) window.Mesic.toast(m, t, o); }
  function plural(n, one, many) { return n + " " + (n === 1 ? one : many); }

  // ---------- track selection for "Look up selected online" ----------
  function syncBulk(form) {
    var bar = form.querySelector("[data-lib-bulkbar]");
    if (!bar) return;
    var n = form.querySelectorAll('input[name="id"]:checked').length;
    var count = bar.querySelector("[data-lib-count]"), btn = bar.querySelector('button[type="submit"]');
    count.textContent = n ? plural(n, "track", "tracks") + " selected" : "Select tracks to look them up online";
    bar.classList.toggle("has-sel", n > 0);
    bar.classList.toggle("lib-over", n > 10);
    var hint = bar.querySelector(".lib-bulk-hint");
    if (hint) hint.textContent = n > 10 ? "Only the first 10 are looked up (MusicBrainz allows one request per second)."
      : "Up to 10 tracks at a time (MusicBrainz allows one request per second).";
    if (btn) btn.disabled = n === 0;
  }
  // ---------- file manager selection ----------
  function syncFiles() {
    var bar = doc.querySelector("[data-lib-filebar]");
    if (!bar) return;
    var n = doc.querySelectorAll('input[name="item"][form="bulk"]:checked').length;
    bar.querySelector("[data-lib-fcount]").textContent = n ? plural(n, "item", "items") + " selected" : "Select files or folders";
    bar.classList.toggle("has-sel", n > 0);
    each("[data-lib-needsel]", function (b) {
      b.disabled = n === 0;
      // Say in the confirmation what is about to go.
      var ask = b.getAttribute("data-confirm");
      if (!ask) return;
      if (!b._ask) b._ask = ask;
      var one = doc.querySelector('input[name="item"][form="bulk"]:checked');
      b.setAttribute("data-confirm", b._ask.replace("the selected items", n === 1 ? "“" + one.value + "”" : n + " items"));
    }, bar);
    if (window.Mesic) window.Mesic.syncSelectAll();
  }
  doc.addEventListener("change", function (e) {
    var f = e.target.closest && e.target.closest("form[data-lib-bulk]");
    if (f) syncBulk(f);
    if (e.target.name === "item" || (e.target.classList && e.target.classList.contains("select-all"))) syncFiles();
  });

  // ---------- file manager: filter + sort (client side, the folder is already loaded) ----------
  doc.addEventListener("input", function (e) {
    var inp = e.target;
    if (!inp.hasAttribute || !inp.hasAttribute("data-lib-filter")) return;
    var table = doc.getElementById(inp.getAttribute("data-lib-filter"));
    if (!table) return;
    var q = inp.value.trim().toLowerCase(), shown = 0;
    each("tbody > tr[data-name]", function (tr) {
      var hit = !q || tr.getAttribute("data-name").indexOf(q) >= 0;
      tr.hidden = !hit;
      if (hit) shown++;
      else { var cb = tr.querySelector('input[type="checkbox"]'); if (cb && cb.checked) { cb.checked = false; } }
    }, table);
    var none = doc.querySelector("[data-lib-nomatch]");
    if (none) none.hidden = shown > 0 || !q;
    syncFiles();
  });
  doc.addEventListener("click", function (e) {
    var b = e.target.closest && e.target.closest("[data-lib-sortable] button[data-lib-sort]");
    if (!b) return;
    var table = b.closest("table"), th = b.closest("th"), key = b.getAttribute("data-lib-sort");
    var asc = th.getAttribute("aria-sort") !== "ascending";
    if (!th.hasAttribute("aria-sort")) asc = key === "name"; // size and date start with the largest / newest
    each("thead th[aria-sort]", function (h) { h.removeAttribute("aria-sort"); }, table);
    th.setAttribute("aria-sort", asc ? "ascending" : "descending");
    var body = table.tBodies[0];
    var rows = Array.prototype.slice.call(body.querySelectorAll("tr[data-name]"));
    rows.sort(function (x, y) {
      var dx = x.getAttribute("data-dir"), dy = y.getAttribute("data-dir");
      if (dx !== dy) return dx === "1" ? -1 : 1; // folders stay first
      var a = x.getAttribute("data-" + key), c = y.getAttribute("data-" + key), r;
      if (key === "name") r = a.localeCompare(c, undefined, { numeric: true });
      else r = Number(a) - Number(c);
      return asc ? r : -r;
    });
    rows.forEach(function (r) { body.appendChild(r); });
  });

  // ---------- tag editor: mark changed fields, warn before leaving with unsaved changes ----------
  var dirtyForm = null, submitting = false;
  function syncDirty(form) {
    var dirty = false;
    each("input[name]", function (i) {
      if (i.type === "hidden") return;
      var ch = i.value !== i.defaultValue;
      i.classList.toggle("lib-changed", ch);
      dirty = dirty || ch;
    }, form);
    var badge = form.querySelector("[data-lib-dirty-badge]");
    if (badge) badge.hidden = !dirty;
    dirtyForm = dirty ? form : null;
  }
  doc.addEventListener("input", function (e) {
    var f = e.target.closest && e.target.closest("form[data-lib-dirty]");
    if (f) syncDirty(f);
  });
  doc.addEventListener("reset", function (e) {
    var f = e.target;
    if (f.hasAttribute && f.hasAttribute("data-lib-dirty")) setTimeout(function () { syncDirty(f); }, 0);
  });
  doc.addEventListener("submit", function () { submitting = true; setTimeout(function () { submitting = false; }, 4000); });

  // ---------- upload queue: live counts, overall progress, clear finished, leave warning ----------
  var upBusy = false;
  function initUploads() {
    var list = doc.getElementById("uploads"), panel = doc.querySelector("[data-lib-queue]");
    if (!list || !panel) return;
    var bar = panel.querySelector("[data-up-total]"), line = panel.querySelector("[data-up-line]");
    var clear = panel.querySelector("[data-up-clear]"), summary = doc.getElementById("summary");
    var raf = 0;
    function stat(k, v) { var n = panel.querySelector('[data-up-stat="' + k + '"]'); if (n) n.textContent = v; }
    function recount() {
      raf = 0;
      var rows = list.querySelectorAll(".up"), done = 0, failed = 0, queued = 0, sum = 0;
      Array.prototype.forEach.call(rows, function (r) {
        var b = r.querySelector(".bar"), st = r.querySelector("div:last-child > .st");
        if (b && b.classList.contains("done")) { done++; sum += 100; }
        else if (b && b.classList.contains("fail")) { failed++; sum += 100; }
        else if (st && st.textContent === "queued") queued++;
        else { var w = parseFloat((b && b.firstChild && b.firstChild.style.width) || "0"); sum += isNaN(w) ? 0 : w; }
      });
      var total = rows.length, active = total - done - failed - queued;
      panel.hidden = total === 0;
      stat("queued", queued); stat("active", active); stat("done", done); stat("failed", failed);
      var pct = total ? Math.round(sum / total) : 0;
      if (bar) { bar.value = pct; bar.textContent = pct + "%"; bar.classList.toggle("done", !active && !queued); }
      upBusy = active + queued > 0;
      if (line) line.textContent = upBusy ? "Sending " + plural(total, "file", "files") + " · " + pct + "%" : plural(total, "file", "files") + " · finished";
      if (clear) clear.disabled = done + failed === 0;
      if (summary && !upBusy) {
        summary.classList.toggle("lib-sum-bad", failed > 0 && done === 0);
        summary.classList.toggle("lib-sum-warn", failed > 0 && done > 0);
      }
    }
    function later() { if (!raf) raf = requestAnimationFrame(recount); }
    new MutationObserver(later).observe(list, { childList: true, subtree: true, attributes: true, characterData: true, attributeFilter: ["class", "style"] });
    if (clear) clear.addEventListener("click", function () {
      each(".up", function (r) { if (r.querySelector(".bar.done, .bar.fail")) r.remove(); }, list);
      if (summary) summary.textContent = "";
      later();
    });
    // Drop anywhere on the page, not only on the drop zone (a near miss would open the file).
    var drop = doc.getElementById("drop"), depth = 0;
    function hasFiles(e) { return e.dataTransfer && Array.prototype.indexOf.call(e.dataTransfer.types || [], "Files") >= 0; }
    doc.addEventListener("dragenter", function (e) { if (hasFiles(e)) { depth++; doc.body.classList.add("lib-dragging"); } });
    doc.addEventListener("dragleave", function () { depth = Math.max(0, depth - 1); if (!depth) doc.body.classList.remove("lib-dragging"); });
    doc.addEventListener("dragover", function (e) { if (hasFiles(e)) e.preventDefault(); });
    doc.addEventListener("drop", function (e) {
      depth = 0; doc.body.classList.remove("lib-dragging");
      if (!hasFiles(e) || !drop || drop.contains(e.target)) return;
      e.preventDefault();
      try {
        drop.dispatchEvent(new DragEvent("drop", { dataTransfer: e.dataTransfer, bubbles: true, cancelable: true }));
      } catch (err) { toast("Drop the files on the upload area.", "info"); }
    });
    recount();
  }
  window.addEventListener("beforeunload", function (e) {
    if (upBusy || (dirtyForm && !submitting)) { e.preventDefault(); e.returnValue = ""; }
  });

  // ---------- slow online lookups: say what is happening ----------
  doc.addEventListener("click", function (e) {
    var a = e.target.closest && e.target.closest("[data-lib-slow]");
    if (!a || a.disabled || e.defaultPrevented || e.button !== 0 || e.metaKey || e.ctrlKey) return;
    toast("Searching MusicBrainz, iTunes and Deezer… this can take a few seconds.", "info", { timeout: 8000 });
  });
  // After previewing a candidate on a phone, scroll to the comparison.
  doc.addEventListener("htmx:afterSwap", function (e) {
    var t = e.detail && e.detail.target;
    if (t && t.id === "lookup" || (e.detail.elt && e.detail.elt.closest && e.detail.elt.closest(".lib-cand"))) {
      var ch = doc.getElementById("lib-changes");
      if (ch && window.matchMedia("(max-width: 1080px)").matches) ch.scrollIntoView({ behavior: "smooth", block: "start" });
    }
  });

  function init(scope) {
    each("form[data-lib-bulk]", syncBulk, scope);
    syncFiles();
  }
  doc.addEventListener("htmx:load", function (e) { if (e.detail && e.detail.elt && e.detail.elt.querySelectorAll) init(e.detail.elt); });
  function start() { init(doc); initUploads(); }
  if (doc.readyState === "loading") doc.addEventListener("DOMContentLoaded", start); else start();
})();
// === pages: library (end) ===

// === pages: people (begin) ===
// Users, user page, playlists, share links, group sessions:
// - client-side list filters: <input data-filter-for="tableId"> (text, matched against tr[data-search]),
//   radios data-filter-kind-for="tableId" (value matched against the tokens in tr[data-kind]),
//   [data-filter-count=tableId] live count, [data-filter-empty=tableId] shown when nothing matches;
// - sortable tables: table[data-sortable] th[data-sort="text|num"], cells may carry data-sort values;
// - dialogs: [data-open-dialog=id] / [data-close-dialog]; password helpers [data-gen-password=id],
//   [data-toggle-password=id]; tabs: [data-tabs] > .tabs a[role=tab] + .ppl-tabpanel (#hash aware);
// - [data-abs-url] turns a relative link into an absolute one (for copying);
// - #groups-live polling pauses while a dialog or menu is open.
(function () {
  "use strict";
  var doc = document;
  function each(sel, fn, scope) { Array.prototype.forEach.call((scope || doc).querySelectorAll(sel), fn); }
  function toast(m, t) { if (window.Mesic) window.Mesic.toast(m, t); }

  // ---- filters ----
  function applyFilter(id) {
    var table = doc.getElementById(id);
    if (!table) return;
    var input = doc.querySelector('[data-filter-for="' + id + '"]');
    var q = input ? input.value.trim().toLowerCase() : "";
    var kindEl = doc.querySelector('[data-filter-kind-for="' + id + '"]:checked');
    var kind = kindEl ? kindEl.value : "";
    var total = 0, shown = 0;
    each("tbody > tr[data-row]", function (tr) {
      total++;
      var text = (tr.getAttribute("data-search") || tr.textContent).toLowerCase();
      var kinds = " " + (tr.getAttribute("data-kind") || "") + " ";
      var ok = (!q || text.indexOf(q) >= 0) && (!kind || kinds.indexOf(" " + kind + " ") >= 0);
      tr.hidden = !ok;
      if (ok) shown++;
    }, table);
    var count = doc.querySelector('[data-filter-count="' + id + '"]');
    if (count) {
      if (count._noun == null) count._noun = count.textContent.trim().replace(/^\d+\s*/, "");
      count.textContent = shown === total ? total + " " + count._noun : shown + " of " + total + " shown";
    }
    var empty = doc.querySelector('[data-filter-empty="' + id + '"]');
    if (empty) empty.hidden = shown > 0 || total === 0;
    table.hidden = shown === 0 && total > 0;
  }
  doc.addEventListener("input", function (e) {
    var id = e.target.getAttribute && e.target.getAttribute("data-filter-for");
    if (id) applyFilter(id);
  });
  doc.addEventListener("change", function (e) {
    var id = e.target.getAttribute && e.target.getAttribute("data-filter-kind-for");
    if (id) applyFilter(id);
  });
  doc.addEventListener("keydown", function (e) {
    if (e.key === "Escape" && e.target.hasAttribute && e.target.hasAttribute("data-filter-for") && e.target.value) {
      e.target.value = "";
      applyFilter(e.target.getAttribute("data-filter-for"));
    }
  });

  // ---- sortable tables ----
  function cellValue(tr, i, num) {
    var td = tr.cells[i];
    if (!td) return num ? 0 : "";
    var v = td.hasAttribute("data-sort") ? td.getAttribute("data-sort") : td.textContent.trim().toLowerCase();
    return num ? (parseFloat(v) || 0) : v;
  }
  function initSort(table) {
    if (table._sortReady) return;
    table._sortReady = true;
    var heads = table.tHead ? table.tHead.rows[0].cells : [];
    Array.prototype.forEach.call(heads, function (th, i) {
      var type = th.getAttribute("data-sort");
      if (!type) return;
      var b = doc.createElement("button");
      b.type = "button";
      b.className = "ppl-sort";
      b.textContent = th.textContent.trim();
      th.textContent = "";
      th.appendChild(b);
      b.addEventListener("click", function () {
        var asc = th.getAttribute("aria-sort") !== "ascending";
        // numbers and dates read best biggest/newest first on the first click
        if (!th.hasAttribute("aria-sort") && type === "num") asc = false;
        Array.prototype.forEach.call(heads, function (h) { h.removeAttribute("aria-sort"); });
        th.setAttribute("aria-sort", asc ? "ascending" : "descending");
        var tb = table.tBodies[0];
        var rows = Array.prototype.slice.call(tb.querySelectorAll("tr[data-row]"));
        rows.sort(function (x, y) {
          var a = cellValue(x, i, type === "num"), c = cellValue(y, i, type === "num");
          var r = type === "num" ? a - c : String(a).localeCompare(String(c));
          return asc ? r : -r;
        });
        rows.forEach(function (r) { tb.appendChild(r); });
      });
    });
  }

  // ---- dialogs + password helpers ----
  doc.addEventListener("click", function (e) {
    if (!e.target.closest) return;
    var o = e.target.closest("[data-open-dialog]");
    if (o) {
      var d = doc.getElementById(o.getAttribute("data-open-dialog"));
      if (d && d.showModal) {
        e.preventDefault();
        d.showModal();
        var f = d.querySelector("input:not([type=hidden]):not([type=radio]), select, textarea");
        if (f) f.focus();
      }
      return;
    }
    var c = e.target.closest("[data-close-dialog]");
    if (c) { var dl = c.closest("dialog"); if (dl) dl.close(); return; }
    if (e.target.tagName === "DIALOG" && e.target.classList.contains("ppl-dialog")) e.target.close(); // backdrop
    var g = e.target.closest("[data-gen-password]");
    if (g) {
      var inp = doc.getElementById(g.getAttribute("data-gen-password"));
      if (!inp) return;
      var abc = "abcdefghjkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789", out = "", buf = new Uint32Array(16);
      (window.crypto || window.msCrypto).getRandomValues(buf);
      for (var i = 0; i < buf.length; i++) out += abc.charAt(buf[i] % abc.length);
      inp.value = out;
      setPasswordVisible(inp, true);
      inp.focus();
      inp.select();
      toast("Generated a password. Copy it before you save.", "info");
      return;
    }
    var t = e.target.closest("[data-toggle-password]");
    if (t) {
      var pi = doc.getElementById(t.getAttribute("data-toggle-password"));
      if (pi) setPasswordVisible(pi, pi.type === "password");
    }
  });
  function setPasswordVisible(inp, show) {
    inp.type = show ? "text" : "password";
    each('[data-toggle-password="' + inp.id + '"]', function (b) {
      b.setAttribute("aria-pressed", String(show));
      var lbl = b.getAttribute("aria-label") || "";
      b.setAttribute("aria-label", show ? lbl.replace(/^Show/, "Hide") : lbl.replace(/^Hide/, "Show"));
      b.classList.toggle("on", show);
    });
  }

  // ---- tabs ----
  function initTabs(box) {
    if (box._tabsReady) return;
    box._tabsReady = true;
    var tabs = Array.prototype.slice.call(box.querySelectorAll('.tabs [role="tab"]'));
    function show(id, focus, push) {
      var found = false;
      tabs.forEach(function (t) {
        var on = t.getAttribute("aria-controls") === id;
        found = found || on;
        t.classList.toggle("on", on);
        t.setAttribute("aria-selected", String(on));
        t.tabIndex = on ? 0 : -1;
        var p = doc.getElementById(t.getAttribute("aria-controls"));
        if (p) p.classList.toggle("on", on);
        if (on && focus) t.focus();
      });
      if (found && push && history.replaceState) {
        var u = new URL(location.href);
        u.searchParams.delete("msg"); u.searchParams.delete("sig");
        u.searchParams.set("tab", id);
        u.hash = "";
        history.replaceState(null, "", u.pathname + u.search);
      }
      return found;
    }
    tabs.forEach(function (t, i) {
      t.addEventListener("click", function (e) { e.preventDefault(); show(t.getAttribute("aria-controls"), false, true); });
      t.addEventListener("keydown", function (e) {
        var n = e.key === "ArrowRight" ? i + 1 : e.key === "ArrowLeft" ? i - 1 : e.key === "Home" ? 0 : e.key === "End" ? tabs.length - 1 : null;
        if (n === null) return;
        e.preventDefault();
        n = (n + tabs.length) % tabs.length;
        show(tabs[n].getAttribute("aria-controls"), true, true);
      });
    });
    if (!(location.hash && show(location.hash.slice(1), false, false))) show(box.getAttribute("data-tabs-initial") || (tabs[0] && tabs[0].getAttribute("aria-controls")), false, false);
    doc.addEventListener("click", function (e) {
      var l = e.target.closest && e.target.closest("[data-tab-link]");
      if (!l) return;
      e.preventDefault();
      show(l.getAttribute("data-tab-link"), true, true);
      box.scrollIntoView({ behavior: "smooth", block: "start" });
    });
  }

  // ---- live sessions: don't swap the list under an open confirm dialog or menu ----
  doc.addEventListener("htmx:beforeRequest", function (e) {
    var elt = e.detail && e.detail.elt;
    if (elt && elt.id === "groups-live" && doc.querySelector("dialog[open], #groups-live [data-menu-button][aria-expanded=true]")) e.preventDefault();
  });

  // <dialog data-open-on-load> (e.g. "New user" after a refused create) opens with the page;
  // focus goes to the field marked invalid.
  function openOnLoad(d) {
    d.removeAttribute("data-open-on-load");
    if (!d.showModal || d.open) return;
    d.showModal();
    // A reload should show the plain page, not reopen the dialog with the old error.
    if (window.URLSearchParams && history.replaceState) {
      var u = new URL(location.href);
      ["new", "role", "field", "msg", "sig"].forEach(function (k) { u.searchParams.delete(k); });
      history.replaceState(null, "", u.pathname + u.search + u.hash);
    }
    var f = d.querySelector('[aria-invalid="true"]') || d.querySelector("input:not([type=hidden]):not([type=radio]), select, textarea");
    if (f) { f.focus(); if (f.select) f.select(); }
  }
  function enhance(scope) {
    each("dialog[data-open-on-load]", openOnLoad, scope);
    each("table[data-sortable]", initSort, scope);
    each("[data-tabs]", initTabs, scope);
    each("[data-abs-url]", function (n) {
      try { n.textContent = new URL(n.textContent.trim(), location.origin).href; } catch (err) { /* keep as is */ }
      n.removeAttribute("data-abs-url");
    }, scope);
    each("[data-filter-for]", function (inp) { if (inp.value) applyFilter(inp.getAttribute("data-filter-for")); }, scope);
  }
  function init() { enhance(doc); }
  doc.addEventListener("htmx:load", function (e) { if (e.detail && e.detail.elt && e.detail.elt.querySelectorAll) enhance(e.detail.elt); });
  if (doc.readyState === "loading") doc.addEventListener("DOMContentLoaded", init); else init();
})();
// === pages: people (end) ===

// === pages: system (begin) ===
// Settings tabs + unsaved-changes bar, inline validation, show/hide secrets, password strength
// (setup), transcodes poll guard, log viewer follow/pause/wrap.
(function () {
  "use strict";
  var doc = document;
  function all(sel, root) { return Array.prototype.slice.call((root || doc).querySelectorAll(sel)); }
  function closest(t, sel) { return t && t.closest ? t.closest(sel) : null; }

  // <button data-reveal="inputId" aria-pressed> shows/hides what is typed in a password field.
  doc.addEventListener("click", function (e) {
    var b = closest(e.target, "[data-reveal]");
    if (!b) return;
    var inp = doc.getElementById(b.getAttribute("data-reveal"));
    if (!inp) return;
    var show = inp.type === "password";
    inp.type = show ? "text" : "password";
    b.setAttribute("aria-pressed", String(show));
    var lbl = b.getAttribute("aria-label") || "";
    b.setAttribute("aria-label", show ? lbl.replace(/^Show/, "Hide") : lbl.replace(/^Hide/, "Show"));
  });
  // Secrets go back to password fields before they are sent (no autofill history of plain text).
  doc.addEventListener("submit", function (e) {
    all("[data-reveal]", e.target).forEach(function (b) {
      var inp = doc.getElementById(b.getAttribute("data-reveal"));
      if (inp && inp.type === "text") { inp.type = "password"; b.setAttribute("aria-pressed", "false"); }
    });
  }, true);

  // ---------- inline validation (settings + setup forms) ----------
  var VALIDATED = "[data-settings], [data-pw-form]";
  function message(inp) {
    var v = inp.validity;
    if (v.valid) return "";
    if (v.valueMissing && inp.type !== "password") return "This field is required.";
    if (v.customError) return inp.validationMessage;
    return inp.getAttribute("data-error") || inp.validationMessage;
  }
  function showError(inp) {
    var id = (inp.id || inp.name) + "-err", p = doc.getElementById(id), msg = message(inp);
    var desc = (inp.getAttribute("aria-describedby") || "").split(" ").filter(function (x) { return x && x !== id; });
    if (!msg) {
      if (p) p.remove();
      inp.removeAttribute("aria-invalid");
    } else {
      if (!p) {
        p = doc.createElement("p");
        p.className = "field-error"; p.id = id; p.setAttribute("role", "alert");
        (inp.closest(".field") || inp.parentNode).appendChild(p);
      }
      p.textContent = msg;
      inp.setAttribute("aria-invalid", "true");
      desc.push(id);
    }
    if (desc.length) inp.setAttribute("aria-describedby", desc.join(" ")); else inp.removeAttribute("aria-describedby");
  }
  var focusQueued = false;
  doc.addEventListener("invalid", function (e) {
    var inp = e.target;
    if (!closest(inp, VALIDATED)) return;
    e.preventDefault();
    showError(inp);
    var panel = inp.closest("[data-tab-panel]");
    if (panel && panel.hidden) activate(panel.getAttribute("data-tab-panel"), true);
    if (!focusQueued) {
      focusQueued = true;
      setTimeout(function () { focusQueued = false; inp.focus(); }, 0);
      all("button.is-loading").forEach(function (b) { b.classList.remove("is-loading"); b.removeAttribute("aria-busy"); });
    }
  }, true);
  doc.addEventListener("input", function (e) {
    var t = e.target;
    if (t.getAttribute && t.getAttribute("aria-invalid") === "true" && closest(t, VALIDATED)) showError(t);
  });

  // ---------- setup: password strength + confirmation ----------
  function strength(p) {
    if (!p) return [0, "4 characters or more", ""];
    var kinds = [/[a-z]/, /[A-Z]/, /\d/, /[^A-Za-z0-9]/].filter(function (r) { return r.test(p); }).length;
    var s = Math.min(p.length, 20) * 4 + (kinds - 1) * 10;
    if (p.length < 4) return [Math.min(s, 12), "Too short", "bad"];
    s = Math.max(0, Math.min(100, s));
    if (s < 40) return [s, "Weak: try a longer password", "bad"];
    if (s < 70) return [s, "Okay", "warn"];
    return [s, "Strong", "ok"];
  }
  doc.addEventListener("input", function (e) {
    var t = e.target, form = closest(t, "[data-pw-form]");
    if (!form) return;
    var pw = form.querySelector("#pw"), again = form.querySelector("[data-pw-confirm]");
    if (t === pw) {
      var st = strength(pw.value), m = form.querySelector("[data-pw-meter] .meter"), l = form.querySelector("[data-pw-label]");
      if (m) { m.style.setProperty("--v", st[0]); m.setAttribute("aria-valuenow", st[0]); m.classList.remove("ok", "warn", "bad"); if (st[2]) m.classList.add(st[2]); }
      if (l) l.textContent = st[1];
    }
    if (again && (t === pw || t === again)) {
      again.setCustomValidity(again.value && again.value !== pw.value ? (again.getAttribute("data-error") || "The passwords don't match.") : "");
      if (again.value.length >= pw.value.length || again.getAttribute("aria-invalid") === "true") showError(again);
    }
  });

  // ---------- settings: tabs ----------
  var root = doc.querySelector("[data-settings]");
  function activate(tab, push) {
    if (!root) return;
    all(".set-nav a[data-tab]", root).forEach(function (a) {
      var on = a.getAttribute("data-tab") === tab;
      a.classList.toggle("on", on);
      if (on) a.setAttribute("aria-current", "page"); else a.removeAttribute("aria-current");
    });
    all("[data-tab-panel]", root).forEach(function (p) { p.hidden = p.getAttribute("data-tab-panel") !== tab; });
    all("[data-settings-form]", root).forEach(function (f) { f.hidden = !f.querySelector('[data-tab-panel="' + tab + '"]'); });
    all("[data-tab-input]", root).forEach(function (i) { i.value = tab; });
    if (push && window.history && history.replaceState) history.replaceState(null, "", "/admin/settings?tab=" + tab);
  }
  if (root) {
    root.addEventListener("click", function (e) {
      var a = closest(e.target, "a[data-tab]");
      if (!a || e.ctrlKey || e.metaKey || e.shiftKey || e.button) return;
      e.preventDefault();
      activate(a.getAttribute("data-tab"), true);
      if (!a.closest(".set-nav")) {
        var nav = root.querySelector(".set-nav a.on");
        if (nav) { nav.focus(); nav.scrollIntoView({ block: "nearest" }); }
        window.scrollTo({ top: 0, behavior: "smooth" });
      }
    });
  }

  // ---------- settings: unsaved changes ----------
  function changed(el) {
    if (!el.name || el.disabled || el.hasAttribute("data-no-dirty")) return false;
    if (el.type === "checkbox" || el.type === "radio") return el.checked !== el.defaultChecked;
    if (el.tagName === "SELECT") return Array.prototype.some.call(el.options, function (o) { return o.selected !== o.defaultSelected; });
    if (el.type === "hidden" || el.type === "submit" || el.type === "button" || el.type === "reset") return false;
    return el.value !== el.defaultValue;
  }
  function refresh(form) {
    var dirty = false, panels = {};
    Array.prototype.forEach.call(form.elements, function (el) {
      if (!changed(el)) return;
      dirty = true;
      var p = el.closest("[data-tab-panel]");
      if (p) panels[p.getAttribute("data-tab-panel")] = true;
    });
    form._dirty = dirty;
    form._dirtyTabs = Object.keys(panels);
    var bar = form.querySelector("[data-save-bar]");
    if (bar) {
      bar.classList.toggle("dirty", dirty);
      var txt = bar.querySelector("[data-save-text]");
      if (txt) txt.textContent = dirty ? "You have unsaved changes" : "No unsaved changes";
      var d = bar.querySelector("[data-discard]");
      if (d) d.disabled = !dirty;
    }
    all("[data-tab-panel]", form).forEach(function (p) {
      var key = p.getAttribute("data-tab-panel");
      var dot = root && root.querySelector('.set-nav a[data-tab="' + key + '"] .set-nav-dot');
      if (dot) dot.hidden = !panels[key];
    });
  }
  var submitting = false;
  if (root) {
    root.addEventListener("input", function (e) { var f = closest(e.target, "[data-settings-form]"); if (f) refresh(f); });
    root.addEventListener("change", function (e) { var f = closest(e.target, "[data-settings-form]"); if (f) refresh(f); });
    root.addEventListener("reset", function (e) {
      var f = e.target;
      setTimeout(function () {
        all("[aria-invalid=true]", f).forEach(function (i) { i.setCustomValidity && i.setCustomValidity(""); showError(i); });
        refresh(f);
      }, 0);
    });
    // The two settings forms post separately: saving one would drop unsaved edits in the other,
    // so ask first (the other tab's changes stay on screen when the user cancels).
    root.addEventListener("submit", function (e) {
      var form = e.target;
      if (!form.hasAttribute("data-settings-form")) { submitting = true; return; }
      var others = all("[data-settings-form]", root).filter(function (f) { return f !== form && f._dirty; });
      if (!others.length || form._mesicLoseOk) { form._mesicLoseOk = false; submitting = true; return; }
      e.preventDefault();
      var sub = e.submitter || null;
      var names = [];
      others.forEach(function (f) {
        (f._dirtyTabs || []).forEach(function (k) {
          var a = root.querySelector('.set-nav a[data-tab="' + k + '"] .set-nav-label');
          names.push(a ? a.textContent.trim() : k);
        });
      });
      var where = names.length ? names.join(", ") : "another tab";
      var ask = window.Mesic && window.Mesic.confirm
        ? window.Mesic.confirm("You also changed settings on " + where + ". Those changes are saved separately and will be lost if you save this form now.",
            { title: "Unsaved changes on " + where, ok: "Save and discard them", danger: true })
        : Promise.resolve(window.confirm("Unsaved changes on " + where + " will be lost. Save anyway?"));
      ask.then(function (ok) {
        if (!ok) return;
        form._mesicLoseOk = true;
        if (form.requestSubmit) form.requestSubmit(sub && sub.form === form ? sub : undefined); else form.submit();
      });
    });
    window.addEventListener("beforeunload", function (e) {
      if (submitting) return;
      if (all("[data-settings-form]", root).some(function (f) { return f._dirty; })) { e.preventDefault(); e.returnValue = ""; }
    });
    // Ctrl/Cmd+S saves the form of the open tab.
    doc.addEventListener("keydown", function (e) {
      if (!(e.ctrlKey || e.metaKey) || e.altKey || (e.key || "").toLowerCase() !== "s") return;
      var f = all("[data-settings-form]", root).filter(function (x) { return !x.hidden; })[0];
      if (!f) return;
      e.preventDefault();
      var btn = f.querySelector("[data-save-bar] button[type=submit]");
      if (f.requestSubmit) f.requestSubmit(btn || undefined); else if (btn) btn.click();
    });
    all("[data-settings-form]", root).forEach(refresh);
    // Phones: the tab row scrolls sideways; bring the open tab into view.
    var navOn = root.querySelector(".set-nav a.on"), navRow = root.querySelector(".set-nav");
    if (navOn && navRow && navRow.scrollWidth > navRow.clientWidth) navRow.scrollLeft = navOn.offsetLeft - navRow.offsetLeft - 16;
  }

  // ---------- polling guards: transcodes (open dialog / keyboard focus inside) and logs (paused / selecting) ----------
  doc.addEventListener("htmx:beforeRequest", function (e) {
    var elt = e.detail && e.detail.elt;
    if (!elt || !elt.hasAttribute) return;
    if (elt.hasAttribute("data-poll-guard")) {
      var a = doc.activeElement;
      if (doc.querySelector("dialog[open]") || (a && a !== elt && elt.contains(a) && a.matches(":focus-visible"))) e.preventDefault();
    }
    if (elt.hasAttribute("data-log-stream")) {
      var sel = window.getSelection && window.getSelection();
      if (elt.hasAttribute("data-paused") || (sel && !sel.isCollapsed && elt.contains(sel.anchorNode))) e.preventDefault();
    }
  });

  // ---------- logs ----------
  var stream = doc.querySelector("[data-log-stream]");
  if (stream) {
    var follow = doc.querySelector("[data-log-follow]"), wrap = doc.querySelector("[data-log-wrap]");
    var status = doc.querySelector("[data-log-status]");
    var setFollow = function (on) {
      if (on) stream.removeAttribute("data-paused"); else stream.setAttribute("data-paused", "");
      follow.setAttribute("aria-pressed", String(on));
      var ic = follow.querySelector(".i");
      if (ic) { ic.classList.toggle("i-pause", on); ic.classList.toggle("i-play", !on); }
      follow.querySelector("[data-log-follow-text]").textContent = on ? "Pause" : "Follow";
      status.classList.toggle("paused", !on);
      status.querySelector("[data-log-status-text]").textContent = on ? "Following" : "Paused";
      if (on && window.htmx) window.htmx.trigger(stream, "log:refresh");
    };
    follow.addEventListener("click", function () { setFollow(stream.hasAttribute("data-paused")); });
    var setWrap = function (on) {
      stream.classList.toggle("nowrap", !on);
      wrap.setAttribute("aria-pressed", String(on));
      try { localStorage.setItem("mesic.logs.wrap", on ? "1" : "0"); } catch (err) { /* private mode */ }
    };
    wrap.addEventListener("click", function () { setWrap(stream.classList.contains("nowrap")); });
    try { if (localStorage.getItem("mesic.logs.wrap") === "0") setWrap(false); } catch (err) { /* private mode */ }
    // Keep the address bar in step with the filters (reload / share keeps them).
    doc.addEventListener("htmx:afterRequest", function (e) {
      var f = e.detail && e.detail.elt;
      if (!f || !f.hasAttribute || !f.hasAttribute("data-log-filter") || !window.URLSearchParams) return;
      var q = new URLSearchParams(new FormData(f)), out = new URLSearchParams();
      if (q.get("level")) out.set("level", q.get("level"));
      if (q.get("q")) out.set("q", q.get("q"));
      var s = out.toString();
      history.replaceState(null, "", "/admin/logs" + (s ? "?" + s : ""));
    });
  }
})();
// === pages: system (end) ===

// === pages: duplicates ===
(function () {
  "use strict";
  var doc = document;
  var form = doc.querySelector("form[data-dups]");
  if (!form) return;
  var count = form.querySelector("[data-dup-count]");
  var submit = form.querySelector("button[type=submit]");
  var ask = form.getAttribute("data-confirm");
  function sync() {
    var n = form.querySelectorAll("input[name=id]:checked").length;
    count.textContent = n === 1 ? "1 copy selected" : n + " copies selected";
    submit.disabled = n === 0;
    form.setAttribute("data-confirm", ask.replace("the selected copies", n === 1 ? "1 copy" : n + " copies"));
  }
  // A song can't lose every copy: ticking the last one unticks it again.
  form.addEventListener("change", function (e) {
    var box = e.target;
    if (box.name !== "id") return;
    var g = box.closest("[data-dup-group]");
    if (box.checked && g && !g.querySelector("input[name=id]:not(:checked)") && !g.querySelector(".i-lock")) {
      box.checked = false;
      if (window.Mesic) window.Mesic.toast("Keep at least one copy of each song.", "info");
    }
    sync();
  });
  sync();
})();
// === pages: duplicates (end) ===
