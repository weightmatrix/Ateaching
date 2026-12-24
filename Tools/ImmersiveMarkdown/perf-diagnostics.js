import {Transaction} from "@codemirror/state"

// 上课 / 教案沉浸编辑性能采样。只在文档 Changed 或显式阶段内累计，
// 以固定大小聚合后异步批量上报，避免诊断本身随文档增长或阻塞输入。
const slowThreshold = 6
const maxValues = 4096
const maxSlow = 32
const bucketLimits = [50_000, 150_000, 300_000]

let enabled = false
let meta = {mode: "-", presentation: "-", epoch: 0, docLen: 0}
let sender = null
let stats = null
let timer = 0
let lastFlush = 0
let flushPendingCount = 0
let dispatchDepth = 0
let activeSample = null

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
    stages: new Map(),
    events: new Map(),
    buckets: new Map(),
    slow: [],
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

function recordSample(sample) {
  if (!enabled || !stats) return
  stats.samples += 1
  const summary = summarizeSample(sample)
  const eventEntry = enter(stats.events, sample.event)
  addValue(eventEntry, sample.totalMs)
  for (const [name, value] of Object.entries(sample.stages)) {
    addValue(enter(stats.stages, name), value)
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

function scheduleFlush() {
  if (timer) return
  const wait = flushPendingCount >= 60 ? 320 : 1200
  timer = setTimeout(() => {
    timer = 0
    flush()
  }, wait)
}

function buildPayload() {
  if (!stats) return null
  const stages = {}
  for (const [name, entry] of stats.stages) stages[name] = summarize(entry)
  const events = {}
  for (const [name, entry] of stats.events) events[name] = summarize(entry)
  const buckets = {}
  for (const [name, entry] of stats.buckets) {
    if (name.endsWith(":stages")) continue
    const detailMap = stats.buckets.get(name + ":stages")
    const detail = {}
    if (detailMap) {
      for (const [stage, stageEntry] of detailMap) detail[stage] = summarize(stageEntry)
    }
    buckets[name] = {...summarize(entry), stages: detail}
  }
  return {
    kind: "perfDiag",
    version: 2,
    mode: meta.mode,
    presentation: meta.presentation,
    epoch: meta.epoch,
    docLen: meta.docLen,
    sampleCount: stats.samples,
    elapsedMs: round(now() - stats.started, 0),
    stages,
    events,
    buckets,
    slow: stats.slow.slice(0, maxSlow),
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
  lastFlush = now()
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

function finishSample(sample, view, docBefore, totalMs) {
  const rootState = meta.rootState ? meta.rootState() : view.state
  const docChanged = view.state.doc !== docBefore
  if (!docChanged) return
  const reuse = meta.lastReuse ? meta.lastReuse() : null
  const line = rootState?.doc ? rootState.doc.lineAt(Math.max(0, Math.min(rootState.selection?.main.head ?? 0, rootState.doc.length))) : null
  const stages = {...sample.stages}
  const docLen = rootState?.doc?.length ?? view.state.doc.length
  meta.docLen = docLen
  if (reuse) {
    stages.reuseReportedMs = reuse.ms || 0
  }
  recordSample({
    event: sample.event,
    docLen,
    totalMs,
    stages,
    line: line?.number ?? 0,
    lineLen: line?.text.length ?? 0,
    prefix: line ? line.text.slice(0, 12) : "",
    reuse: reuse ? `${reuse.hit ? "hit" : "miss"}:${reuse.branch}:${reuse.reason}:win${reuse.windowLen ?? 0}` : "",
    presentation: meta.presentation
  })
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
      stats = freshStats()
      flushPendingCount = 0
    }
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
  const docLen = rootState.doc.length ?? meta.docLen
  meta.docLen = docLen
  const line = rootState?.doc
    ? rootState.doc.lineAt(Math.max(0, Math.min(rootState.selection?.main.head ?? 0, rootState.doc.length)))
    : null
  recordSample({
    event: sample.event,
    docLen,
    totalMs,
    stages: {...sample.stages},
    line: line?.number ?? 0,
    lineLen: line?.text.length ?? 0,
    prefix: line ? line.text.slice(0, 12) : "",
    reuse: "",
    presentation: meta.presentation
  })
}

// 包装 EditorView.dispatch 以纳入事务过滤、状态更新、插件更新与回传消息的同步总耗时。
// 返回的函数在 view.destroy 时不需要还原：旧视图不会再被调用。
export function traceDispatch(view) {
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
