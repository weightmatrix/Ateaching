import {Transaction} from "@codemirror/state"
import {syntaxTree} from "@codemirror/language"

// 上课 / 教案沉浸编辑全链路性能采样。
// 覆盖：同步 dispatch 阶段、按键到下一帧上屏(Key-to-Paint / rAF 帧耗时)、
// WebContent 主线程卡顿(stutter / longtask)、增量复用命中分布与规模上下文。
// 固定内存上限聚合后异步批量上报，避免诊断本身随文档增长或阻塞输入。
const slowThreshold = 6
const frameDropThreshold = 20
const stutterThreshold = 32
const nonEditThreshold = 4
const maxValues = 4096
const maxSlow = 32
const bucketLimits = [50_000, 150_000, 300_000]

let enabled = false
let meta = {mode: "-", presentation: "-", epoch: 0, docLen: 0, docLines: 0}
let sender = null
let stats = null
let timer = 0
let flushPendingCount = 0
let dispatchDepth = 0
let activeSample = null

// 按键到上屏(Key-to-Paint)追踪
let lastInputAt = 0
let lastInputKind = ""
let pendingFrameMeasure = null
let raf1Id = 0
let raf2Id = 0

// 活跃输入期帧心跳卡顿监控
let stutterRafId = 0
let stutterLastAt = 0
let stutterUntil = 0
let longTaskObserver = null
let attachedDom = null
let attachedCleanup = null

function now() {
  return typeof performance !== "undefined" ? performance.now() : Date.now()
}

function round(ms, digits = 2) {
  if (!Number.isFinite(ms)) return 0
  const factor = 10 ** digits
  return Math.round(ms * factor) / factor
}

function freshStats() {
  return {
    started: now(),
    samples: 0,
    droppedFrames: 0,
    severeFrames: 0,
    stages: new Map(),
    events: new Map(),
    nonEditEvents: new Map(),
    frameMetrics: new Map(),
    reuse: new Map(),
    buckets: new Map(),
    slow: [],
    stutters: [],
    recent: []
  }
}

function bucketName(docLen) {
  if (docLen <= bucketLimits[0]) return "≤50K"
  if (docLen <= bucketLimits[1]) return "50–150K"
  if (docLen <= bucketLimits[2]) return "150–300K"
  return ">300K"
}

function addValue(entry, value) {
  entry.count += 1
  entry.sum += value
  if (value > entry.max) entry.max = value
  if (entry.values.length < maxValues) entry.values.push(value)
  else entry.values[(entry.count - 1) % maxValues] = value
}

function enter(map, key) {
  let entry = map.get(key)
  if (!entry) {
    entry = {count: 0, sum: 0, max: 0, values: []}
    map.set(key, entry)
  }
  return entry
}

function percentile(values, ratio) {
  if (!values.length) return 0
  const sorted = values.slice().sort((a, b) => a - b)
  return sorted[Math.min(sorted.length - 1, Math.max(0, Math.ceil(sorted.length * ratio) - 1))]
}

function summarize(entry) {
  if (!entry || !entry.count) return {count: 0, avg: 0, p95: 0, max: 0}
  return {
    count: entry.count,
    avg: round(entry.sum / entry.count),
    p95: round(percentile(entry.values, 0.95)),
    max: round(entry.max)
  }
}

function summarizeSample(sample) {
  const stages = {}
  for (const [name, value] of Object.entries(sample.stages)) stages[name] = round(value)
  return {
    event: sample.event,
    docLen: sample.docLen,
    docLines: sample.docLines ?? 0,
    vpLen: sample.vpLen ?? 0,
    treeLen: sample.treeLen ?? 0,
    domLines: sample.domLines ?? 0,
    totalMs: round(sample.totalMs),
    stages,
    line: sample.line ?? 0,
    lineLen: sample.lineLen ?? 0,
    prefix: sample.prefix ?? "",
    reuse: sample.reuse ?? "",
    presentation: sample.presentation ?? meta.presentation,
    atMs: round(now() - stats.started, 0)
  }
}

function recordBucketMetric(docLen, metricName, value) {
  const key = bucketName(docLen) + ":metrics"
  let map = stats.buckets.get(key)
  if (!map) {
    map = new Map()
    stats.buckets.set(key, map)
  }
  addValue(enter(map, metricName), value)
}

