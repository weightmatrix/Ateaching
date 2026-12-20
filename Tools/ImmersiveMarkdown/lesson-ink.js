// Classroom ink stays in the WebView. Swift receives no pointer samples.
const tileHeight = 512
const eraserRadius = 12
const strayStartJump = 80
const strayMidJump = 160
const strayEndJump = 80

function strokeStore() {
  const strokes = new Set()
  const tiles = new Map()
  const tilesFor = (top, bottom, visit) => {
    for (let key = Math.floor(top / tileHeight); key <= Math.floor(bottom / tileHeight); key++) visit(key)
  }
  return {
    get size() { return strokes.size },
    add(stroke) {
      strokes.add(stroke)
      tilesFor(stroke.top, stroke.bottom, key => {
        if (!tiles.has(key)) tiles.set(key, new Set())
        tiles.get(key).add(stroke)
      })
    },
    remove(stroke) {
      strokes.delete(stroke)
      tilesFor(stroke.top, stroke.bottom, key => {
        const tile = tiles.get(key)
        tile.delete(stroke)
        if (!tile.size) tiles.delete(key)
      })
    },
    visible(top, bottom) {
      const result = new Set()
      tilesFor(top, bottom, key => {
        for (const stroke of tiles.get(key) || []) result.add(stroke)
      })
      return [...result].sort((a, b) => a.order - b.order)
    },
    clear() { strokes.clear(); tiles.clear() }
  }
}

const midpoint = (a, b) => ({x: (a.x + b.x) / 2, y: (a.y + b.y) / 2})

