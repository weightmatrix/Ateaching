// WebKit retains native wheel and keyboard scrolling. Only the latest thumb sample is applied per frame.

export function installScrollThumb(view) {
  if (!window.webkit?.messageHandlers?.immersive) return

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

  let drag = null, paintFrame = 0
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
    const track = Math.max(1, rail.clientHeight - height)
    const fraction = drag ? clamp((drag.y - drag.top - drag.offset) / track, 1)
      : clamp(scroller.scrollTop, max) / max
    if (drag && drag.y !== drag.appliedY) {
      scroller.scrollTop = fraction * max
      drag.appliedY = drag.y
    }
    thumb.style.height = `${height}px`
    thumb.style.transform = `translateY(${fraction * (rail.clientHeight - height)}px)`
    thumb.setAttribute("aria-valuemax", String(Math.round(max)))
    thumb.setAttribute("aria-valuenow", String(Math.round(fraction * max)))
  }
  const schedulePaint = () => {
    if (!paintFrame) paintFrame = requestAnimationFrame(paint)
  }
  const stop = (event, commit) => {
    if (drag?.pointer !== event.pointerId) return
    if (commit) {
      drag.y = event.clientY
      if (paintFrame) cancelAnimationFrame(paintFrame)
      paint()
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
      pointer: event.pointerId, offset: event.clientY - thumb.getBoundingClientRect().top,
      top: rail.getBoundingClientRect().top, y: event.clientY, appliedY: event.clientY
    }
    rail.classList.add("dragging")
  })
  thumb.addEventListener("pointermove", event => {
    if (drag?.pointer !== event.pointerId) return
    drag.y = event.clientY
    schedulePaint()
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
    rail.remove()
  }
}
