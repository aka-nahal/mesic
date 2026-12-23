// Docs pages: highlight the section being read in the sidebar, and fold the sidebar into a
// "Docs menu" button on narrow screens.
(function () {
  "use strict";
  // Sections of the old one-page docs moved to their own pages: keep old links working.
  var moved = {
    docker: "/docs/install/#docker", coolify: "/docs/install/#coolify", "from-source": "/docs/install/#from-source",
    configuration: "/docs/configuration/", features: "/docs/#how-it-fits", admin: "/docs/admin/",
    files: "/docs/library/#file-manager", lookup: "/docs/library/#lookup", subsonic: "/docs/subsonic/",
    updates: "/docs/maintenance/", backups: "/docs/maintenance/#backups", development: "/docs/development/",
    releasing: "/docs/development/#releasing"
  };
  if (location.pathname === "/docs/" && moved[location.hash.slice(1)]) {
    var to = moved[location.hash.slice(1)];
    location.replace(to);
    if (to.indexOf("/docs/#") !== 0) return; // still this page: carry on
  }
  var docs = document.querySelector(".docs");
  var toc = document.getElementById("doc-toc");
  var btn = document.querySelector(".doc-menu-btn");
  if (!docs || !toc) return;

  if (btn) {
    btn.hidden = false;
    docs.classList.add("has-menu");
    btn.addEventListener("click", function () {
      var open = toc.classList.toggle("is-open");
      btn.setAttribute("aria-expanded", String(open));
    });
    toc.addEventListener("click", function (e) {
      if (e.target.closest("a")) {
        toc.classList.remove("is-open");
        btn.setAttribute("aria-expanded", "false");
      }
    });
  }

  var links = toc.querySelectorAll(".doc-toc-sub a");
  if (!links.length) return;
  var sections = [];
  links.forEach(function (a) {
    var s = document.getElementById(a.hash.slice(1));
    if (s) sections.push([s, a]);
  });
  function update() {
    var cur = sections[0];
    sections.forEach(function (p) { if (p[0].getBoundingClientRect().top < 160) cur = p; });
    if (innerHeight + scrollY >= document.documentElement.scrollHeight - 4) cur = sections[sections.length - 1];
    sections.forEach(function (p) {
      if (p === cur) p[1].setAttribute("aria-current", "location"); else p[1].removeAttribute("aria-current");
    });
    // Keep the current entry visible in the sidebar (it scrolls on its own when long).
    if (cur && toc.scrollHeight > toc.clientHeight) {
      var top = cur[1].getBoundingClientRect().top - toc.getBoundingClientRect().top + toc.scrollTop;
      if (top < toc.scrollTop + 40 || top > toc.scrollTop + toc.clientHeight - 60) {
        toc.scrollTop = top - toc.clientHeight / 3;
      }
    }
  }
  addEventListener("scroll", update, { passive: true });
  update();
})();
