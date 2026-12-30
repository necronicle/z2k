const drawings = {
  down: "M6 9l6 6 6-6",
  chevron: "M9 5l7 7-7 7",
  arrow: "M3 12H21M14 5l7 7-7 7",
  back: "M20 12H4m7-7-7 7 7 7",
  plane:
    "M21.4 3.7 2.7 10.9c-1.2.5-1.1 1.4.1 1.8L8 14.3l9-6.1-6.8 7.8.1 3.7 2.9-2.3 4 3c.9.6 1.5.2 1.8-.9l3.5-14.7c.3-1.2-.4-1.5-1.1-1.1Z",
  github:
    "M8.8 21.6v-2.3c-3.5 1-3.9-1.8-5.4-2.7m11.8 5v-3.1c0-1.1-.3-1.8-.9-2.3 3.4-.4 6.6-1.6 6.6-6.7 0-1.5-.6-2.8-1.7-3.9.2-.9.2-2-.3-3.2 0 0-1.6-.4-4.2 1.4a13.6 13.6 0 0 0-5.4 0C6.7 2 5.1 2.4 5.1 2.4a5 5 0 0 0-.3 3.2 5.5 5.5 0 0 0-1.7 3.9c0 5.1 3.2 6.3 6.6 6.7-.6.5-.9 1.2-.9 2.3v1",
  screen: "M4 3.5H20Q22 3.5 22 5.5V15q0 2-2 2H4q-2 0-2-2V5.5q0-2 2-2ZM12 17v4m-4 0h8",
  moon: "M21.3 14A9.6 9.6 0 0 1 10 2.7 9.4 9.4 0 1 0 21.3 14Z",
  sun: "M17 12a5 5 0 1 1-10 0 5 5 0 1 1 10 0ZM12 1v2m0 18v2M1 12h2m18 0h2M4.2 4.2l1.5 1.5m12.6 12.6 1.5 1.5m0-15.6-1.5 1.5M5.7 18.3l-1.5 1.5",
  heart: "M12 21 3.8 13C-2.4 6.2 6.5-.8 12 5.7 17.6-.8 26.3 6.4 20.2 13Z",
  restart: "M3.3 10a9 9 0 1 1 .4 5M3 4v6h6",
  stop: "M6.8 4h10.4Q20 4 20 7v10q0 3-3 3H7q-3 0-3-3V7q0-3 2.8-3Z",
  play: "M6 4.5Q6 2.6 8 3.7l12 7.2q1.8 1.2 0 2.3L8 20.4Q6 21.5 6 19.5Z",
  globe:
    "M21.7 12a9.7 9.7 0 1 1-19.4 0 9.7 9.7 0 1 1 19.4 0ZM2.5 12h19M12 2.3c-5.6 4-5.6 15.4 0 19.4 5.6-4 5.6-15.4 0-19.4Z",
  cloud: "M6.8 19.3a5.4 5.4 0 1 1 .3-10.8 6.9 6.9 0 0 1 13 2.5 4.4 4.4 0 0 1-1.7 8.3Z",
  terminal: "m4 6 6 6-6 6m8 0h8",
  pulse: "M2 12h5l3-9 4 18 3-9h5",
  info: "M21.8 12a9.8 9.8 0 1 1-19.6 0 9.8 9.8 0 1 1 19.6 0ZM12 11v5m0-9v.6",
  check: "M22 12a10 10 0 1 1-20 0 10 10 0 1 1 20 0Zm-14.5 0 3.2 3.2 6-6",
  package: "m12 2 9 5v10l-9 5-9-5V7Zm0 20V12L3 7m9 5 9-5m-13.5-2.5 9 5",
  grid: "M3 3h7v7H3Zm11 0h7v7h-7ZM3 14h7v7H3Zm11 0h7v7h-7Z",
  sliders: "M3 7h4m5 0h9M3 17h9m5 0h4M12 7a2.5 2.5 0 1 1-5 0 2.5 2.5 0 1 1 5 0Zm5 10a2.5 2.5 0 1 1-5 0 2.5 2.5 0 1 1 5 0Z",
  layers: "m2 7 10-5 10 5-10 5Zm0 5 10 5 10-5M2 17l10 5 10-5",
  more: "M4 12h.2m7.7 0h.2m7.7 0h.2",
  auto: "M20.7 9A9 9 0 0 0 4 7.8L2.6 10M2.6 4v6h6m-5.3 5A9 9 0 0 0 20 16.2l1.4-2.2m0 6v-6h-6",
  lock: "M6 10h12q2 0 2 2v7q0 2-2 2H6q-2 0-2-2v-7q0-2 2-2Zm1 0V7a5 5 0 0 1 10 0v3m-5 4v3",
  x: "M5 5l14 14M19 5 5 19",
};
const icon = (k) => '<i data-icon="' + k + '" aria-hidden="true"></i>';
function renderIcons(el = document) {
  el.querySelectorAll("i[data-icon]:empty").forEach((n) => {
    const k = n.dataset.icon;
    n.setAttribute("aria-hidden", "true");
    if (!drawings[k]) {
      n.remove();
      console.warn("Pictogram missing", k);
      return;
    }
    n.innerHTML =
      '<svg focusable="false" viewBox="0 0 24 24" stroke="currentColor" stroke-width="' +
      (k === "more" ? 3.2 : 1.75) +
      '" fill="none" stroke-linecap="round" stroke-linejoin="round">' +
      drawings[k]
        .split("|")
        .map(
          (d) =>
            "<path" + (d.startsWith("*") ? ' class="tint" fill="currentColor"' : "") + ' d="' + d.replace(/^\*/, "") + '"/>'
        )
        .join("") +
      "</svg>";
  });
}
export { icon, renderIcons, drawings };