function recordSample(sample) {
  if (!enabled || !stats) return
  stats.samples += 1
  const summary = summarizeSample(sample)
  const eventEntry = enter(stats.events, sample.event)
  addValue(eventEntry, sample.totalMs)
  for (const [name, value] of Object.entries(sample.stages)) {
    addValue(enter(stats.stages, name), value)
  }
  if (sample.reuseKey) {
    addValue(enter(stats.reuse, sample.reuseKey), sample.totalMs)
    recordBucketMetric(sample.docLen, sample.reuseHit ? "reuseHit" : "reuseMiss", 1)
  }
  const bucket = enter(stats.buckets, bucketName(sample.docLen))
  addValue(bucket, sample.totalMs)
  let bucketDetail = stats.buckets.get(bucketName(sample.docLen) + ":stages")
  if (!bucketDetail) {
    bucketDetail = new Map()
    stats.buckets.set(bucketName(sample.docLen) + ":stages", bucketDetail)
  }
  for (const [name, value] of Object.entries(sample.stages)) {
    addValue(enter(bucketDetail, name), value)
  }
  stats.recent.push(summary)
  if (stats.recent.length > 12) stats.recent.shift()
  const stageMax = Object.values(sample.stages).reduce((max, value) => Math.max(max, value), 0)
  if (sample.totalMs >= slowThreshold || stageMax >= slowThreshold) {
    stats.slow.push(summary)
    stats.slow.sort((a, b) => b.totalMs - a.totalMs)
    if (stats.slow.length > maxSlow) stats.slow.length = maxSlow
  }
  flushPendingCount += 1
  scheduleFlush()
}

function recordStutter(kind, ms, detail = "") {
  if (!enabled || !stats) return
  addValue(enter(stats.frameMetrics, kind), ms)
  stats.stutters.push({
    kind,
    ms: round(ms),
    docLen: meta.docLen,
    docLines: meta.docLines,
    presentation: meta.presentation,
    detail,
    atMs: round(now() - stats.started, 0)
  })
  stats.stutters.sort((a, b) => b.ms - a.ms)
  if (stats.stutters.length > maxSlow) stats.stutters.length = maxSlow
  flushPendingCount += 1
  scheduleFlush()
}

function scheduleFlush() {
  if (timer) return
  const wait = flushPendingCount >= 40 ? 320 : 1200
  timer = setTimeout(() => {
    timer = 0
    flushPerfDiagnostics(false)
  }, wait)
}

function cancelFrameMeasures() {
  if (raf1Id && typeof cancelAnimationFrame === "function") cancelAnimationFrame(raf1Id)
  if (raf2Id && typeof cancelAnimationFrame === "function") cancelAnimationFrame(raf2Id)
  if (stutterRafId && typeof cancelAnimationFrame === "function") cancelAnimationFrame(stutterRafId)
  raf1Id = 0
  raf2Id = 0
  stutterRafId = 0
  pendingFrameMeasure = null
}

function startStutterWatch() {
  if (!enabled || typeof requestAnimationFrame !== "function") return
  stutterUntil = now() + 2000
  if (stutterRafId) return
  stutterLastAt = now()
  const tick = () => {
    stutterRafId = 0
    if (!enabled || !stats) return
    const current = now()
    const gap = current - stutterLastAt
    stutterLastAt = current
    if (gap >= stutterThreshold) {
      recordStutter("rafGap", gap, `input=${lastInputKind || "-"}`)
    }
    if (current < stutterUntil) {
      stutterRafId = requestAnimationFrame(tick)
    }
  }
  stutterRafId = requestAnimationFrame(tick)
}

function scheduleFrameMeasure(inputAt, dispatchStart, dispatchEnd, docLen, eventName) {
  if (!enabled || !stats || typeof requestAnimationFrame !== "function") return
  if (pendingFrameMeasure) {
    // 连续高速输入合并到同一帧：保留最早的输入时间与最晚的 dispatch 结束时间
    pendingFrameMeasure.dispatchEnd = dispatchEnd
    pendingFrameMeasure.docLen = docLen
    pendingFrameMeasure.eventName = eventName
    return
  }
  pendingFrameMeasure = {
    inputAt: inputAt > 0 && dispatchStart - inputAt <= 400 ? inputAt : dispatchStart,
    dispatchStart,
    dispatchEnd,
    docLen,
    eventName
  }
  raf1Id = requestAnimationFrame(() => {
    raf1Id = 0
    const measure = pendingFrameMeasure
    if (!measure || !enabled || !stats) {
      pendingFrameMeasure = null
      return
    }
    const raf1At = now()
    const toRafMs = Math.max(0, raf1At - measure.dispatchEnd)
    addValue(enter(stats.frameMetrics, "toRafMs"), toRafMs)
    recordBucketMetric(measure.docLen, "toRafMs", toRafMs)
    raf2Id = requestAnimationFrame(() => {
      raf2Id = 0
      pendingFrameMeasure = null
      if (!enabled || !stats) return
      const raf2At = now()
      const frameMs = Math.max(0, raf2At - raf1At)
      const keyToPaintMs = Math.max(0, raf2At - measure.inputAt)
      addValue(enter(stats.frameMetrics, "frameMs"), frameMs)
      addValue(enter(stats.frameMetrics, "keyToPaintMs"), keyToPaintMs)
      recordBucketMetric(measure.docLen, "frameMs", frameMs)
      recordBucketMetric(measure.docLen, "keyToPaintMs", keyToPaintMs)
      if (frameMs >= frameDropThreshold) {
        stats.droppedFrames += 1
        recordBucketMetric(measure.docLen, "droppedFrames", 1)
      }
      if (frameMs >= 50) {
        stats.severeFrames += 1
      }
      if (frameMs >= stutterThreshold || keyToPaintMs >= 50) {
        recordStutter("slowFrame", frameMs, `${measure.eventName} toRaf=${round(toRafMs)}ms k2p=${round(keyToPaintMs)}ms`)
      } else {
        flushPendingCount += 1
        scheduleFlush()
      }
    })
  })
}

