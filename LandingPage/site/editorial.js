(() => {
  const reduced = window.matchMedia("(prefers-reduced-motion: reduce)");
  const videos = document.querySelectorAll("video[data-autoplay]");
  const sync = () => videos.forEach((video) => {
    if (reduced.matches) { video.pause(); video.autoplay = false; }
    else { video.autoplay = true; video.muted = true; video.play().catch(() => {}); }
  });
  sync(); reduced.addEventListener("change", sync);

  document.querySelectorAll("figure[data-diagram]").forEach((figure) => {
    const frame = figure.querySelector(".diagram-frame");
    const button = figure.querySelector(".diagram-open");
    const dialog = figure.nextElementSibling;
    const svg = frame && frame.querySelector("svg");
    if (!frame || !button || !svg || !dialog || dialog.tagName !== "DIALOG" || !dialog.showModal) return;
    const stage = dialog.querySelector(".diagram-stage");
    const open = () => { if (dialog.open) return; stage.append(svg); dialog.showModal(); };
    const close = () => dialog.close();
    frame.addEventListener("click", open);
    button.addEventListener("click", open);
    const link = figure.querySelector(".diagram-full");
    if (link) link.addEventListener("click", (event) => {
      if (event.button || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
      event.preventDefault(); open();
    });
    dialog.querySelector(".diagram-close").addEventListener("click", close);
    dialog.addEventListener("click", (event) => { if (event.target === dialog) close(); });
    dialog.addEventListener("close", () => { frame.append(svg); button.focus(); });
  });
})();
