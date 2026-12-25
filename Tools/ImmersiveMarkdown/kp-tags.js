import {EditorSelection, EditorState, StateEffect, Transaction} from "@codemirror/state"
import {ensureSyntaxTree, syntaxTree} from "@codemirror/language"
import {perf} from "./perf-diagnostics.js"

export const kpTrailingPattern = /[ \t]*<!--\s*kp:([0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}):L([0-4])\s*-->[ \t]*$/
export const kpInlinePattern = /[ \t]*<!--\s*kp:([0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}):L([0-4])\s*-->/g
const ateachingH3Pattern = /^[ \t]*<!--[\t ]*ateaching-h3\b[^\r\n]*-->[ \t]*$/
const minimalBlockPrefixPattern = /^[ \t]*(?:#{1,6}[ \t]|(?:[-+*]|\d{1,9}[.)])[ \t]|(?:>[ \t]?)+)/
const bareBlockPrefixPattern = /^[ \t]*(?:#{1,6}|[-+*]|\d{1,9}[.)]|>+)$/

export function minimalBlockPrefixLength(lineText) {
  const m = minimalBlockPrefixPattern.exec(lineText)
  return m ? m[0].length : 0
}

export function generateKPUUID() {
  if (typeof crypto !== "undefined" && typeof crypto.randomUUID === "function") {
    return crypto.randomUUID().toUpperCase()
  }
  const bytes = new Uint8Array(16)
  if (typeof crypto !== "undefined" && typeof crypto.getRandomValues === "function") {
    crypto.getRandomValues(bytes)
  } else {
    for (let i = 0; i < 16; i++) bytes[i] = Math.floor(Math.random() * 256)
  }
  bytes[6] = (bytes[6] & 0x0f) | 0x40
  bytes[8] = (bytes[8] & 0x3f) | 0x80
  const hex = Array.from(bytes, b => b.toString(16).padStart(2, "0")).join("").toUpperCase()
  return `${hex.slice(0, 8)}-${hex.slice(8, 12)}-${hex.slice(12, 16)}-${hex.slice(16, 20)}-${hex.slice(20)}`
}

export function parseKPTag(lineText) {
  const match = kpTrailingPattern.exec(lineText)
  if (!match) return null
  const minPrefix = minimalBlockPrefixLength(lineText)
  const commentIndex = lineText.indexOf("<!--", match.index)
  // Keep at least the mandatory space of a leading block prefix (e.g. "##### ") outside the KP tag range.
  const from = Math.min(commentIndex >= 0 ? commentIndex : match.index, Math.max(match.index, minPrefix))
  return {
    uuid: match[1].toUpperCase(),
    level: Number(match[2]),
    from,
    to: lineText.length,
    raw: ` <!-- kp:${match[1].toUpperCase()}:L${match[2]} -->`
  }
}

export function stripKPTags(text) {
  if (!text || !text.includes("<!--")) return text
  return text.replace(kpInlinePattern, "").replace(/[ \t]+$/gm, "")
}

export function visualLineEnd(line) {
  const tag = parseKPTag(line.text)
  return tag ? line.from + tag.from : line.to
}

function isLiteralLine(state, line, tree) {
  let node = tree.resolveInner(line.from, 1)
  for (; node; node = node.parent) {
    if (["FencedCode", "CodeBlock", "HTMLBlock", "DisplayFormula", "Table"].includes(node.name)) return true
  }
  return false
}

export function resolveShortcutToken(event) {
  if (event.code === "Backspace" || event.key === "Backspace") return "backspace"
  if (event.code) {
    const digit = /^Digit([0-9])$/.exec(event.code)
    if (digit) return digit[1]
    const letter = /^Key([A-Z])$/.exec(event.code)
    if (letter) return letter[1].toLowerCase()
  }
  return (event.key || "").toLowerCase()
}

export function setKnowledgePointLevel(view, level, {selectionOverride = null, lineNumber = null, toggle = true} = {}) {
  if (!view || view.composing || view.state.readOnly) return false
  const {state} = view
  const {doc} = state
  const clear = level === null || level === undefined || level < 0
  if (!clear && (!Number.isInteger(level) || level < 0 || level > 4)) return false

  let firstRow, lastRow
  if (lineNumber != null) {
    firstRow = lastRow = Math.max(1, Math.min(lineNumber, doc.lines))
  } else {
    const sel = selectionOverride ?? state.selection.main
    firstRow = doc.lineAt(sel.from).number
    lastRow = doc.lineAt(sel.empty ? sel.from : Math.max(sel.from, sel.to - 1)).number
  }

  const endPos = doc.line(lastRow).to
  const tree = ensureSyntaxTree(state, endPos, 30) ?? syntaxTree(state)
  const targetLines = []
  for (let row = firstRow; row <= lastRow; row++) {
    const line = doc.line(row)
    const trimmed = line.text.trim()
    if (!trimmed || ateachingH3Pattern.test(trimmed)) continue
    if (isLiteralLine(state, line, tree)) continue
    targetLines.push(line)
  }
  if (!targetLines.length) return true

  // In toggle mode, if every target line already has the requested level, remove them; otherwise set all to `level`.
  const allSameLevel = !clear && toggle && targetLines.every(line => parseKPTag(line.text)?.level === level)
  const changes = []
  for (const line of targetLines) {
    const existing = parseKPTag(line.text)
    if (clear || allSameLevel) {
      if (existing) changes.push({from: line.from + existing.from, to: line.to, insert: ""})
      continue
    }
    if (existing) {
      if (existing.level !== level) {
        changes.push({
          from: line.from + existing.from,
          to: line.to,
          insert: ` <!-- kp:${existing.uuid}:L${level} -->`
        })
      }
    } else {
      const cleanEnd = line.text.replace(/[ \t]+$/, "").length
      changes.push({
        from: line.from + cleanEnd,
        to: line.to,
        insert: ` <!-- kp:${generateKPUUID()}:L${level} -->`
      })
    }
  }
  if (!changes.length) return true

  const changeSet = state.changes(changes)
  const nextDoc = changeSet.apply(doc)
  const mappedRanges = state.selection.ranges.map(range => {
    const clamp = pos => {
      const mapped = changeSet.mapPos(pos, -1)
      const ln = nextDoc.lineAt(Math.max(0, Math.min(mapped, nextDoc.length)))
      return Math.min(mapped, visualLineEnd(ln))
    }
    return range.empty ? EditorSelection.cursor(clamp(range.head))
      : EditorSelection.range(clamp(range.anchor), clamp(range.head))
  })
  view.dispatch({
    changes: changeSet,
    selection: EditorSelection.create(mappedRanges, state.selection.mainIndex),
    userEvent: "input.kp",
    scrollIntoView: false
  })
  return true
}

function collectExistingUUIDs(doc, excludedRanges) {
  const seen = new Set()
  const text = doc.toString()
  kpInlinePattern.lastIndex = 0
  let match
  while ((match = kpInlinePattern.exec(text)) !== null) {
    const start = match.index
    const end = start + match[0].length
    if (excludedRanges.some(r => start >= r.from && end <= r.to)) continue
    seen.add(match[1].toUpperCase())
  }
  return seen
}

export const protectKnowledgePoints = () => EditorState.transactionFilter.of(tr => perf.measure("filterKP", () => {
  if (!tr.docChanged) {
    if (!tr.selection) return tr
    const state = tr.startState
    const ranges = tr.newSelection.ranges.map(range => {
      if (range.empty) {
        const line = state.doc.lineAt(range.head)
        const limit = visualLineEnd(line)
        return range.head > limit ? EditorSelection.cursor(limit) : range
      }
      const fromLine = state.doc.lineAt(range.from)
      const toLine = state.doc.lineAt(range.to)
      if (fromLine.number === toLine.number) {
        const limit = visualLineEnd(fromLine)
        if (range.to > limit) {
          return EditorSelection.range(Math.min(range.anchor, limit), Math.min(range.head, limit))
        }
      }
      return range
    })
    if (ranges.every((range, idx) => range === tr.newSelection.ranges[idx])) return tr
    return [tr, {selection: EditorSelection.create(ranges, tr.newSelection.mainIndex), sequential: true}]
  }

  if (tr.annotation(Transaction.remote) || tr.isUserEvent("undo") || tr.isUserEvent("redo") ||
      tr.isUserEvent("input.kp") || tr.isUserEvent("input.classroom.normalize") ||
      tr.isUserEvent("delete.classroom.line") || tr.isUserEvent("input.classroom.enter") ||
      tr.isUserEvent("input.protected.restore") ||
      tr.isUserEvent("input.image") || tr.isUserEvent("input.package")) {
    return tr
  }

  const startDoc = tr.startState.doc
  let blocked = false
  let hasInsertedKP = false
  const excludedRanges = []
  const restoredTags = []

  tr.changes.iterChanges((fromA, toA, fromB, toB, inserted) => {
    if (blocked) return
    const insText = inserted.toString()
    if (insText.includes("<!--") && kpInlinePattern.test(insText)) hasInsertedKP = true
    kpInlinePattern.lastIndex = 0
    if (fromA < toA) excludedRanges.push({from: fromA, to: toA})

    const first = startDoc.lineAt(fromA)
    const last = startDoc.lineAt(toA)
    if (first.number === last.number) {
      const tag = parseKPTag(first.text)
      if (!tag) return
      const kpStart = first.from + tag.from
      if (!insText.length && fromA >= kpStart && toA <= first.to) {
        // Block forward-delete / delete directly inside trailing KP comment.
        blocked = true
        return
      }
      if (fromA < kpStart && toA > kpStart && toA <= first.to) {
        // Partial delete reaching into KP comment: restore the tag at the new line end.
        restoredTags.push({posB: toB, raw: tag.raw})
      }
    }
  })
  if (blocked) return []

  const repairs = []
  if (restoredTags.length) {
    for (const item of restoredTags) {
      const lineB = tr.newDoc.lineAt(item.posB)
      if (lineB.text.trim() && !parseKPTag(lineB.text)) {
        repairs.push({from: lineB.to, to: lineB.to, insert: item.raw})
      }
    }
  }

  // Deduplicate pasted KP UUIDs against existing document UUIDs.
  if (hasInsertedKP) {
    const existing = collectExistingUUIDs(startDoc, excludedRanges)
    tr.changes.iterChanges((_fromA, _toA, fromB, toB, inserted) => {
      const insText = inserted.toString()
      if (!insText.includes("<!--")) return
      kpInlinePattern.lastIndex = 0
      let m
      while ((m = kpInlinePattern.exec(insText)) !== null) {
        const uuid = m[1].toUpperCase()
        const level = m[2]
        if (existing.has(uuid)) {
          const fresh = generateKPUUID()
          existing.add(fresh)
          repairs.push({
            from: fromB + m.index,
            to: fromB + m.index + m[0].length,
            insert: ` <!-- kp:${fresh}:L${level} -->`
          })
        } else {
          existing.add(uuid)
        }
      }
    })
  }

  let currentTr = tr
  if (repairs.length) {
    repairs.sort((a, b) => a.from - b.from)
    const repairSet = currentTr.state.changes(repairs)
    currentTr = tr.startState.update({
      changes: currentTr.changes.compose(repairSet),
      selection: currentTr.newSelection.map(repairSet, -1),
      annotations: tr.annotations,
      effects: StateEffect.mapEffects(currentTr.effects, repairSet),
      scrollIntoView: tr.scrollIntoView,
      filter: false
    })
  }

  // Enforce single-line uniqueness & absolute-EOL placement on all touched lines.
  const lineFixes = []
  const seenLineNumbers = new Set()
  currentTr.changes.iterChangedRanges((_a, _b, fromB, toB) => {
    const first = currentTr.newDoc.lineAt(fromB).number
    const last = currentTr.newDoc.lineAt(toB).number
    for (let row = first; row <= last; row++) {
      if (seenLineNumbers.has(row)) continue
      seenLineNumbers.add(row)
      const line = currentTr.newDoc.line(row)
      if (!line.text.includes("<!--")) continue
      kpInlinePattern.lastIndex = 0
      const matches = [...line.text.matchAll(kpInlinePattern)]
      if (!matches.length) continue
      const onlyTrailing = matches.length === 1 && matches[0].index + matches[0][0].length === line.text.length
      if (onlyTrailing) continue
      const firstMatch = matches[0]
      const kept = ` <!-- kp:${firstMatch[1].toUpperCase()}:L${firstMatch[2]} -->`
      const minPrefix = minimalBlockPrefixLength(line.text)
      const head = line.text.slice(0, minPrefix)
      const tail = line.text.slice(minPrefix).replace(kpInlinePattern, "").replace(/[ \t]+$/, "")
      const cleaned = head ? head + tail : tail
      const padded = !head && bareBlockPrefixPattern.test(cleaned) ? cleaned + " " : cleaned
      const replacement = padded ? padded + kept : ""
      if (replacement !== line.text) {
        lineFixes.push({from: line.from, to: line.to, insert: replacement})
      }
    }
  })

  if (lineFixes.length) {
    lineFixes.sort((a, b) => a.from - b.from)
    const fixSet = currentTr.state.changes(lineFixes)
    const finalDoc = fixSet.apply(currentTr.newDoc)
    const clampedRanges = currentTr.newSelection.ranges.map(range => {
      const clamp = pos => {
        const mapped = fixSet.mapPos(pos, -1)
        const ln = finalDoc.lineAt(Math.max(0, Math.min(mapped, finalDoc.length)))
        return Math.min(mapped, visualLineEnd(ln))
      }
      return range.empty ? EditorSelection.cursor(clamp(range.head))
        : EditorSelection.range(clamp(range.anchor), clamp(range.head))
    })
    return tr.startState.update({
      changes: currentTr.changes.compose(fixSet),
      selection: EditorSelection.create(clampedRanges, currentTr.newSelection.mainIndex),
      annotations: tr.annotations,
      effects: StateEffect.mapEffects(currentTr.effects, fixSet),
      scrollIntoView: tr.scrollIntoView,
      filter: false
    })
  }

  return currentTr
}))
