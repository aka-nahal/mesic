// Mesic admin: applies the saved theme and sidebar state before first paint (loaded without
// defer in <head>, so there is no light/dark flash). An external file because the CSP has no
// 'unsafe-inline'. admin.js owns the toggles.
(function () {
  var d = document.documentElement;
  try {
    var t = localStorage.getItem("mesic.theme");
    if (t === "light" || t === "dark") d.setAttribute("data-theme", t);
    if (localStorage.getItem("mesic.sidebar") === "collapsed") d.setAttribute("data-sidebar", "collapsed");
  } catch (e) { /* storage blocked: follow the system */ }
  d.classList.add("js");
})();