function installLongTaskObserver() {
  if (longTaskObserver || typeof PerformanceObserver === "undefined") return
  try {
    const supported = PerformanceObserver.supportedEntryTypes
    if (!supported || !supported.includes("longtask")) return
    longTaskObserver = new PerformanceObserver(list => {
      if (!enabled || !stats) return
      for (const entry of list.getEntries()) {
        if (entry.duration >= stutterThreshold) {
          recordStutter("longtask", entry.duration, entry.name || "self")
        }
      }
    })
    longTaskObserver.observe({entryTypes: ["longtask"]})
  } catch {}
}

function attachInputListeners(view) {
  if (attachedCleanup) {
    attachedCleanup()
    attachedCleanup = null
  }
  if (!view?.dom) return
  attachedDom = view.dom
  const markInput = kind => () => {
    if (!enabled) return
    lastInputAt = now()
    lastInputKind = kind
    startStutterWatch()
  }
  const onKeyDown = markInput("keydown")
  const onBeforeInput = markInput("beforeinput")
  const onCompositionUpdate = markInput("composition")
  const onPageHide = () => flushPerfDiagnostics(true)
  const onVisibility = () => {
    if (document.visibilityState === "hidden") flushPerfDiagnostics(true)
  }
  view.dom.addEventListener("keydown", onKeyDown, true)
  view.dom.addEventListener("beforeinput", onBeforeInput, true)
  view.dom.addEventListener("compositionupdate", onCompositionUpdate, true)
  window.addEventListener("pagehide", onPageHide)
  document.addEventListener("visibilitychange", onVisibility)
  attachedCleanup = () => {
    view.dom.removeEventListener("keydown", onKeyDown, true)
    view.dom.removeEventListener("beforeinput", onBeforeInput, true)
    view.dom.removeEventListener("compositionupdate", onCompositionUpdate, true)
    window.removeEventListener("pagehide", onPageHide)
    document.removeEventListener("visibilitychange", onVisibility)
    attachedDom = null
  }
}

function buildPayload() {
  if (!stats) return null
  const stages = {}
  for (const [name, entry] of stats.stages) stages[name] = summarize(entry)
  const events = {}
  for (const [name, entry] of stats.events) events[name] = summarize(entry)
  const nonEditEvents = {}
  for (const [name, entry] of stats.nonEditEvents) nonEditEvents[name] = summarize(entry)
  const frameMetrics = {}
  for (const [name, entry] of stats.frameMetrics) frameMetrics[name] = summarize(entry)
  const reuse = {}
  for (const [name, entry] of stats.reuse) reuse[name] = summarize(entry)
  const buckets = {}
  for (const [name, entry] of stats.buckets) {
    if (name.endsWith(":stages") || name.endsWith(":metrics")) continue
    const detailMap = stats.buckets.get(name + ":stages")
    const detail = {}
    if (detailMap) {
      for (const [stage, stageEntry] of detailMap) detail[stage] = summarize(stageEntry)
    }
    const metricMap = stats.buckets.get(name + ":metrics")
    const metrics = {}
    if (metricMap) {
      for (const [metric, metricEntry] of metricMap) metrics[metric] = summarize(metricEntry)
    }
    buckets[name] = {...summarize(entry), stages: detail, metrics}
  }
  return {
    kind: "perfDiag",
    version: 3,
    mode: meta.mode,
    presentation: meta.presentation,
    epoch: meta.epoch,
    docLen: meta.docLen,
    docLines: meta.docLines,
    sampleCount: stats.samples,
    droppedFrames: stats.droppedFrames,
    severeFrames: stats.severeFrames,
    elapsedMs: round(now() - stats.started, 0),
    stages,
    events,
    nonEditEvents,
    frameMetrics,
    reuse,
    buckets,
    slow: stats.slow.slice(0, maxSlow),
    stutters: stats.stutters.slice(0, maxSlow),
    recent: stats.recent.slice(-6)
  }
}

