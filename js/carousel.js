// RealPOS carousel: swipe on phones, arrows on desktop, dots, and automatic sliding.
// Autoplay pauses while the visitor touches, hovers or focuses the banner, while the tab is hidden,
// while it is scrolled out of view, and is off for people who asked their device to reduce motion.
// Usage: RP.carousel(hostElement, { interval: 5000 })
// Markup:  <div class="car"><div class="car-track"> <div class="slide">…</div> … </div></div>
(function () {
  function carousel(host, opts) {
    opts = opts || {};
    const track = host.querySelector(".car-track");
    const slides = [...track.children];
    const n = slides.length;
    const interval = Math.max(2000, Number(opts.interval) || 5000);
    host.querySelectorAll(".car-dots,.car-nav").forEach(x => x.remove());
    if (!n) return { stop() {} };

    let idx = 0, timer = null, paused = false, visible = true, touchTimer = null;
    const reduce = window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches;
    const step = () => (slides[1] ? slides[1].offsetLeft - slides[0].offsetLeft : track.clientWidth) || track.clientWidth || 1;
    const perView = () => Math.max(1, Math.round(track.clientWidth / step()));
    const last = () => Math.max(0, n - perView());

    const dots = document.createElement("div");
    dots.className = "car-dots";
    dots.setAttribute("role", "tablist");
    const prev = document.createElement("button"), next = document.createElement("button");
    prev.className = "car-nav prev"; next.className = "car-nav next";
    prev.type = next.type = "button";
    prev.setAttribute("aria-label", "Previous banner"); next.setAttribute("aria-label", "Next banner");
    prev.innerHTML = "&#8249;"; next.innerHTML = "&#8250;";

    function buildDots() {
      const pages = last() + 1;
      dots.innerHTML = pages > 1 ? Array.from({ length: pages }, (_, i) => `<button type="button" role="tab" aria-label="Banner ${i + 1}" data-i="${i}"></button>`).join("") : "";
      const multi = pages > 1;
      dots.style.display = multi ? "" : "none"; prev.style.display = next.style.display = multi ? "" : "none";
      paint();
    }
    function paint() {
      [...dots.children].forEach((d, i) => { d.classList.toggle("on", i === idx); d.setAttribute("aria-selected", i === idx ? "true" : "false"); });
    }
    function go(i, smooth) {
      const L = last();
      idx = i > L ? 0 : i < 0 ? L : i;
      track.scrollTo({ left: idx * step(), behavior: smooth === false || reduce ? "auto" : "smooth" });
      paint();
    }
    function play() {
      stop();
      if (reduce || last() === 0 || paused || !visible || document.hidden) return;
      timer = setInterval(() => go(idx + 1), interval);
    }
    function stop() { if (timer) { clearInterval(timer); timer = null; } }
    function pause(ms) {
      paused = true; stop(); clearTimeout(touchTimer);
      if (ms) touchTimer = setTimeout(() => { paused = false; play(); }, ms);
    }

    // keep the dot in step when the visitor swipes
    let raf = 0;
    track.addEventListener("scroll", () => {
      cancelAnimationFrame(raf);
      raf = requestAnimationFrame(() => { const i = Math.min(last(), Math.round(track.scrollLeft / step())); if (i !== idx) { idx = i; paint(); } });
    }, { passive: true });
    dots.addEventListener("click", e => { const b = e.target.closest("[data-i]"); if (b) { go(+b.dataset.i); pause(8000); } });
    prev.onclick = () => { go(idx - 1); pause(8000); };
    next.onclick = () => { go(idx + 1); pause(8000); };
    host.addEventListener("mouseenter", () => pause());
    host.addEventListener("mouseleave", () => { paused = false; play(); });
    host.addEventListener("focusin", () => pause());
    host.addEventListener("focusout", () => { paused = false; play(); });
    host.addEventListener("touchstart", () => pause(), { passive: true });
    host.addEventListener("touchend", () => pause(6000), { passive: true });
    document.addEventListener("visibilitychange", () => { if (document.hidden) stop(); else play(); });
    if ("IntersectionObserver" in window) new IntersectionObserver(es => { visible = es[0].isIntersecting; visible ? play() : stop(); }, { threshold: 0.25 }).observe(host);
    let rt; window.addEventListener("resize", () => { clearTimeout(rt); rt = setTimeout(() => { idx = Math.min(idx, last()); buildDots(); go(idx, false); play(); }, 150); });

    host.appendChild(prev); host.appendChild(next); host.appendChild(dots);
    buildDots(); play();
    return { stop };
  }
  (window.RP = window.RP || {}).carousel = carousel;
})();
