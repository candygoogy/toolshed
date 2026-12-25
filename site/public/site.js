(() => {
  const root = document.documentElement;
  const system = matchMedia("(prefers-color-scheme: light)");
  const key = "candygoogy.theme";
  let choice;
  let theme, themeTransition;
  const byId = (id) => document.getElementById(id);
  const calm = matchMedia("(prefers-reduced-motion: reduce)");
  function isLight() {
    return choice === "light" || (choice === "auto" && system.matches);
  }

  function applyTheme() {
    const light = isLight();
    root.classList.toggle("paper", light);
    document.querySelector('meta[name="theme-color"]').content = light ? "#fbf9f4" : "#0b0b0d";
    if (!theme) return;
    theme.title = light ? "Switch to dark theme" : "Switch to light theme";
    theme.setAttribute("aria-label", theme.title);
    for (const link of document.querySelectorAll('a[href^="https://candygoogy.dev/"]')) {
      // With nothing chosen here, the next site keeps its own saved theme.
      if (choice) link.hash = "theme=" + choice;
    }
    for (const img of document.querySelectorAll(".stage img")) {
      const file = img.getAttribute("src");
      const next = file.replace(/-(dark|light)\.webp$/, light ? "-light.webp" : "-dark.webp");
      if (next !== file) img.src = next;
    }
  }

  function save() {
    try {
      localStorage.setItem(key, choice);
    } catch {
      /* Storage is optional. */
    }
  }

  function sync() {
    try {
      const value = localStorage.getItem(key);
      choice = ["dark", "light", "auto"].includes(value) ? value : null;
    } catch {
      /* Keep the current choice. */
    }
    applyTheme();
  }

  // Set the palette before the stylesheet and body are parsed.
  function readThemeLink() {
    const incoming = /^#theme=(dark|light|auto)(?:&([a-z-]+))?$/.exec(location.hash);
    if (!incoming) return false;
    choice = incoming[1];
    save();
    applyTheme();
    const url = new URL(location.href);
    url.hash = incoming[2] || "";
    history.replaceState(history.state, "", url);
    return true;
  }
  if (!readThemeLink()) sync();
  window.addEventListener("hashchange", readThemeLink);
  window.addEventListener("storage", (event) => {
    if (!event.key || event.key === key) sync();
  });
  window.addEventListener("pageshow", (event) => {
    if (event.persisted) sync();
  });
  system.addEventListener("change", () => {
    if (choice === "auto") applyTheme();
  });

  function setupCopy(button) {
    const source = button.previousElementSibling;
    const status = button.nextElementSibling;
    let timer;
    function reset() {
      delete button.dataset.copied;
      status.textContent = "";
    }
    button.hidden = false;
    button.onclick = async () => {
      if (button.hasAttribute("aria-busy")) return;
      clearTimeout(timer);
      reset();
      button.setAttribute("aria-busy", "true");
      try {
        await navigator.clipboard.writeText(source.textContent);
        button.dataset.copied = "";
        status.textContent = "Copied";
      } catch {
        window.getSelection()?.selectAllChildren(source);
        status.textContent = button.id === "copy" ? "Copy the command manually" : "Copy the address manually";
      } finally {
        button.removeAttribute("aria-busy");
        timer = setTimeout(reset, 2400);
      }
    };
  }

  let keyboard = false;
  const transitions = new Map();
  function cancel(el) {
    transitions.get(el)?.cancel();
    transitions.delete(el);
  }
  function play(el, frames, duration) {
    cancel(el);
    if (calm.matches || keyboard || !el.animate) return;
    const anim = el.animate(frames, {
      duration,
      easing: "cubic-bezier(.23,1,.32,1)",
    });
    transitions.set(el, anim);
    anim.onfinish = () => {
      if (transitions.get(el) === anim) transitions.delete(el);
    };
  }
  function finish() {
    for (const a of transitions.values()) a.cancel();
    transitions.clear();
  }
  calm.addEventListener("change", finish);
  document.addEventListener("keydown", () => {
    keyboard = true;
    finish();
  });
  function usePointer() {
    keyboard = false;
  }
  document.addEventListener("pointerdown", usePointer);

  // A long answer collapsing above the tapped heading can push it offscreen.
  // Follow only that collapse, leaving ordinary scrolling alone.
  function setupFacts(facts) {
    const panels = [...facts.children];
    // Closing content stays visible through the fade. Remove its links from
    // the tab order before the next keypress, even on an automatic close.
    const state = new MutationObserver((changes) => {
      for (const { target } of changes) target.lastElementChild.inert = !target.open;
    });
    for (const panel of panels) state.observe(panel, { attributeFilter: ["open"] });

    let observer;
    facts.onclick = (event) => {
      const heading = event.target.closest("summary");
      if (!heading) return;
      observer?.disconnect();
      const panel = heading.parentElement;
      if (panel.open || !panel.previousElementSibling) return;
      const above = panels.slice(0, panels.indexOf(panel));
      observer = new ResizeObserver((entries) => {
        const top = heading.getBoundingClientRect().top;
        if (panel.open && top < 12) window.scrollBy(0, top - 12);
        for (const { target, contentRect } of entries) {
          if (
            target.open ||
            contentRect.height <= target.firstElementChild.getBoundingClientRect().height + 0.5
          )
            observer.unobserve(target);
        }
      });
      for (const previous of above) observer.observe(previous);
    };
  }

  function setupScreens(screens) {
    screens.querySelector("figcaption").hidden = false;
    const buttons = [...screens.querySelectorAll("button")];
    const images = [...screens.querySelectorAll("picture")];
    const caption = screens.querySelector(".screen-note span");
    const outgoing = caption.previousElementSibling;
    const line = screens.querySelector("button i");
    let active = 0;
    let selection = 0;
    async function select(index) {
      // Tapping the current screenshot also cancels a pending switch.
      const request = ++selection;
      const frame = images[index];
      if (index === active) {
        caption.textContent = frame.dataset.note;
        return;
      }
      const image = frame.querySelector("img");
      image.loading = "eager";
      try {
        await image.decode();
      } catch {
        // A failed download or a source change can interrupt decoding.
        if (!image.complete || !image.naturalWidth) {
          if (request === selection)
            caption.textContent = "Couldn’t load the picture. Select it to try again.";
          return;
        }
      }
      if (request !== selection) return;
      const from = line.getBoundingClientRect();
      const to = buttons[index].getBoundingClientRect();
      buttons[active].setAttribute("aria-pressed", "false");
      buttons[index].setAttribute("aria-pressed", "true");
      buttons[index].append(line);
      play(
        line,
        [
          {
            transform: `translate(${from.left - to.left}px, ${from.bottom - to.bottom}px) scaleX(${from.width / to.width})`,
          },
          { transform: "none" },
        ],
        240,
      );
      // Only decoded frames join the stack. Inactive ones fade out and
      // leave the accessibility tree as soon as the selection changes.
      images[active].inert = true;
      frame.hidden = false;
      frame.inert = false;
      active = index;
      outgoing.textContent = caption.textContent;
      caption.textContent = frame.dataset.note;
      play(outgoing, [{ opacity: 1 }, { opacity: 0 }], 150);
      play(caption, [{ opacity: 0 }, { opacity: 1 }], 200);
    }
    buttons.forEach((b, i) => {
      b.onclick = () => select(i);
      b.onkeydown = (e) => {
        if (e.altKey || e.ctrlKey || e.metaKey || !["ArrowLeft", "ArrowRight"].includes(e.key)) return;
        e.preventDefault();
        const n = (i + buttons.length + (e.key === "ArrowRight" ? 1 : -1)) % buttons.length;
        select(n);
        buttons[n].focus();
      };
    });
  }
  function setupKeys() {
    const keys = byId("keys"),
      toggle = byId("keys-toggle");
    const launchers = [...document.querySelectorAll(".key-guide")];
    const destinations = [...byId("jump").querySelectorAll("a")];
    let useKeys = true,
      returnTo = null;
    try {
      useKeys = localStorage.getItem("candygoogy.shortcuts") !== "off";
    } catch {
      /* Storage or history unavailable. */
    }
    function keyLabels() {
      toggle.setAttribute("aria-checked", String(useKeys));
      const label = (el, key) => {
        if (!el) return;
        if (useKeys) el.setAttribute("aria-keyshortcuts", key);
        else el.removeAttribute("aria-keyshortcuts");
      };
      for (const btn of launchers) label(btn, "?");
      for (const a of destinations) label(a, a.querySelector("kbd").textContent);
      label(theme, "L");
    }
    function guide(event) {
      returnTo = event?.currentTarget || document.activeElement;
      const source = event?.detail > 0 ? returnTo.getBoundingClientRect() : null;
      keys.dataset.from = source ? (source.top < innerHeight / 2 ? "top" : "bottom") : "keyboard";
      // Establish the starting scale when switching between keyboard and pointer.
      if (getComputedStyle(keys).visibility === "hidden") {
        keys.style.transition = "none";
        void keys.offsetWidth;
        keys.style.removeProperty("transition");
      }
      // Reserve only the space the page scrollbar actually occupies.
      root.style.setProperty("--guide-gutter", Math.max(0, innerWidth - root.clientWidth) + "px");
      keys.inert = false;
      keys.showModal();
      keys.scrollTop = 0;
      byId("close-keys").focus({ preventScroll: true });
    }
    function closeGuide() {
      if (!keys.open) return;
      keys.close();
      document.documentElement.style.removeProperty("--guide-gutter");
      keys.inert = true;
      if (returnTo?.isConnected) returnTo.focus({ preventScroll: true });
      returnTo = null;
    }
    for (const btn of launchers) {
      btn.hidden = false;
      btn.onclick = guide;
    }
    byId("close-keys").onclick = closeGuide;
    keys.oncancel = (e) => {
      e.preventDefault();
      closeGuide();
    };
    let outside = false;
    function backdrop(e) {
      const b = keys.getBoundingClientRect();
      return (
        e.target === keys &&
        (e.clientX < b.left || e.clientX > b.right || e.clientY < b.top || e.clientY > b.bottom)
      );
    }
    keys.onpointerdown = (e) => {
      outside = backdrop(e);
    };
    keys.onclick = (e) => {
      if (outside && backdrop(e)) closeGuide();
    };
    toggle.onclick = () => {
      useKeys = !useKeys;
      try {
        localStorage.setItem("candygoogy.shortcuts", useKeys ? "on" : "off");
      } catch {
        /* Storage or history unavailable. */
      }
      keyLabels();
    };
    for (const a of destinations) a.onclick = closeGuide;
    document.addEventListener("keydown", (e) => {
      if (e.defaultPrevented || e.metaKey || e.ctrlKey || e.altKey || e.repeat || e.isComposing) return;
      const el = e.target;
      if (
        el.isContentEditable ||
        el.closest('input,textarea,select,[role="textbox"],[role="slider"],audio,video')
      )
        return;
      if (e.key === "Escape") {
        if (keys.open) closeGuide();
        return;
      }
      if (!useKeys || (e.shiftKey && e.key !== "?")) return;
      const key = e.key.toUpperCase();
      if (key === "?") {
        e.preventDefault();
        if (keys.open) closeGuide();
        else guide();
        return;
      }
      const link = destinations.find((a) => a.querySelector("kbd").textContent === key);
      if (link) {
        e.preventDefault();
        link.click();
        return;
      }
      if (keys.open) return;
      if (key === "L") {
        e.preventDefault();
        theme.click();
      }
    });
    keyLabels();
  }
  document.addEventListener("DOMContentLoaded", () => {
    theme = byId("theme");
    theme.hidden = false;
    applyTheme();
    theme.onclick = () => {
      // Save the next choice before capture, so rapid clicks still alternate.
      choice = isLight() ? "dark" : "light";
      save();
      if (calm.matches || !document.startViewTransition || themeTransition) {
        themeTransition?.skipTransition();
        applyTheme();
        return;
      }
      root.classList.add("theme-changing");
      themeTransition = document.startViewTransition(applyTheme);
      themeTransition.ready.catch(() => {});
      themeTransition.finished.finally(() => {
        root.classList.remove("theme-changing");
        themeTransition = undefined;
      });
    };
    document.querySelectorAll(".copy-button").forEach(setupCopy);
    setupKeys();
    const screens = document.querySelector(".screens");
    if (screens) setupScreens(screens);
    const facts = document.querySelector(".facts");
    if (facts) setupFacts(facts);
    const inside = byId("inside");
    const button = inside.querySelector(".back-to-top");
    const brand = inside.querySelector(".signature");
    // Count only the content so showing the button cannot keep it visible.
    // In a row with other text it adds no height.
    const shared = button.closest(".page-end");
    const update = () => {
      const height = document.body.offsetHeight - (shared ? 0 : button.offsetHeight);
      button.hidden = height <= document.documentElement.clientHeight + 44;
    };
    new ResizeObserver(() => requestAnimationFrame(update)).observe(document.body);
    window.addEventListener("resize", update);
    button.addEventListener("click", () => {
      brand.focus({ preventScroll: true });
      window.scrollTo({ top: 0, behavior: calm.matches ? "auto" : "smooth" });
    });
  });

  // Rounded selection for fine pointers. Keep native selection for touch and forced colors.
  const MAX_LINES = 120; // Bigger selections fall back to the native highlight.
  const PAD_X = 4;
  const PAD_Y = 2;
  const RADIUS = 6;

  const fine = matchMedia("(hover: hover) and (pointer: fine) and (forced-colors: none)");

  function editable(node) {
    const el = node instanceof Element ? node : node?.parentElement;
    return !!el?.closest("input, textarea, select, [contenteditable], dialog");
  }

  // Text-node rectangles inside the range (element boxes would draw whole
  // blocks), merged into lines by vertical center and horizontal gap.
  function measure(range, word) {
    const rects = [];
    const root =
      range.commonAncestorContainer.nodeType === Node.TEXT_NODE
        ? range.commonAncestorContainer.parentNode
        : range.commonAncestorContainer;
    if (!root) return [];
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
    const part = document.createRange();
    for (let n = walker.currentNode; n; n = walker.nextNode()) {
      if (n.nodeType !== Node.TEXT_NODE || !range.intersectsNode(n)) continue;
      const text = n;
      const start = n === range.startContainer ? range.startOffset : 0;
      let end = n === range.endContainer ? range.endOffset : text.length;
      if (end <= start || !text.data.slice(start, end).trim()) continue;
      // Windows selects the space after a double-clicked word. The mark ends
      // at the word, so both sides match.
      if (word) end = start + text.data.slice(start, end).trimEnd().length;
      // A native range can span controls that are excluded from selection.
      const parent = text.parentElement;
      // Text in a closed answer still reports boxes, but isn't on the page.
      if (!parent?.checkVisibility({ visibilityProperty: true })) continue;
      // An answer that is folding up hides its text at the end, at a moment that
      // varies. Its marks go as soon as it starts to close.
      const folded = parent.closest("details:not([open])");
      if (folded && !parent.closest("summary")) continue;
      const style = getComputedStyle(parent);
      // Firefox reports "auto" for descendants of a non-selectable control.
      if (
        style.visibility === "hidden" ||
        style.userSelect === "none" ||
        style.getPropertyValue("--skip-selection")
      )
        continue;
      part.setStart(text, start);
      part.setEnd(text, end);
      for (const r of part.getClientRects()) {
        if (r.width > 1 && r.height > 1) rects.push(r);
      }
      if (rects.length > MAX_LINES * 8) return null;
    }

    rects.sort((a, b) => a.top - b.top || a.left - b.left);
    const lines = [];
    for (const r of rects) {
      const mid = r.top + r.height / 2;
      const line = lines.find(
        (l) =>
          Math.abs((l.top + l.bottom) / 2 - mid) < r.height / 2 &&
          r.left - l.right <= r.height * 1.5 &&
          l.left - r.right <= r.height * 1.5,
      );
      if (line) {
        line.left = Math.min(line.left, r.left);
        line.right = Math.max(line.right, r.right);
        line.top = Math.min(line.top, r.top);
        line.bottom = Math.max(line.bottom, r.bottom);
      } else {
        lines.push({
          left: r.left,
          right: r.right,
          top: r.top,
          bottom: r.bottom,
        });
      }
      if (lines.length > MAX_LINES) return null;
    }

    // Smaller text, such as an app's name, sits a little lower on its line, so
    // it's measured after the words that follow it. Once it closes the gap,
    // the two halves of the line are one pill.
    for (let i = 0; i < lines.length; i++)
      for (let j = lines.length - 1; j > i; j--) {
        const a = lines[i];
        const b = lines[j];
        if (!a || !b) continue;
        const height = Math.min(a.bottom - a.top, b.bottom - b.top);
        const row = Math.abs(a.top + a.bottom - b.top - b.bottom) < height;
        const gap = Math.max(a.left, b.left) - Math.min(a.right, b.right);
        if (!row || gap > height * 1.5) continue;
        a.left = Math.min(a.left, b.left);
        a.right = Math.max(a.right, b.right);
        a.top = Math.min(a.top, b.top);
        a.bottom = Math.max(a.bottom, b.bottom);
        lines.splice(j, 1);
        j = lines.length;
      }

    // Tight display line-heights make glyph boxes overlap: split the overlap
    // so neighbouring pills meet with a hairline gap instead. In columns, the
    // line above isn't always the one before.
    lines.sort((a, b) => a.top - b.top || a.left - b.left);
    for (const [i, b] of lines.entries())
      for (const a of lines.slice(0, i)) {
        const overlapX = Math.min(a.right, b.right) > Math.max(a.left, b.left);
        if (overlapX && b.top - PAD_Y < a.bottom + PAD_Y) {
          const cut = (a.bottom + b.top) / 2;
          a.bottom = cut - PAD_Y - 1;
          b.top = cut + PAD_Y + 1;
        }
      }
    return lines;
  }

  // The part of a line's pill to start from when it opens out of a word: the
  // word itself, or on the paragraph's other lines, the point above or below it.
  function opening(word, line, width) {
    const middle = (word.left + word.right) / 2;
    const y = (word.top + word.bottom) / 2;
    const here = y > line.top && y < line.bottom;
    const at = (x) => Math.min(Math.max(x - (line.left - PAD_X), 0), width);
    const left = at(here ? word.left : middle);
    const right = width - at(here ? word.right : middle);
    return `0 ${right}px 0 ${left}px`;
  }

  function start() {
    const easing = "cubic-bezier(0.16, 1, 0.3, 1)";
    const layer = document.createElement("div");
    layer.className = "sel-layer";
    layer.setAttribute("aria-hidden", "true");
    document.body.append(layer);

    const pills = [];
    let frame = 0;
    let clearTimer = 0;
    let clicks = 0;
    let pressed = false;
    let grow = false;

    const clear = (fade) => {
      if (!pills.length) return;
      if (fade && !calm.matches) {
        layer.classList.add("is-clearing");
        window.clearTimeout(clearTimer);
        clearTimer = window.setTimeout(() => {
          layer.replaceChildren();
          pills.length = 0;
          layer.classList.remove("is-clearing");
        }, 200);
      } else {
        layer.replaceChildren();
        pills.length = 0;
      }
    };

    const draw = () => {
      frame = 0;
      const sel = getSelection();
      if (!sel || sel.isCollapsed || !sel.rangeCount) return clear(true);
      // Firefox can select several pieces at once: it marks those itself.
      if (
        !fine.matches ||
        sel.rangeCount > 1 ||
        editable(sel.anchorNode) ||
        editable(sel.focusNode)
      ) {
        root.classList.remove("sel-fx");
        return clear(false);
      }

      const lines = measure(sel.getRangeAt(0), clicks === 2);
      if (!lines?.length) {
        // Too big to draw nicely: hand the native highlight back.
        root.classList.remove("sel-fx");
        return clear(false);
      }
      root.classList.add("sel-fx");
      window.clearTimeout(clearTimer);
      // A new press starts fresh instead of moving the fading marks. A drag
      // that goes back past its start keeps them.
      if (pressed && layer.classList.contains("is-clearing")) clear(false);
      pressed = false;
      layer.classList.remove("is-clearing");

      // A third click opens the line out from the word.
      const word = grow && pills.length === 1 ? pills[0]?.getBoundingClientRect() : null;
      grow = false;
      const sx = window.scrollX;
      const sy = window.scrollY;
      lines.forEach((l, i) => {
        let pill = pills[i];
        const fresh = !pill;
        if (!pill) {
          pill = document.createElement("span");
          pill.className = "sel-pill";
          layer.append(pill);
          pills.push(pill);
        }
        const h = l.bottom - l.top + PAD_Y * 2;
        const width = l.right - l.left + PAD_X * 2;
        const radius = `${Math.min(RADIUS, h / 2)}px`;
        pill.style.width = `${width}px`;
        pill.style.height = `${h}px`;
        pill.style.borderRadius = radius;
        pill.style.transform = `translate(${l.left - PAD_X + sx}px, ${l.top - PAD_Y + sy}px)`;
        if ((fresh || word) && !calm.matches) {
          const from = word ? opening(word, l, width) : "0 100% 0 0";
          pill.animate(
            [
              { clipPath: `inset(${from} round ${radius})` },
              { clipPath: `inset(0 0 0 0 round ${radius})` },
            ],
            { duration: word ? 240 : 180, easing },
          );
        }
      });
      for (const extra of pills.splice(lines.length)) extra.remove();
    };

    const schedule = () => {
      if (!frame) frame = requestAnimationFrame(draw);
    };

    let last = 0;
    document.addEventListener(
      "mousedown",
      (e) => {
        last = e.detail;
        pressed = true;
      },
      true,
    );
    // Presses that leave the selection alone, as on a button, don't count.
    document.addEventListener("selectionchange", () => {
      if (last) clicks = last;
      grow ||= last > 2;
      last = 0;
      schedule();
    });
    fine.addEventListener("change", schedule);
    addEventListener("resize", schedule);
    addEventListener("scroll", () => pills.length && schedule(), {
      passive: true,
    });
    document.fonts?.ready.then(schedule);
    // A folded answer or a different caption can move the selected line. Firefox
    // hides a folded one's text just after its last change of size, so look once
    // more.
    let settled = 0;
    new ResizeObserver(() => {
      if (!pills.length) return;
      schedule();
      window.clearTimeout(settled);
      settled = window.setTimeout(schedule, 100);
    }).observe(document.body);
    // One that closes and opens again before the page has changed size gets no
    // look from above. The event doesn't bubble.
    document.addEventListener("toggle", schedule, true);
  }

  if (fine.matches) {
    const idle = window.requestIdleCallback ?? ((cb) => setTimeout(cb, 1));
    document.addEventListener("DOMContentLoaded", () => idle(start));
  }
})();