export function flushPerfDiagnostics(force = false) {
  if (!enabled || !stats || !sender) return null
  if (!force && flushPendingCount === 0) return null
  if (timer) {
    clearTimeout(timer)
    timer = 0
  }
  flushPendingCount = 0
  const payload = buildPayload()
  try { sender(payload) } catch {}
  return payload
}

function startSample(event, view, docBefore, external = false) {
  return {
    event,
    started: now(),
    docBefore,
    view,
    stages: {},
    external
  }
}

function collectViewContext(view, rootState) {
  const doc = rootState?.doc ?? view?.state?.doc
  const docLen = doc?.length ?? meta.docLen
  const docLines = doc?.lines ?? meta.docLines
  const vpLen = view?.viewport ? Math.max(0, view.viewport.to - view.viewport.from) : 0
  const domLines = view?.contentDOM ? view.contentDOM.childElementCount : 0
  let treeLen = 0
  if (rootState) {
    try { treeLen = syntaxTree(rootState).length } catch {}
  }
  meta.docLen = docLen
  meta.docLines = docLines
  return {doc, docLen, docLines, vpLen, domLines, treeLen}
}

function finishSample(sample, view, docBefore, totalMs) {
  const endedAt = now()
  const rootState = meta.rootState ? meta.rootState() : view.state
  const docChanged = view.state.doc !== docBefore
  const ctx = collectViewContext(view, rootState)

  if (!docChanged) {
    if (totalMs >= nonEditThreshold) {
      addValue(enter(stats.nonEditEvents, sample.event), totalMs)
      if (totalMs >= slowThreshold) {
        const line = ctx.doc ? ctx.doc.lineAt(Math.max(0, Math.min(rootState?.selection?.main.head ?? 0, ctx.doc.length))) : null
        stats.slow.push(summarizeSample({
          event: `nonEdit:${sample.event}`,
          docLen: ctx.docLen,
          docLines: ctx.docLines,
          vpLen: ctx.vpLen,
          treeLen: ctx.treeLen,
          domLines: ctx.domLines,
          totalMs,
          stages: {...sample.stages},
          line: line?.number ?? 0,
          lineLen: line?.text.length ?? 0,
          prefix: line ? line.text.slice(0, 12) : "",
          reuse: "",
          presentation: meta.presentation
        }))
        stats.slow.sort((a, b) => b.totalMs - a.totalMs)
        if (stats.slow.length > maxSlow) stats.slow.length = maxSlow
      }
      flushPendingCount += 1
      scheduleFlush()
    }
    return
  }

  const reuse = meta.lastReuse ? meta.lastReuse() : null
  const line = ctx.doc ? ctx.doc.lineAt(Math.max(0, Math.min(rootState?.selection?.main.head ?? 0, ctx.doc.length))) : null
  const stages = {...sample.stages}
  if (reuse) {
    stages.reuseReportedMs = reuse.ms || 0
  }
  if (lastInputAt > 0 && sample.started - lastInputAt >= 0 && sample.started - lastInputAt <= 400) {
    const inputLag = sample.started - lastInputAt
    addValue(enter(stats.frameMetrics, "inputToDispatchMs"), inputLag)
  }
  const reuseKey = reuse ? `${reuse.hit ? "hit" : "miss"}:${reuse.branch}:${reuse.reason}` : ""
  recordSample({
    event: sample.event,
    docLen: ctx.docLen,
    docLines: ctx.docLines,
    vpLen: ctx.vpLen,
    treeLen: ctx.treeLen,
    domLines: ctx.domLines,
    totalMs,
    stages,
    line: line?.number ?? 0,
    lineLen: line?.text.length ?? 0,
    prefix: line ? line.text.slice(0, 12) : "",
    reuse: reuse ? `${reuseKey}:win${reuse.windowLen ?? 0}` : "",
    reuseKey,
    reuseHit: Boolean(reuse?.hit),
    presentation: meta.presentation
  })
  scheduleFrameMeasure(lastInputAt, sample.started, endedAt, ctx.docLen, sample.event)
  startStutterWatch()
}

