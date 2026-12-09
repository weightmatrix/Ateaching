export function createBodyFlickerDiagnostics(report) {
  let enabled = false, view, epoch, idle, deadline, frame, remaining = 0
  let events = [], started = 0, sequence = 0, rowIDs = new WeakMap()
  const rounded = value => Math.round(value * 10) / 10

  function flush() {
    clearTimeout(idle)
    clearTimeout(deadline)
    deadline = undefined
    if (events.length) report(epoch, events.splice(0))
  }

  function add(kind, values) {
    if (events.length >= 180) events.shift()
    events.push({ms: rounded(performance.now() - started), kind, ...values})
  }

  function id(node) {
    if (!rowIDs.has(node)) rowIDs.set(node, ++sequence)
    return rowIDs.get(node)
  }

  function sample() {
    frame = undefined
    if (!enabled || !view || !remaining--) return
    const position = view.state.selection.main.head
    const point = view.domAtPos(position)
    const row = (point.node.nodeType === 1 ? point.node : point.node.parentElement)?.closest(".cm-line")
    const offset = view.state.doc.lineAt(position).number
    const viewport = view.viewport
    if (row) {
      const css = getComputedStyle(row)
      const bounds = row.getBoundingClientRect()
      const marker = row.querySelector(".md-list-marker")
      add("frame", {
        line: offset, row: id(row), marker: marker ? id(marker) : null,
        markerPaint: row.hasAttribute("data-classroom-marker") ? "row" : marker ? "inline" : "none",
        classes: row.className, level: row.style.getPropertyValue("--md-height"),
        font: css.fontSize, lineHeight: css.lineHeight,
        padding: [css.paddingBlockStart, css.paddingBlockEnd, css.paddingInlineStart],
        background: css.backgroundImage !== "none",
        bounds: [rounded(bounds.top), rounded(bounds.height), rounded(bounds.left)],
        scroll: rounded(view.scrollDOM.scrollTop), viewport: [viewport.from, viewport.to],
        composing: view.composing, visible: document.visibilityState, focused: view.hasFocus
      })
    } else {
      add("frame-no-row", {line: offset, viewport: [viewport.from, viewport.to], composing: view.composing})
    }
    if (remaining) frame = requestAnimationFrame(sample)
  }

  function event(kind, values = {}) {
    if (!enabled || !view) return
    if (!events.length) started = performance.now()
    add(kind, values)
    remaining = 4
    if (frame === undefined) frame = requestAnimationFrame(sample)
    clearTimeout(idle)
    idle = setTimeout(flush, 850)
    if (deadline === undefined) deadline = setTimeout(flush, 2800)
  }

  return {
    mount(next, nextEpoch) {
      flush()
      if (frame !== undefined) cancelAnimationFrame(frame)
      frame = undefined
      remaining = 0
      view = next
      epoch = nextEpoch
      rowIDs = new WeakMap()
      sequence = 0
      next.contentDOM.addEventListener("beforeinput", input => {
        if (view === next) event("beforeinput", {type: input.inputType, composing: input.isComposing})
      }, true)
      for (const kind of ["compositionstart", "compositionupdate", "compositionend"]) {
        next.contentDOM.addEventListener(kind, () => { if (view === next) event(kind) }, true)
      }
      if (enabled) event("open", {lines: next.state.doc.lines})
    },
    setEnabled(next) {
      if (enabled && !next) flush()
      enabled = next
      if (enabled && view) event("armed", {lines: view.state.doc.lines})
    },
    update(update) {
      if (update.view === view && (update.docChanged || update.viewportChanged)) {
        event("transaction", {
          changed: update.docChanged, viewportChanged: update.viewportChanged, composing: update.view.composing
        })
      }
    }
  }
}
