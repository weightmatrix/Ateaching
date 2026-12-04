// WebKit retains native wheel and keyboard scrolling. This rail owns only the thumb drag.
let dragID = 0

export function installScrollThumb(view) {
  const bridge = window.webkit?.messageHandlers?.markdownScrollMotion
  if (!bridge) return

  const scroller = view.scrollDOM
  const rail = document.createElement("div")
  const thumb = document.createElement("div")
  rail.className = "md-scroll-rail"
  thumb.className = "md-scroll-thumb"
  thumb.tabIndex = 0
  thumb.setAttribute("role", "scrollbar")
  thumb.setAttribute("aria-label", "垂直滚动条")
  thumb.setAttribute("aria-orientation", "vertical")
  thumb.setAttribute("aria-valuemin", "0")
  scroller.id = "md-immersive-scroll-content"
  thumb.setAttribute("aria-controls", scroller.id)
  rail.append(thumb)
  view.dom.append(rail)
  view.dom.classList.add("md-scroll-thumb-enabled")

  let drag = null, paintFrame = 0, motionFrame = 0
  let awaitingSample = false
  const maxScroll = () => Math.max(0, scroller.scrollHeight - scroller.clientHeight)
  const clamp = (value, max) => Math.min(max, Math.max(0, value))
  const thumbHeight = () => Math.min(rail.clientHeight, Math.max(28,
    rail.clientHeight * scroller.clientHeight / Math.max(1, scroller.scrollHeight)))
  const paint = () => {
    paintFrame = 0
    const max = maxScroll()
    rail.hidden = max <= 0
    if (!max) return
    const height = thumbHeight()
    const fraction = drag ? drag.fraction : clamp(scroller.scrollTop, max) / max
    thumb.style.height = `${height}px`
    thumb.style.transform = `translateY(${fraction * (rail.clientHeight - height)}px)`
    thumb.setAttribute("aria-valuemax", String(Math.round(max)))
    thumb.setAttribute("aria-valuenow", String(Math.round(fraction * max)))
  }
  const schedulePaint = () => {
    if (!paintFrame) paintFrame = requestAnimationFrame(paint)
  }
  const scheduleMotion = () => {
    if (drag && !awaitingSample && !motionFrame) motionFrame = requestAnimationFrame(sample)
  }
  const sample = async timestamp => {
    motionFrame = 0
    const active = drag
    if (!active) return
    const target = active.fraction * maxScroll()
    awaitingSample = true
    try {
      const position = await bridge.postMessage({
        drag: active.id, target, current: scroller.scrollTop, time: timestamp / 1000
      })
      if (drag !== active) return
      if (!Number.isFinite(position)) {
        scroller.scrollTop = active.fraction * maxScroll()
        return
      }
      scroller.scrollTop = clamp(position, maxScroll())
      if (Math.abs(position - active.fraction * maxScroll()) >= 0.2) active.needsFrame = true
    } catch {
      if (drag === active) scroller.scrollTop = active.fraction * maxScroll()
    } finally {
      awaitingSample = false
      if (drag?.needsFrame) {
        drag.needsFrame = false
        scheduleMotion()
      }
    }
  }
  const updateTarget = event => {
    const range = Math.max(1, rail.clientHeight - thumbHeight())
    drag.fraction = clamp((event.clientY - rail.getBoundingClientRect().top - drag.offset) / range, 1)
    drag.needsFrame = true
    schedulePaint()
    scheduleMotion()
  }
  const stop = (event, commit) => {
    if (drag?.pointer !== event.pointerId) return
    if (commit) {
      updateTarget(event)
      scroller.scrollTop = drag.fraction * maxScroll()
    }
    drag = null
    rail.classList.remove("dragging")
    schedulePaint()
  }
  thumb.addEventListener("pointerdown", event => {
    if (event.button !== 0 || drag || !maxScroll()) return
    event.preventDefault()
    thumb.setPointerCapture(event.pointerId)
    drag = {
      id: ++dragID, pointer: event.pointerId, offset: event.clientY - thumb.getBoundingClientRect().top,
      fraction: clamp(scroller.scrollTop, maxScroll()) / maxScroll(), needsFrame: false
    }
    rail.classList.add("dragging")
  })
  thumb.addEventListener("pointermove", event => {
    if (drag?.pointer === event.pointerId) updateTarget(event)
  })
  thumb.addEventListener("pointerup", event => stop(event, true))
  thumb.addEventListener("pointercancel", event => stop(event, false))
  thumb.addEventListener("lostpointercapture", event => stop(event, false))
  rail.addEventListener("pointerdown", event => {
    if (event.target !== rail || event.button !== 0) return
    event.preventDefault()
    scroller.scrollTop += (event.clientY < thumb.getBoundingClientRect().top ? -1 : 1) * scroller.clientHeight
  })
  thumb.addEventListener("keydown", event => {
    const changes = {ArrowDown: 40, ArrowUp: -40, PageDown: scroller.clientHeight,
      PageUp: -scroller.clientHeight, Home: -maxScroll(), End: maxScroll()}
    if (!Object.hasOwn(changes, event.key)) return
    event.preventDefault()
    scroller.scrollTop += changes[event.key]
  })
  const observer = new ResizeObserver(schedulePaint)
  observer.observe(scroller)
  observer.observe(view.contentDOM)
  scroller.addEventListener("scroll", schedulePaint, {passive: true})
  schedulePaint()
  return () => {
    drag = null
    observer.disconnect()
    scroller.removeEventListener("scroll", schedulePaint)
    if (paintFrame) cancelAnimationFrame(paintFrame)
    if (motionFrame) cancelAnimationFrame(motionFrame)
    rail.remove()
  }
}
