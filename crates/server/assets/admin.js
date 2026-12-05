// Mesic admin: confirm dialogs for forms, the drag-and-drop uploader and small layout helpers.
// No inline scripts (CSP).
(function () {
  "use strict";

  // <form data-confirm="..."> asks before submitting.
  document.addEventListener("submit", function (e) {
    var msg = e.target.getAttribute && e.target.getAttribute("data-confirm");
    if (msg && !window.confirm(msg)) e.preventDefault();
  }, true);

  // <button data-confirm="..."> asks before submitting (per button, e.g. delete in a shared form).
  document.addEventListener("click", function (e) {
    var b = e.target.closest && e.target.closest("button[data-confirm]");
    if (b && !window.confirm(b.getAttribute("data-confirm"))) e.preventDefault();
  }, true);

  // <input type="checkbox" class="select-all" data-group="name"> toggles the checkboxes named
  // `name` in the same form (or tied to the same form with the form attribute).
  document.addEventListener("change", function (e) {
    var t = e.target;
    if (!t.classList || !t.classList.contains("select-all")) return;
    var name = t.getAttribute("data-group");
    var boxes = document.querySelectorAll('input[type=checkbox][name="' + name + '"]');
    for (var i = 0; i < boxes.length; i++) boxes[i].checked = t.checked;
  });

  // <button data-copy="id"> copies the value (input) or text of element #id.
  document.addEventListener("click", function (e) {
    var b = e.target.closest && e.target.closest("button[data-copy]");
    if (!b) return;
    var t = document.getElementById(b.getAttribute("data-copy"));
    if (!t) return;
    var text = t.value != null ? t.value : t.textContent;
    var label = b.getAttribute("data-label") || b.textContent;
    b.setAttribute("data-label", label);
    function done(ok) {
      b.textContent = ok ? "Copied" : "Press Ctrl+C";
      setTimeout(function () { b.textContent = label; }, 1500);
    }
    function fallback() {
      if (t.select) t.select();
      else {
        var r = document.createRange();
        r.selectNodeContents(t);
        var sel = window.getSelection();
        sel.removeAllRanges();
        sel.addRange(r);
      }
      var ok = false;
      try { ok = document.execCommand("copy"); } catch (err) { /* unsupported */ }
      done(ok);
    }
    if (navigator.clipboard && window.isSecureContext) {
      navigator.clipboard.writeText(text).then(function () { done(true); }, fallback);
    } else fallback();
  });

  function el(tag, cls, text) {
    var n = document.createElement(tag);
    if (cls) n.className = cls;
    if (text != null) n.textContent = text;
    return n;
  }

  function fmtSize(n) {
    var u = ["B", "KB", "MB", "GB"], i = 0;
    while (n >= 1024 && i < u.length - 1) { n /= 1024; i++; }
    return (i ? n.toFixed(1) : n) + " " + u[i];
  }

  function initUpload() {
    var drop = document.getElementById("drop");
    if (!drop || drop.getAttribute("data-ready")) return;
    drop.setAttribute("data-ready", "1");
    var input = document.getElementById("files");
    var list = document.getElementById("uploads");
    var summary = document.getElementById("summary");
    var exts = (drop.getAttribute("data-exts") || "").split(",");
    var max = Number(drop.getAttribute("data-max"));
    var queue = [], active = 0, ok = 0, failed = 0;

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
      while (active < 2 && queue.length) start(queue.shift());
      if (!active && !queue.length && (ok || failed)) {
        summary.innerHTML = "";
        summary.appendChild(el("span", null, ok + " uploaded, " + failed + " failed. "));
        if (ok) {
          summary.appendChild(el("span", "muted", "A library scan was started; new tracks appear when it finishes. "));
          var a = el("a", null, "Open library →");
          a.href = "/admin/library";
          summary.appendChild(a);
        }
      }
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
          if (xhr.status === 302 || xhr.status === 401) msg = "session expired, log in again";
          fail(item, msg);
        }
        pump();
      };
      xhr.onerror = function () { active--; fail(item, "network error"); pump(); };
      xhr.send(item.file);
    }
  }

  // Entrance animations are scoped to body.enter (admin.css). Drop the class once they have
  // played so HTMX polling, SSE and search swaps don't replay them.
  function settle() {
    setTimeout(function () { document.body.classList.remove("enter"); }, 1600);
  }

  // On phones the nav is a horizontal strip: scroll the current section into view.
  function showActiveNav() {
    var nav = document.querySelector(".side .nav");
    var on = nav && nav.querySelector("a.on");
    if (!on || nav.scrollWidth <= nav.clientWidth) return;
    var n = nav.getBoundingClientRect(), a = on.getBoundingClientRect();
    nav.scrollLeft += a.left - n.left - (n.width - a.width) / 2;
  }

  function init() { initUpload(); settle(); showActiveNav(); }
  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", init);
  else init();
})();
