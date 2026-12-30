import { sequence, quiet } from "./animate.js";

// Track a fraction instead of a cached height. Content can wrap at any time.
// Reversing a disclosure starts at the last painted frame, even mid-click.
const active = new WeakMap();
const clamp = (n) => Math.min(1, Math.max(0, n));
const tFor = (height, open) => Math.min(0.52, 0.307 + Math.sqrt(height) * 0.006) * (open ? 1 : 0.89);
function animate(node, end, start, seconds, draw, done) {
  const old = active.get(node);
  if (old) old.t.kill();
  const value = { p: old ? old.value.p : start };
  const finish = () => {
    active.delete(node);
    done();
  };
  if (quiet() || Math.abs(end - value.p) < 0.001 || !node.isConnected) {
    draw(end);
    finish();
    return;
  }
  const t = sequence(node, "disclosure");
  active.set(node, { t, value, end });
  draw(value.p);
  t.to(value, {
    p: end,
    duration: seconds * Math.sqrt(Math.abs(end - value.p)),
    ease: "sine.inOut",
    onUpdate: () => draw(value.p),
    onComplete: finish,
  });
}
function bodyOf(d) {
  let frame = d.querySelector(":scope > .unfold-frame");
  if (frame) return frame;
  const body = document.createElement("div");
  frame = document.createElement("div");
  frame.className = "unfold-frame";
  body.className = "unfold-body";
  // Move nodes once. Original controls, labels, and their handlers survive.
  for (const n of [...d.childNodes]) if (n.nodeName !== "SUMMARY") body.append(n);
  frame.append(body);
  d.append(frame);
  return frame;
}
export function disclose(d, open) {
  if (!d) return;
  if (quiet() && !active.has(d)) {
    d.open = open;
    return;
  }
  const was = d.open,
    frame = bodyOf(d),
    body = frame.firstChild,
    summary = d.querySelector("summary");
  if (!was && !open) return;
  if (!open && body.contains(document.activeElement)) summary.focus({ preventScroll: true });
  d.open = true;
  d.dataset.reveal = open ? "enter" : "exit";
  summary.setAttribute("aria-expanded", String(open));
  const size = body.scrollHeight;
  animate(
    d,
    +open,
    +was,
    tFor(size, open),
    (p) => {
      frame.style.gridTemplateRows = p + "fr";
      body.style.opacity = clamp(p * 1.52);
    },
    () => {
      if (!open) d.open = false;
      frame.style.removeProperty("grid-template-rows");
      body.style.removeProperty("opacity");
      delete d.dataset.reveal;
      summary.removeAttribute("aria-expanded");
    }
  );
}
function trigger(e) {
  if (e.defaultPrevented || e.button > 0 || e.altKey || e.ctrlKey || e.metaKey || e.shiftKey) return;
  const summary = e.target.closest("summary");
  if (!summary || !summary.closest("#app,#hist-modal-list,.modal") || e.target.closest("a,button,select,input,textarea"))
    return;
  const d = summary.parentElement;
  if (d.localName !== "details" || (quiet() && !active.has(d))) return;
  e.preventDefault();
  const op = active.get(d);
  disclose(d, op ? !op.end : !d.open);
}
export function bindFolds() {
  document.addEventListener("click", trigger);
  // These handlers run after the original event has changed state, but before
  // any new layout can be observed by follow-up code in the same task.
  document.addEventListener("click", (e) => {
    const head = e.target.closest(".sg-head");
    if (head && !e.target.closest(".sg-reset,.sg-freeze")) groupSlide(head.parentElement);
  });
  document.addEventListener("change", (e) => {
    if (!e.target.matches("#media-one,#media-all")) return;
    const field = document.querySelector("#media-field");
    if (field) roll(field);
  });
}