export function createLessonInk(onEscape) {
  const documentInk = strokeStore()
  const whiteboardInk = strokeStore()
  let options = null
  let scroller, overlay, completed, live, observer
  let stroke, pointer, frame = 0
  let dirty = true
  let nextStrokeOrder = 0
  let width = 0, height = 0, scale = 1, left = 0, top = 0

  const store = () => options?.whiteboard ? whiteboardInk : documentInk
  const origin = () => options?.whiteboard ? {x: 0, y: 0} : {x: left, y: top}
  const blocksEditing = () => !!(options?.tool || options?.whiteboard)

  function frameSoon() {
    if (overlay && !frame) frame = requestAnimationFrame(paint)
  }

  function positionOverlay() {
    width = scroller.clientWidth
    height = scroller.clientHeight
    left = scroller.scrollLeft
    top = scroller.scrollTop
    scale = Math.min(devicePixelRatio || 1, 2)
    overlay.style.width = width + "px"
    overlay.style.height = height + "px"
    overlay.style.transform = "translate(" + left + "px," + top + "px)"
    for (const canvas of [completed, live]) {
      const pixelsWide = Math.round(width * scale), pixelsHigh = Math.round(height * scale)
      if (canvas.width !== pixelsWide) canvas.width = pixelsWide
      if (canvas.height !== pixelsHigh) canvas.height = pixelsHigh
    }
  }

  function clear(context) {
    context.setTransform(1, 0, 0, 1, 0, 0)
    context.clearRect(0, 0, context.canvas.width, context.canvas.height)
  }

  function draw(context, path, ink) {
    const offset = origin()
    context.setTransform(scale, 0, 0, scale, -offset.x * scale, -offset.y * scale)
    context.lineWidth = ink.width
    context.lineCap = "round"
    context.lineJoin = "round"
    context.strokeStyle = ink.color
    context.stroke(path)
  }

  function paint() {
    frame = 0
    if (!overlay) return
    const completedContext = completed.getContext("2d")
    const liveContext = live.getContext("2d")
    const redraw = dirty || width !== scroller.clientWidth || height !== scroller.clientHeight
      || left !== scroller.scrollLeft || top !== scroller.scrollTop || scale !== Math.min(devicePixelRatio || 1, 2)
    if (redraw) {
      positionOverlay()
      dirty = false
      clear(completedContext)
      clear(liveContext)
      const offset = origin()
      for (const finished of store().visible(offset.y, offset.y + height)) {
        if (finished.bottom >= offset.y && finished.top <= offset.y + height
            && finished.right >= offset.x && finished.left <= offset.x + width) {
          draw(completedContext, finished.path, finished)
        }
      }
      if (stroke?.moved) draw(liveContext, stroke.path, stroke)
    }

    if (!stroke?.pending.length) return
    const segment = new Path2D()
    segment.moveTo(stroke.tail.x, stroke.tail.y)
    for (const point of stroke.pending) {
      const middle = midpoint(stroke.last, point)
      for (const path of [stroke.path, segment]) {
        path.quadraticCurveTo(stroke.last.x, stroke.last.y, middle.x, middle.y)
      }
      stroke.tail = middle
      stroke.last = point
      const padding = stroke.width / 2 + 1
      stroke.left = Math.min(stroke.left, point.x - padding)
      stroke.right = Math.max(stroke.right, point.x + padding)
      stroke.top = Math.min(stroke.top, point.y - padding)
      stroke.bottom = Math.max(stroke.bottom, point.y + padding)
      stroke.moved = true
    }
    stroke.pending.length = 0
    draw(liveContext, segment, stroke)
  }

  function finishStroke() {
    if (!stroke) return
    if (frame) { cancelAnimationFrame(frame); frame = 0 }
    if (stroke.pending.length) paint()
    if (stroke.moved) {
      stroke.path.lineTo(stroke.last.x, stroke.last.y)
      store().add(stroke)
    }
    stroke = null
    dirty = true
    frameSoon()
  }

  function pointFor(event) {
    const rect = scroller.getBoundingClientRect()
    const offset = options.whiteboard ? {x: 0, y: 0} : {x: scroller.scrollLeft, y: scroller.scrollTop}
    return {x: event.clientX - rect.left + offset.x, y: event.clientY - rect.top + offset.y}
  }

  function erase(point) {
    const context = live.getContext("2d")
    context.save()
    context.setTransform(1, 0, 0, 1, 0, 0)
    context.lineCap = "round"
    context.lineJoin = "round"
    for (const candidate of store().visible(point.y - eraserRadius, point.y + eraserRadius)) {
      if (point.x < candidate.left - eraserRadius || point.x > candidate.right + eraserRadius) continue
      context.lineWidth = candidate.width + eraserRadius * 2
      if (context.isPointInStroke(candidate.path, point.x, point.y)) {
        store().remove(candidate)
        dirty = true
      }
    }
    context.restore()
    if (dirty) frameSoon()
  }

  function samples(event) {
    const coalesced = event.getCoalescedEvents?.()
    return coalesced?.length ? coalesced : [event]
  }

  function startStrokeAt(point) {
    const path = new Path2D()
    path.moveTo(point.x, point.y)
    const padding = options.width / 2 + 1
    stroke = {
      path, last: point, tail: point, pending: [], moved: false,
      left: point.x - padding, right: point.x + padding, top: point.y - padding, bottom: point.y + padding,
      width: options.width, color: options.color, order: nextStrokeOrder++
    }
  }

  function onDown(event) {
    event.preventDefault()
    event.stopPropagation()
    if (pointer || event.button !== 0) return
    overlay.setPointerCapture(event.pointerId)
    pointer = {id: event.pointerId, touch: event.pointerType === "touch", y: event.clientY}
    if (pointer.touch || !options.tool) return
    const point = pointFor(event)
    if (options.tool === "eraser") {
      erase(point)
    } else {
      startStrokeAt(point)
    }
  }

  function onMove(event, isEnd = false) {
    if (pointer?.id !== event.pointerId) return
    event.preventDefault()
    event.stopPropagation()
    if (pointer.touch) {
      if (!options.whiteboard) scroller.scrollTop += pointer.y - event.clientY
      pointer.y = event.clientY
      return
    }
    for (const sample of samples(event)) {
      const point = pointFor(sample)
      if (stroke) {
        const previous = stroke.pending.at(-1) || stroke.last
        const distance = Math.hypot(point.x - previous.x, point.y - previous.y)
        if (distance === 0) continue
        if (isEnd && distance > strayEndJump) continue
        if (!stroke.moved && stroke.pending.length === 0 && distance > strayStartJump) {
          startStrokeAt(point)
          continue
        }
        if (distance > strayMidJump) {
          finishStroke()
          if (!isEnd) startStrokeAt(point)
          continue
        }
        stroke.pending.push(point)
      } else if (options.tool === "eraser") {
        erase(point)
      }
    }
    if (stroke?.pending.length) frameSoon()
  }

  function onUp(event) {
    if (pointer?.id !== event.pointerId) return
    if (stroke && event.type === "pointerup") onMove(event, true)
    pointer = null
    finishStroke()
    event.stopPropagation()
  }

  function onScroll() {
    frameSoon()
  }

  function attach(nextScroller) {
    if (scroller) detach()
    scroller = nextScroller
    updateMount()
  }

  function updateMount() {
    if (options && (blocksEditing() || documentInk.size)) {
      mount()
    } else if (overlay) {
      const current = scroller
      detach()
      scroller = current
    }
  }

  function mount() {
    if (!scroller || overlay) return
    overlay = document.createElement("div")
    overlay.className = "md-lesson-ink"
    overlay.setAttribute("aria-hidden", "true")
    overlay.tabIndex = -1
    completed = document.createElement("canvas")
    live = document.createElement("canvas")
    overlay.append(completed, live)
    scroller.classList.add("md-lesson-ink-scroller")
    scroller.append(overlay)
    scroller.addEventListener("scroll", onScroll, {passive: true})
    observer = new ResizeObserver(onScroll)
    observer.observe(scroller)
    overlay.addEventListener("pointerdown", onDown)
    overlay.addEventListener("pointermove", onMove)
    for (const event of ["pointerup", "pointercancel", "lostpointercapture"]) overlay.addEventListener(event, onUp)
    for (const event of ["click", "dblclick", "contextmenu"]) {
      overlay.addEventListener(event, value => { value.preventDefault(); value.stopPropagation() })
    }
    overlay.addEventListener("wheel", event => {
      if (options.whiteboard) event.preventDefault()
    }, {passive: false})
    updateClasses()
    dirty = true
    onScroll()
  }

  function detach() {
    finishStroke()
    if (frame) cancelAnimationFrame(frame)
    frame = 0
    pointer = null
    observer?.disconnect()
    scroller?.removeEventListener("scroll", onScroll)
    scroller?.classList.remove("md-lesson-ink-scroller")
    overlay?.remove()
    overlay = completed = live = scroller = observer = null
  }

  function updateClasses() {
    if (!overlay) return
    overlay.classList.toggle("md-ink-active", blocksEditing())
    overlay.classList.toggle("md-ink-whiteboard", options.whiteboard)
    overlay.classList.toggle("md-ink-eraser", options.tool === "eraser")
  }

  function configure(next) {
    if (!next) {
      if (scroller) {
        const current = scroller
        detach()
        scroller = current
      }
      documentInk.clear()
      whiteboardInk.clear()
      options = null
      return
    }
    const wasBlocked = blocksEditing()
    if (next.tool !== options?.tool || next.whiteboard !== options?.whiteboard) {
      finishStroke()
      pointer = null
    }
    if (next.whiteboard && !options?.whiteboard) whiteboardInk.clear()
    if (options && next.clearToken !== options.clearToken) {
      if (next.whiteboard) whiteboardInk.clear()
      else documentInk.clear()
      stroke = null
      pointer = null
    }
    options = next
    updateMount()
    updateClasses()
    if (!wasBlocked && blocksEditing()) overlay?.focus({preventScroll: true})
    dirty = true
    onScroll()
  }

  return {attach, detach, configure, blocksEditing, onEscape}
}