export const perf = {
  get enabled() { return enabled },
  get active() { return Boolean(activeSample) },

  configure(options = {}) {
    const nextEnabled = options.enabled !== false
    const nextMode = options.mode ?? meta.mode
    const nextEpoch = options.epoch ?? meta.epoch
    const nextPresentation = options.presentation ?? meta.presentation
    const identityChanged = nextEpoch !== meta.epoch || nextMode !== meta.mode
    if (identityChanged && enabled && stats && flushPendingCount > 0) {
      flushPerfDiagnostics(true)
    }
    enabled = nextEnabled
    meta.mode = nextMode
    meta.epoch = nextEpoch
    meta.presentation = nextPresentation
    if (options.sender) sender = options.sender
    if (options.rootState) meta.rootState = options.rootState
    if (options.lastReuse) meta.lastReuse = options.lastReuse
    if (options.lastPreview) meta.lastPreview = options.lastPreview
    if (identityChanged || !stats) {
      if (timer) {
        clearTimeout(timer)
        timer = 0
      }
      cancelFrameMeasures()
      stats = freshStats()
      flushPendingCount = 0
    }
    if (enabled) installLongTaskObserver()
  },

  setPresentation(presentation) {
    meta.presentation = presentation || "-"
  },

  setDocLen(length) {
    meta.docLen = length
  },

  measure(name, action) {
    if (!activeSample) return action()
    const started = now()
    try { return action() }
    finally { activeSample.stages[name] = (activeSample.stages[name] || 0) + (now() - started) }
  },

  measureExternal(event, action) {
    if (!enabled) return action()
    if (activeSample) return this.measure(event, action)
    const sample = startSample(event, null, null, true)
    activeSample = sample
    const started = now()
    try {
      return action()
    } finally {
      const total = now() - started
      activeSample = null
      finishExternalSample(sample, total)
    }
  },

  enterDispatch(event, view) {
    if (!enabled) return null
    dispatchDepth += 1
    if (dispatchDepth > 1) {
      if (activeSample) {
        this._nested = (this._nested || 0) + 1
      }
      return null
    }
    const sample = startSample(event, view, view.state.doc)
    activeSample = sample
    return sample
  },

  leaveDispatch(sample, view, totalMs) {
    if (!enabled) return
    dispatchDepth = Math.max(0, dispatchDepth - 1)
    if (!sample) {
      if (activeSample) {
        activeSample.stages.nestedDispatch = (activeSample.stages.nestedDispatch || 0) + totalMs
      }
      return
    }
    if (activeSample === sample) activeSample = null
    finishSample(sample, view, sample.docBefore, totalMs)
  }
}

function finishExternalSample(sample, totalMs) {
  const rootState = meta.rootState ? meta.rootState() : sample.view?.state
  if (!rootState) return
  const ctx = collectViewContext(sample.view, rootState)
  const line = ctx.doc
    ? ctx.doc.lineAt(Math.max(0, Math.min(rootState.selection?.main.head ?? 0, ctx.doc.length)))
    : null
  recordSample({
    event: sample.event,
    docLen: ctx.docLen,
    docLines: ctx.docLines,
    vpLen: ctx.vpLen,
    treeLen: ctx.treeLen,
    domLines: ctx.domLines,
    totalMs,
    stages: {...sample.stages},
    line: line?.number ?? 0,
    lineLen: line?.text.length ?? 0,
    prefix: line ? line.text.slice(0, 12) : "",
    reuse: "",
    presentation: meta.presentation
  })
}

// 包装 EditorView.dispatch 以纳入事务过滤、状态更新、插件更新与回传消息的同步总耗时，
// 并挂载按键到上屏帧耗时(Key-to-Paint)与卡顿监控。
export function traceDispatch(view) {
  attachInputListeners(view)
  const original = view.dispatch
  view.dispatch = function (...input) {
    if (!enabled) return original.apply(view, input)
    const first = input[0]
    let event = "dispatch"
    if (first instanceof Transaction) event = first.annotation(Transaction.userEvent) || "dispatch"
    else if (input.length === 1 && Array.isArray(first)) {
      event = first[0] instanceof Transaction ? first[0].annotation(Transaction.userEvent) || "dispatch" : "dispatch"
    } else if (first && typeof first === "object") {
      event = first.userEvent || (first.changes ? "input.type" : "dispatch")
    }
    const started = now()
    const sample = perf.enterDispatch(event, view)
    try {
      return original.apply(view, input)
    } finally {
      perf.leaveDispatch(sample, view, now() - started)
    }
  }
  return view
}

export function exposePerfDiagnosticsForTesting() {
  if (typeof window !== "undefined") {
    window.__perfDiagSnapshot = () => buildPayload()
    window.__perfDiagFlush = force => flushPerfDiagnostics(force)
  }
}