// Inline editors still own their hidden flag. Only the closing animation
// temporarily keeps their last pixels visible, without accepting any input.
const sizes = new WeakMap();
const changing = [
  "height",
  "min-height",
  "overflow",
  "opacity",
  "margin-top",
  "margin-bottom",
  "padding-top",
  "padding-bottom",
  "display",
  "pointer-events",
];
function resetBox(el, rec) {
  for (const [key, val, priority] of rec.styles) {
    if (val) el.style.setProperty(key, val, priority);
    else el.style.removeProperty(key);
  }
  sizes.delete(el);
}
const px = (num) => num.toFixed(2) + "px";
export function roll(el, done, oldSize) {
  const open = !el.hidden,
    css = el.style;
  const previous = sizes.get(el);
  if (previous) resetBox(el, previous);
  const styles = changing.map((k) => [k, css.getPropertyValue(k), css.getPropertyPriority(k)]);
  const rec = { styles };
  sizes.set(el, rec);
  if (!open) {
    css.setProperty("display", el.id === "au-hour-row" ? "flex" : "block", "important");
    css.pointerEvents = "none";
  }
  const current = getComputedStyle(el),
    h = parseFloat(current.height) || el.offsetHeight;
  const metrics = changing.slice(4, 8).map((key) => [key, parseFloat(current.getPropertyValue(key)) || 0]);
  const clear = () => {
    resetBox(el, rec);
    done?.();
  };
  if (!h || quiet()) {
    active.get(el)?.t.kill();
    active.delete(el);
    clear();
    return;
  }
  // The library may contain thousands of pixels. Spend most of the time on
  // the visible part, then let the rest of the list flow in below the fold.
  const library = el.id === "library-body",
    large = library && h > innerHeight * 1.15;
  const from = oldSize != null && oldSize > 0 && open ? oldSize : null;
  if (from !== null) {
    active.get(el)?.t.kill();
    active.delete(el);
  }
  css.setProperty("min-height", "0", "important");
  css.overflow = "clip";
  animate(
    el,
    +open,
    +!open,
    tFor(h, open),
    (p) => {
      const stretch = large && !from ? p * (0.3 + 0.7 * p * p) : p;
      css.setProperty("height", px((from || 0) * (1 - stretch) + h * stretch), "important");
      css.opacity = from ? 1 : clamp(p * 1.95);
      if (!from) for (const [key, n] of metrics) if (n) css.setProperty(key, px(n * p), "important");
    },
    clear
  );
}
export const rollable = ".strategy-editor,#au-hour-row,#wl-editor,#warp-editor-card,.yt-off-note,#upd-changelog";

// Table rows are not normal blocks. Keep the table and the real form
// controls in place. The desktop table clips each cell and the mobile
// grid clips the row itself, so the next group follows the moving edge.
const batches = new WeakMap();
export function groupSlide(group) {
  if (quiet() || !group.isConnected) return;
  const open = !group.classList.contains("sg-closed");
  let rec = batches.get(group);
  if (!rec) {
    const rows = [...group.querySelectorAll("tr.sg-member")];
    if (!rows.length) return;
    group.dataset.folding = "";
    const mobile = getComputedStyle(rows[0]).display === "grid";
    const items = rows.map((row) => {
      const s = getComputedStyle(row);
      return {
        row,
        height: row.offsetHeight,
        pad: parseFloat(s.paddingTop) || 0,
        margin: parseFloat(s.marginBottom) || 0,
        clips: [],
      };
    });
    if (!mobile)
      for (const item of items) {
        for (const cell of item.row.cells) {
          const clip = document.createElement("div");
          clip.className = "sg-clip";
          clip.append(...cell.childNodes);
          cell.append(clip);
          item.clips.push(clip);
        }
      }
    group.dataset.foldRows = mobile ? "grid" : "table";
    rec = { items, mobile };
    batches.set(group, rec);
  }
  const { items, mobile } = rec;
  const total = items.reduce((v, item) => v + item.height, 0);
  animate(
    group,
    +open,
    +!open,
    tFor(total, open),
    (p) => {
      let remaining = total * p;
      for (const item of items) {
        const { height, row, pad, margin, clips } = item;
        const visible = clamp(remaining / height);
        remaining -= height;
        row.style.opacity = clamp(visible * 1.5);
        if (mobile) {
          row.style.height = px(height * visible);
          row.style.paddingBlock = px(pad * visible);
          row.style.marginBottom = px(margin * visible);
        } else {
          const edge = px(Math.max(0, height * visible - 1));
          for (const clip of clips) clip.style.height = edge;
        }
      }
    },
    () => {
      for (const { row, clips } of items) {
        row.style.removeProperty("opacity");
        if (mobile) {
          row.style.removeProperty("height");
          row.style.removeProperty("padding-block");
          row.style.removeProperty("margin-bottom");
        }
        for (const clip of clips) clip.replaceWith(...clip.childNodes);
      }
      delete group.dataset.folding;
      delete group.dataset.foldRows;
      batches.delete(group);
    }
  );
}
