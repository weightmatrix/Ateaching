import {ChangeSet, EditorSelection, EditorState, StateEffect, Transaction} from "@codemirror/state"
import {ensureSyntaxTree, syntaxTree} from "@codemirror/language"
import {prepareOrdinaryReuse} from "./ordinary-incremental.js"
import {parseKPTag, visualLineEnd} from "./kp-tags.js"
import {perf} from "./perf-diagnostics.js"

function numbered(text) {
  text = text.replace(/\r$/, "")

  if (text.startsWith("#")) return null
  const match = /^( *)(.*?)(\d+)\. (.*)$/.exec(text)
  if (!match || !Number.isSafeInteger(Number(match[3]))) return null
  return {indent: match[1], key: match[1] + match[2], number: Number(match[3]), offset: match[1].length + match[2].length, digits: match[3]}
}

function changeHierarchy(text, shift, classroom, minHeadingLevel = 1) {
  const heading = /^(#{1,6}) /.exec(text)?.[0]
  if (heading) {
    const level = heading.length - 1
    return {
      old: heading.length,
      prefix: shift ? "#".repeat(Math.max(minHeadingLevel, level - 1)) + " " : level === 6 ? "- " : "#".repeat(level + 1) + " "
    }
  }
  const quote = /^( *)>[ \t]?/.exec(text)
  if (quote) {
    return {old: quote[0].length, prefix: shift ? "        - " : "> "}
  }
  const bullet = (classroom ? /^( *)[-+*] / : /^( *)- /).exec(text)
  if (bullet) {
    const indent = bullet[1].length
    if (shift) {
      return {
        old: indent + 2,
        prefix: !indent ? "###### " : " ".repeat(Math.max(0, Math.min(6, indent - 2))) + "- "
      }
    }
    return {
      old: indent + 2,
      prefix: indent >= 8 ? "> " : " ".repeat(indent + 2) + "- "
    }
  }
  const item = numbered(text)
  if (item) {
    if (shift && !item.indent.length) {
      return {old: item.offset + item.digits.length + 2, prefix: "###### ", promotedFrom: item}
    }
    if (!shift && item.indent.length >= 8) {
      return {old: item.offset + item.digits.length + 2, prefix: "> ", promotedFrom: item}
    }
    const nextIndent = shift ? Math.max(0, Math.min(6, item.indent.length - 2)) : item.indent.length + 2
    return {old: item.indent.length, prefix: " ".repeat(nextIndent), item}
  }
  const indent = /^ */.exec(text)[0]
  return {old: indent.length, prefix: shift ? "###### " : " ".repeat(Math.min(8, indent.length)) + "- "}
}

// Classroom hierarchy commands encode one body level per two spaces.
export function classroomListPrefix(text) {
  const match = /^([ \t]*)([-+*]|\d{1,9}[.)])(?:[ \t]+|$)/.exec(text)
  if (!match) return null
  let columns = 0
  for (const char of match[1]) columns += char === "\t" ? 4 - columns % 4 : 1
  return {depth: Math.min(5, 1 + Math.floor(columns / 2)), mark: match[2],
    from: match[1].length, to: match[0].length}
}

export function hierarchyTab(shift, options = {}) {
  return view => {
    if (view.composing || view.state.readOnly) return false
    const {state} = view
    const {from, to, empty} = state.selection.main
    const first = state.doc.lineAt(from)
    const last = state.doc.lineAt(Math.max(from, to - 1))
    const isProtected = options.isProtectedH3Line
    if (isProtected) {
      if (empty && isProtected(first.number, state)) {
        if (shift) {
          const insert = "## \n"
          view.dispatch({
            changes: {from: first.from, to: first.from, insert},
            selection: {anchor: first.from + 3},
            userEvent: "input.hierarchy", scrollIntoView: true
          })
        } else {
          const insert = "\n#### "
          view.dispatch({
            changes: {from: first.to, to: first.to, insert},
            selection: {anchor: first.to + insert.length},
            userEvent: "input.hierarchy", scrollIntoView: true
          })
        }
        return true
      }
      if (!empty) {
        for (let row = first.number; row <= last.number; row++) {
          if (isProtected(row, state)) {
            options.onProtectedBatchBlocked?.()
            return true
          }
        }
      }
    }
    const changes = []
    let caret = from
    let numberedMove
    let numberedRemoved
    for (let row = first.number; row <= last.number; row++) {
      const line = state.doc.line(row)
      if (options.classroom && classroomLiteral(state, line.from)) continue
      const action = changeHierarchy(line.text.replace(/\r$/, ""), shift, options.classroom, options.minHeadingLevel ?? 1)
      if (line.text.slice(0, action.old) === action.prefix) continue
      changes.push({from: line.from, to: line.from + action.old, insert: action.prefix})
      if (empty) {
        caret = line.from + action.prefix.length + Math.max(0, from - line.from - action.old)
        if (action.item) numberedMove = {line, old: action.item, key: action.prefix + action.item.key.slice(action.old)}
        else if (action.promotedFrom) numberedRemoved = {line, old: action.promotedFrom}
      }
    }
    if (!changes.length) return true
    const hierarchy = state.changes(changes)
    const doc = hierarchy.apply(state.doc)
    const digits = []
    const renumber = (line, item, number) => {
      const insert = String(number)
      if (item.number !== number) digits.push({from: line.from + item.offset, to: line.from + item.offset + item.digits.length, insert})
    }
    const adjustSelection = empty ? {anchor: caret} : {anchor: first.from, head: hierarchy.mapPos(last.to + (last.number < state.doc.lines ? 1 : 0), 1)}
    if (numberedMove) {
      const {line, old, key} = numberedMove
      let next = 1
      for (let row = line.number - 1; row >= 1; row--) {
        const candidate = numbered(doc.line(row).text)
        if (candidate?.key === key) { next = candidate.number + 1; break }
      }
      const moved = doc.line(line.number)
      renumber(moved, numbered(moved.text), next++)
      let oldNext = old.number + 1
      let oldRun = true, newRun = true
      for (let row = line.number + 1; row <= doc.lines && (oldRun || newRun); row++) {
        const current = doc.line(row)
        const item = numbered(current.text)
        oldRun = oldRun && item?.key === old.key && item.number === oldNext
        newRun = newRun && item?.key === key
        if (oldRun) renumber(current, item, oldNext++ - 1)
        if (newRun) renumber(current, item, next++)
      }
    } else if (numberedRemoved) {
      const {line, old} = numberedRemoved
      let oldNext = old.number + 1
      for (let row = line.number + 1; row <= doc.lines; row++) {
        const current = doc.line(row)
        const item = numbered(current.text)
        if (item?.key !== old.key || item.number !== oldNext) break
        renumber(current, item, oldNext++ - 1)
      }
    } else if (!empty) {
      let key, next
      for (let row = 1; row <= doc.lines; row++) {
        const line = doc.line(row)
        const item = numbered(line.text)
        if (!item || item.key !== key) {
          key = item?.key
          next = item?.number
        }
        if (item) renumber(line, item, next++)
      }
    }
    const numberingChanges = digits.length ? ChangeSet.of(digits, doc.length) : null
    const map = pos => numberingChanges?.mapPos(pos, 1) ?? pos
    view.dispatch({
      changes: numberingChanges ? hierarchy.compose(numberingChanges) : hierarchy,
      selection: {anchor: map(adjustSelection.anchor), head: map(adjustSelection.head ?? adjustSelection.anchor)},
      userEvent: "input.hierarchy", scrollIntoView: true
    })
    return true
  }
}


// The source remains Markdown. Only the hierarchy commands may edit a line's
// protected prefix; ordinary typing can edit only the content after it.
function classroomLiteral(state, position, tree = syntaxTree(state)) {
  let node = tree.resolveInner(position, 1)
  for (; node; node = node.parent) {
    if (["FencedCode", "CodeBlock", "HTMLBlock", "DisplayFormula", "Table"].includes(node.name)) return true
  }
  return false
}

const blockMarkerPattern = /^([ \t]*)(?:#{1,6}(?:[ \t]+|$)|(?:[-+*]|\d{1,9}[.)])(?:[ \t]+|$)|(?:>[ \t]*)+)/

export function classroomMarker(state, line, includeQuotes = true, tree = syntaxTree(state)) {
  const marker = /^([ \t]*)(?:#{1,6}(?:[ \t]+|$)|(?:[-+*]|\d{1,9}[.)])(?:[ \t]+|$)|(?:>[ \t]*)+)/.exec(line.text)
  if (!marker || !includeQuotes && marker[0].trimStart().startsWith(">")) return null
  if (classroomLiteral(state, line.from + marker[1].length, tree)) return null
  let prefix = marker[0]
  if (line.text.includes("<!--")) {
    const kp = parseKPTag(line.text)
    if (kp && prefix.length > kp.from) prefix = line.text.slice(0, kp.from)
  }
  return prefix || null
}

export const classroomPlainMarker = "<!-- ateaching:plain -->"

const setextUnderlinePattern = /^[ \t]{0,3}(?:=+|-+)[ \t]*$/m
const imageOnlyLinePattern = /^(?:!\[[^\]]*\]\([^)]+\)(?:\{\s*width\s*=\s*\d+\s*\})?|<img\b[^<>]*>)$/i
const htmlCommentLinePattern = /^<!--[\s\S]*-->$/
const horizontalRulePattern = /^[ \t]{0,3}(?:(?:-[ \t]*){3,}|(?:\*[ \t]*){3,}|(?:_[ \t]*){3,})$/
const pendingClassroomOpenerPattern = /^[ \t]*(?:`{1,2}|~{1,2}|\$|\\|\\begin\{[a-z*]*\}?|!\[[^\]]*(?:\]\([^)]*)?|<img\b[^>]*|\|.*)$/i
export const pendingTableOpenerPattern = /^[ \t]*(?:[-+*]|--|\*\*|_{1,2}|#{1,6}|>+|\d{1,9}[.)]?|`{1,2}|~{1,2}|\$|\\|\\begin\{[a-z*]*\}?|!\[[^\]]*(?:\]\([^)]*)?|<img\b[^>]*|\|.*)$/i

function continuationBodyPrefix(state, lineNumber, tree) {
  for (let row = lineNumber - 1; row >= 1; row--) {
    const prev = state.doc.line(row)
    if (!prev.text.trim()) return "- "
    const prefix = classroomMarker(state, prev, true, tree)
    if (!prefix) continue
    const trimmed = prefix.trimStart()
    if (trimmed.startsWith("#")) return "- "
    if (trimmed.startsWith(">")) return "> "
    return /^[ \t]*/.exec(prefix)[0] + "- "
  }
  return "- "
}

export function plainParagraphNormalization(state, ranges, {
  allowPending = false,
  pendingPattern = pendingClassroomOpenerPattern,
  protectedOffsets = null
} = {}) {
  if (!ranges.length) return []
  const maxTo = ranges.reduce((max, range) => Math.max(max, Math.min(range.to, state.doc.length)), 0)
  let tree = null
  const getTree = () => tree ??= ensureSyntaxTree(state, maxTo, 30) ?? syntaxTree(state)
  const cursorLine = allowPending && state.selection.ranges.length === 1 && state.selection.main.empty
    ? state.doc.lineAt(state.selection.main.head).number : -1
  const seenLines = new Set()
  const changes = []
  for (const {from, to} of ranges) {
    const first = state.doc.lineAt(Math.max(0, Math.min(from, state.doc.length))).number
    const last = state.doc.lineAt(Math.max(0, Math.min(to, state.doc.length))).number
    for (let number = first; number <= last; number++) {
      if (seenLines.has(number)) continue
      seenLines.add(number)
      const line = state.doc.line(number)
      if (protectedOffsets?.has(line.from)) continue
      const trimmed = line.text.trim()
      if (!trimmed) continue
      if (imageOnlyLinePattern.test(trimmed) || htmlCommentLinePattern.test(trimmed) ||
          horizontalRulePattern.test(line.text)) continue
      // 带块级标记的行无论是真标记还是代码块/表格内文本都保持原样，
      // 因此无需为了判断字面区而把未解析的语法树补到当前行。
      if (blockMarkerPattern.test(line.text)) continue
      const resolvedTree = getTree()
      if (classroomLiteral(state, line.from, resolvedTree)) continue
      const resolved = resolvedTree.resolveInner(line.from + line.text.search(/\S/), 1)
      let isSetext = false
      for (let node = resolved; node; node = node.parent) {
        if (node.name === "SetextHeading1" || node.name === "SetextHeading2") { isSetext = true; break }
      }
      if (isSetext) continue
      if (allowPending && number === cursorLine && pendingPattern.test(line.text)) continue
      const leading = /^[ \t]*/.exec(line.text)[0]
      changes.push({from: line.from, to: line.from + leading.length, insert: continuationBodyPrefix(state, number, resolvedTree)})
    }
  }
  return changes.sort((a, b) => a.from - b.from)
}

function classroomNormalization(state, ranges) {
  if (!ranges.length) return []
  const hasCandidate = ranges.some(({from, to}) => {
    const start = state.doc.lineAt(from).from
    const end = state.doc.lineAt(to).to
    return setextUnderlinePattern.test(state.sliceDoc(start, end))
  })
  if (!hasCandidate) return []
  const end = ranges.at(-1).to
  const tree = ensureSyntaxTree(state, end, 60) ?? syntaxTree(state)
  const changes = new Map()
  for (const {from, to} of ranges) tree.iterate({
    from, to,
    enter(node) {
      if (node.node.parent?.name !== "Document") return
      const setext = /^SetextHeading([12])$/.exec(node.name)
      if (setext) {
        const underline = state.doc.lineAt(node.to).number
        const first = state.doc.lineAt(node.from).number
        const title = state.sliceDoc(node.from, state.doc.line(underline - 1).to)
          .split("\n").map(line => line.trim()).join(" ").replace(/(\s)(#+)$/, "$1\\$2")
        changes.set(node.from, {from: node.from, to: node.to,
          insert: "#".repeat(Number(setext[1])) + " " + title + "\n".repeat(underline - first)})
        return false
      }
    }
  })
  return [...changes.values()].sort((a, b) => a.from - b.from)
}

export function normalizeClassroomParagraphs(view, entireDocument = true, includePlain = false) {
  const {state} = view
  const line = state.doc.lineAt(state.selection.main.head)
  const ranges = entireDocument ? [{from: 0, to: state.doc.length}] : [{from: line.from, to: line.to}]
  const setext = classroomNormalization(state, ranges)
  const plain = includePlain ? plainParagraphNormalization(state, ranges, {allowPending: false}) : []
  const changes = [...setext, ...plain].sort((a, b) => a.from - b.from)
  if (changes.length) view.dispatch({
    changes, userEvent: "input.classroom.normalize",
    annotations: Transaction.addToHistory.of(false)
  })
}

export function normalizeTableParagraphs(view, protectedOffsets = null) {
  const {state} = view
  if (state.readOnly) return
  const line = state.doc.lineAt(state.selection.main.head)
  const changes = plainParagraphNormalization(state, [{from: line.from, to: line.to}], {
    allowPending: false,
    pendingPattern: pendingTableOpenerPattern,
    protectedOffsets
  })
  if (changes.length) view.dispatch({
    changes, userEvent: "input.classroom.normalize",
    annotations: Transaction.addToHistory.of(false)
  })
}

function touchedProtectedRow(state, range, isProtected) {
  if (range.empty) return 0
  const {doc} = state
  const first = doc.lineAt(range.from), last = doc.lineAt(range.to)
  if (first.number === last.number) {
    if (!isProtected(state, first.number)) return 0
    const prefix = classroomMarker(state, first)
    return range.from < first.from + (prefix?.length ?? 0) ? first.number : 0
  }
  for (let row = first.number; row <= last.number; row++) {
    if (range.to > doc.line(row).from && isProtected(state, row)) return row
  }
  return 0
}

function selectionTouchesProtectedHeading(state, range, isProtected) {
  return touchedProtectedRow(state, range, isProtected) > 0
}

export const protectClassroomHierarchy = (isProtected, notifyProtected) => EditorState.transactionFilter.of(tr => perf.measure("filterClassroom", () => {
  if (!tr.docChanged) {
    if (!tr.selection) return tr
    const state = tr.startState
    const ranges = tr.newSelection.ranges.map(range => {
      if (!range.empty) return range
      const line = state.doc.lineAt(range.head)
      const end = line.from + (classroomMarker(state, line)?.length ?? 0)
      return range.head < end ? EditorSelection.cursor(end) : range
    })
    if (ranges.every((range, index) => range === tr.newSelection.ranges[index])) return tr
    return [tr, {selection: EditorSelection.create(ranges, tr.newSelection.mainIndex), sequential: true}]
  }
  if (tr.annotation(Transaction.remote) || tr.isUserEvent("undo") ||
      tr.isUserEvent("redo") || tr.isUserEvent("input.hierarchy") ||
      tr.isUserEvent("input.kp") || tr.isUserEvent("input.protected.restore") ||
      tr.isUserEvent("input.package") || tr.isUserEvent("input.classroom.normalize") ||
      tr.isUserEvent("delete.classroom.line")) return tr

  perf.measure("filterReuse", () => prepareOrdinaryReuse(tr))
  const {startState} = tr
  const {doc, selection} = startState
  for (const range of selection.ranges) {
    const protectedRow = touchedProtectedRow(startState, range, isProtected)
    if (protectedRow > 0) {
      notifyProtected(protectedRow)
      return []
    }
  }
  const changed = []
  const markerRepairs = []
  let blocked = false
  tr.changes.iterChanges((from, to, start, end, inserted) => {
    const first = doc.lineAt(from), last = doc.lineAt(to)
    const prefix = classroomMarker(startState, first)
    const replacesSelection = from < to && selection.ranges.some(range =>
      !range.empty && from <= range.from && to >= range.to)
    const endsBeforeLine = to === last.from
    const removesCompleteRows = replacesSelection && !inserted.length &&
      first.number !== last.number && from <= first.from + (prefix?.length ?? 0) &&
      (endsBeforeLine || to === last.to)
    let restoredPrefix = ""
    if (replacesSelection) {
      const prefixEnd = first.from + (prefix?.length ?? 0)
      if (removesCompleteRows) {
        // The selection contains whole visible rows. Remove the first hidden
        // prefix and the extra separator left by deleting the selected text.
        const trailingBreak = !endsBeforeLine && to < doc.length ? 1 : 0
        const leadingBreak = !endsBeforeLine && to === doc.length && first.from > 0 ? 1 : 0
        const repairFrom = start - (from - first.from) - leadingBreak
        if (repairFrom < end + trailingBreak) markerRepairs.push({from: repairFrom, to: end + trailingBreak})
      } else {
        const removedPrefix = Math.min(to, prefixEnd) - from
        if (removedPrefix > 0) {
          restoredPrefix = doc.sliceString(from, from + removedPrefix)
          markerRepairs.push({from: start, insert: restoredPrefix})
        }
        if (first.number !== last.number) {
          const lastPrefix = classroomMarker(startState, last)
          const remainingPrefix = last.from + (lastPrefix?.length ?? 0) - to
          if (remainingPrefix > 0) {
            if (isProtected(startState, last.number)) {
              notifyProtected(last.number)
              blocked = true
              return
            }
            markerRepairs.push({from: end, to: end + remainingPrefix})
          }
        }
      }
    }
    for (let number = first.number; !replacesSelection && number <= last.number; number++) {
      const line = doc.line(number), prefix = classroomMarker(startState, line)
      if (!prefix) continue
      const singleLineContentDelete = first.number === last.number && !inserted.length &&
        from <= line.from + prefix.length && to > line.from + prefix.length && to <= line.to
      if (singleLineContentDelete) {
        const removedPrefix = line.from + prefix.length - from
        if (removedPrefix > 0) {
          restoredPrefix = doc.sliceString(from, from + removedPrefix)
          markerRepairs.push({from: start, insert: restoredPrefix})
        }
        continue
      }
      const wholeLine = from <= line.from && to > line.to
      const consumesLineBreak = from < line.from && to === line.from
      if (isProtected(startState, number) && (wholeLine || consumesLineBreak || (from < line.from + prefix.length && to >= line.from))) {
        notifyProtected(number)
        blocked = true
        return
      }
      if (!wholeLine && (consumesLineBreak || from < line.from + prefix.length && to >= line.from)) {
        blocked = true
        return
      }
    }
    // Run the final parse over the whole affected physical lines, including
    // paragraphs split or formed by a deletion.
    const newDoc = tr.newDoc
    const newFirst = newDoc.lineAt(start), newLast = newDoc.lineAt(end)
    const firstText = newFirst.text.slice(0, start - newFirst.from) + restoredPrefix +
      newFirst.text.slice(start - newFirst.from)
    if (!removesCompleteRows && prefix && !prefix.trimStart().startsWith("#") && firstText.startsWith(prefix)) {
      // A heading typed at the start of list content would be parsed inside
      // the list item and acquire heading layout without going through Tab.
      const headingAtBodyStart = /^#{1,6}[ \t]/
      if (!headingAtBodyStart.test(first.text.slice(prefix.length)) &&
          headingAtBodyStart.test(firstText.slice(prefix.length))) {
        blocked = true
        return
      }
    }
    if (!prefix || first.number !== last.number || newFirst.number !== newLast.number) {
      changed.push({from: newFirst.from, to: newLast.to})
    }
    if (!tr.isUserEvent("input.classroom.enter") && !tr.isUserEvent("input.image") && inserted.length &&
        (from === first.from || inserted.lines > 1)) {
      for (let n = 1; n <= inserted.lines; n++) {
        if (n === 1 && from !== first.from) continue
        const pos = start + inserted.line(n).from
        if (pos <= newDoc.length && pos === newDoc.lineAt(pos).from &&
            classroomMarker(tr.state, newDoc.lineAt(pos))) {
          blocked = true
          return
        }
      }
    }
  })
  if (blocked) return []
  const repair = markerRepairs.length ? tr.state.changes(markerRepairs) : null
  if (repair) {
    tr = startState.update({
      changes: tr.changes.compose(repair),
      selection: tr.newSelection.map(repair, 1),
      annotations: tr.annotations,
      effects: StateEffect.mapEffects(tr.effects, repair),
      scrollIntoView: tr.scrollIntoView,
      filter: false
    })
  }
  if (tr.isUserEvent("input.type.compose")) return tr
  if (!changed.length) return tr
  if (repair) prepareOrdinaryReuse(tr)
  const mappedRanges = repair ? changed.map(({from, to}) => ({
    from: repair.mapPos(from, -1), to: repair.mapPos(to, 1)
  })) : changed
  const allowPending = tr.isUserEvent("input.type") && !tr.isUserEvent("input.paste") && !tr.isUserEvent("input.drop")
  const pendingDoc = tr.newDoc
  const cursorLine = allowPending && tr.newSelection.ranges.length === 1 && tr.newSelection.main.empty
    ? pendingDoc.lineAt(tr.newSelection.main.head).number : -1
  let hasSetext = false, hasPlain = false
  const checkedLines = new Set()
  for (const {from, to} of mappedRanges) {
    const first = pendingDoc.lineAt(Math.max(0, Math.min(from, pendingDoc.length))).number
    const last = pendingDoc.lineAt(Math.max(0, Math.min(to, pendingDoc.length))).number
    for (let number = first; number <= last; number++) {
      if (checkedLines.has(number)) continue
      checkedLines.add(number)
      const line = pendingDoc.line(number)
      if (setextUnderlinePattern.test(line.text)) hasSetext = true
      const trimmed = line.text.trim()
      if (!trimmed || imageOnlyLinePattern.test(trimmed) || htmlCommentLinePattern.test(trimmed) ||
          horizontalRulePattern.test(line.text) || blockMarkerPattern.test(line.text)) continue
      if (allowPending && number === cursorLine && pendingClassroomOpenerPattern.test(line.text)) continue
      hasPlain = true
    }
  }
  let setextChanges = [], plainChanges = []
  if (hasSetext || hasPlain) {
    const normalizedState = tr.state
    if (hasSetext) setextChanges = perf.measure("setextNorm", () => classroomNormalization(normalizedState, mappedRanges))
    if (hasPlain) plainChanges = perf.measure("plainNorm", () => plainParagraphNormalization(normalizedState, mappedRanges, {allowPending}))
  }
  const changes = [...setextChanges, ...plainChanges].sort((a, b) => a.from - b.from)
  if (!changes.length) return tr
  const mapping = tr.state.changes(changes)
  return startState.update({
    changes: tr.changes.compose(mapping),
    selection: tr.newSelection.map(mapping, 1),
    annotations: tr.annotations,
    effects: StateEffect.mapEffects(tr.effects, mapping),
    scrollIntoView: tr.scrollIntoView,
    filter: false
  })
}))

export function classroomBackspace(view, isProtected, notifyProtected) {
  if (view.composing || view.state.readOnly) return false
  const {state} = view
  const {doc} = state
  const {main, ranges} = state.selection
  if (!main.empty || ranges.length !== 1) return false
  const line = doc.lineAt(main.head)
  const prefix = classroomMarker(state, line)
  if (!prefix || main.head > line.from + prefix.length) return false
  if (isProtected(state, line.number)) {
    notifyProtected(line.number)
    return true
  }

  // Join at the visible text boundary, leaving image tokens and their width suffixes intact.
  const contentStart = line.from + prefix.length
  if (line.number === 1 && (contentStart < line.to || doc.lines === 1)) return true
  const previous = line.number > 1 ? doc.line(line.number - 1) : null
  const next = !previous && doc.lines > 1 ? doc.line(2) : null
  if (previous) {
    if (!previous.text.trim()) {
      view.dispatch({
        changes: {from: previous.from, to: line.from},
        selection: EditorSelection.cursor(previous.from + prefix.length),
        userEvent: "delete.classroom.line", scrollIntoView: true
      })
      return true
    }
    if (!classroomMarker(state, previous)) {
      if (contentStart < line.to) return true
      view.dispatch({
        changes: {from: previous.to, to: line.to},
        selection: EditorSelection.cursor(visualLineEnd(previous)),
        userEvent: "delete.classroom.line", scrollIntoView: true
      })
      return true
    }
    const prevTag = parseKPTag(previous.text)
    if (prevTag) {
      const currTag = parseKPTag(line.text)
      const currBody = line.text.slice(prefix.length, currTag ? currTag.from : line.text.length)
      const joinPos = previous.from + prevTag.from
      view.dispatch({
        changes: {from: joinPos, to: line.to, insert: currBody + prevTag.raw},
        selection: EditorSelection.cursor(joinPos),
        userEvent: "delete.classroom.line", scrollIntoView: true
      })
      return true
    }
  }
  const from = previous?.to ?? line.from
  const to = next?.from ?? contentStart
  const anchor = previous ? visualLineEnd(previous) : (next ? (classroomMarker(state, next)?.length ?? 0) : 0)
  view.dispatch({
    changes: {from, to}, selection: EditorSelection.cursor(anchor),
    userEvent: "delete.classroom.line", scrollIntoView: true
  })
  return true
}

export function tableBackspace(view, isProtectedHeader = () => false) {
  if (view.composing || view.state.readOnly) return false
  const {state} = view
  const {doc} = state
  const {main, ranges} = state.selection
  if (!main.empty || ranges.length !== 1) return false
  const line = doc.lineAt(main.head)
  if (isProtectedHeader(state, line.number)) return true
  const prefix = classroomMarker(state, line)
  if (!prefix || main.head > line.from + prefix.length) return false
  const contentStart = line.from + prefix.length
  const previous = line.number > 1 ? doc.line(line.number - 1) : null
  const next = line.number < doc.lines ? doc.line(line.number + 1) : null
  const prevIsHeader = !previous || isProtectedHeader(state, previous.number)
  const nextIsHeader = !next || isProtectedHeader(state, next.number)

  if (contentStart === line.to) {
    if (!prevIsHeader && previous) {
      view.dispatch({
        changes: {from: previous.to, to: line.to},
        selection: EditorSelection.cursor(previous.to),
        userEvent: "delete.classroom.line", scrollIntoView: true
      })
      return true
    }
    if (!nextIsHeader && next) {
      const nextPrefix = classroomMarker(state, next)?.length ?? 0
      view.dispatch({
        changes: {from: line.from, to: next.from},
        selection: EditorSelection.cursor(line.from + nextPrefix),
        userEvent: "delete.classroom.line", scrollIntoView: true
      })
      return true
    }
    view.dispatch({
      changes: {from: line.from, to: contentStart},
      selection: EditorSelection.cursor(line.from),
      userEvent: "delete.classroom.line", scrollIntoView: true
    })
    return true
  }
  if (prevIsHeader || !previous) return true
  if (!previous.text.trim()) {
    view.dispatch({
      changes: {from: previous.from, to: line.from},
      selection: EditorSelection.cursor(previous.from + prefix.length),
      userEvent: "delete.classroom.line", scrollIntoView: true
    })
    return true
  }
  if (!classroomMarker(state, previous)) return true
  view.dispatch({
    changes: {from: previous.to, to: contentStart},
    selection: EditorSelection.cursor(previous.to),
    userEvent: "delete.classroom.line", scrollIntoView: true
  })
  return true
}

export function classroomLeft(view) {
  const {state} = view
  const {main, ranges} = state.selection
  if (view.composing || !main.empty || ranges.length !== 1) return false
  const line = state.doc.lineAt(main.head)
  const prefix = classroomMarker(state, line)
  if (!prefix || main.head !== line.from + prefix.length) return false
  for (let row = line.number - 1; row > 0; row--) {
    const previous = state.doc.line(row)
    if (previous.text.trim() === classroomPlainMarker) continue
    view.dispatch({selection: EditorSelection.cursor(visualLineEnd(previous)), userEvent: "select", scrollIntoView: true})
    return true
  }
  return true
}

export function classroomContinuationPrefix(state, line, isProtected) {
  const prefix = classroomMarker(state, line)
  return prefix && isProtected(state, line.number) ? "#### " : prefix
    ? prefix.replace(/^([ \t]*)(\d+)([.)])/, (_, indent, number, dot) => {
        const next = String(Math.min(999999999, Number(number) + 1)).padStart(number.length, "0")
        return indent + next + dot
      }).trimEnd() + " "
    : ""
}

export function classroomEnter(view, isProtectedH3 = () => false, isProtectedDeletion = isProtectedH3, onEmptyProtected = null) {
  if (view.composing || view.state.readOnly || view.state.selection.ranges.length !== 1) return false
  const {state} = view
  if (selectionTouchesProtectedHeading(state, state.selection.main, isProtectedDeletion)) return true
  const {from, to} = state.selection.main
  const first = state.doc.lineAt(from)
  const last = state.doc.lineAt(to)
  const tree = ensureSyntaxTree(state, last.to, 20) ?? syntaxTree(state)
  if (classroomLiteral(state, from, tree) && classroomLiteral(state, to, tree)) return false
  const prefix = classroomMarker(state, first, true, tree)
  if (first.number === last.number && isProtectedDeletion(state, first.number)) {
    const tag = parseKPTag(first.text)
    const bodyStart = prefix ? prefix.length : 0
    const bodyEnd = tag ? Math.max(bodyStart, tag.from) : first.text.length
    if (!first.text.slice(bodyStart, bodyEnd).trim()) {
      onEmptyProtected?.(first.number)
      return true
    }
  }
  const nextPrefix = prefix ? classroomContinuationPrefix(state, first, isProtectedH3) : "- "
  const changes = []
  const trimmedFirst = first.text.trim()
  let prefixAdded = 0
  let contentStart = prefix ? first.from + prefix.length : first.from
  if (!prefix && trimmedFirst && !imageOnlyLinePattern.test(trimmedFirst) &&
      !htmlCommentLinePattern.test(trimmedFirst) && !horizontalRulePattern.test(first.text)) {
    const leading = /^[ \t]*/.exec(first.text)[0]
    changes.push({from: first.from, to: first.from + leading.length, insert: "- "})
    prefixAdded = 2 - leading.length
    contentStart = first.from + leading.length
  }
  const start = Math.max(from, contentStart)
  const firstTag = parseKPTag(first.text)
  const insert = "\n" + nextPrefix
  if (firstTag && first.number === last.number) {
    const kpStart = first.from + firstTag.from
    if (start >= kpStart) {
      // Visual EOL: place newline after trailing KP tag so the tag stays on the original line.
      changes.push({from: first.to, to: first.to, insert})
      view.dispatch({
        changes,
        selection: EditorSelection.cursor(first.to + prefixAdded + insert.length),
        userEvent: "input.classroom.enter", scrollIntoView: true
      })
      return true
    }
    // Mid-line Enter on a tagged line: keep the KP tag on line 1, move only visible tail to line 2.
    const clampedTo = Math.min(Math.max(start, to), kpStart)
    const tail = first.text.slice(clampedTo - first.from, firstTag.from)
    const replacement = firstTag.raw + insert + tail
    changes.push({from: start, to: first.to, insert: replacement})
    view.dispatch({
      changes,
      selection: EditorSelection.cursor(start + prefixAdded + firstTag.raw.length + insert.length),
      userEvent: "input.classroom.enter", scrollIntoView: true
    })
    return true
  }
  changes.push({from: start, to: Math.max(start, to), insert})
  view.dispatch({
    changes,
    selection: EditorSelection.cursor(start + prefixAdded + insert.length),
    userEvent: "input.classroom.enter", scrollIntoView: true
  })
  return true
}

export function tableEnter(view, isProtectedHeader = () => false) {
  if (view.composing || view.state.readOnly || view.state.selection.ranges.length !== 1) return false
  const {state} = view
  const {from, to} = state.selection.main
  const first = state.doc.lineAt(from)
  const last = state.doc.lineAt(to)
  for (let row = first.number; row <= last.number; row++) {
    if (isProtectedHeader(state, row)) return true
  }
  const tree = ensureSyntaxTree(state, last.to, 20) ?? syntaxTree(state)
  if (classroomLiteral(state, from, tree) && classroomLiteral(state, to, tree)) return false
  const prefix = classroomMarker(state, first, true, tree)
  let nextPrefix = "- "
  if (prefix) {
    const trimmed = prefix.trimStart()
    if (trimmed.startsWith("#")) nextPrefix = "- "
    else if (trimmed.startsWith(">")) nextPrefix = "> "
    else nextPrefix = classroomContinuationPrefix(state, first, () => false) || "- "
  }
  const changes = []
  const trimmedFirst = first.text.trim()
  let prefixAdded = 0
  let contentStart = prefix ? first.from + prefix.length : first.from
  if (!prefix && trimmedFirst && !imageOnlyLinePattern.test(trimmedFirst) &&
      !htmlCommentLinePattern.test(trimmedFirst) && !horizontalRulePattern.test(first.text)) {
    const leading = /^[ \t]*/.exec(first.text)[0]
    changes.push({from: first.from, to: first.from + leading.length, insert: "- "})
    prefixAdded = 2 - leading.length
    contentStart = first.from + leading.length
  }
  const start = Math.max(from, contentStart)
  const firstTag = parseKPTag(first.text)
  const insert = "\n" + nextPrefix
  if (firstTag && first.number === last.number) {
    const kpStart = first.from + firstTag.from
    if (start >= kpStart) {
      // Visual EOL: place newline after trailing KP tag so the tag stays on the original line.
      changes.push({from: first.to, to: first.to, insert})
      view.dispatch({
        changes,
        selection: EditorSelection.cursor(first.to + prefixAdded + insert.length),
        userEvent: "input.classroom.enter", scrollIntoView: true
      })
      return true
    }
    // Mid-line Enter on a tagged line: keep the KP tag on line 1, move only visible tail to line 2.
    const clampedTo = Math.min(Math.max(start, to), kpStart)
    const tail = first.text.slice(clampedTo - first.from, firstTag.from)
    const replacement = firstTag.raw + insert + tail
    changes.push({from: start, to: first.to, insert: replacement})
    view.dispatch({
      changes,
      selection: EditorSelection.cursor(start + prefixAdded + firstTag.raw.length + insert.length),
      userEvent: "input.classroom.enter", scrollIntoView: true
    })
    return true
  }
  changes.push({from: start, to: Math.max(start, to), insert})
  view.dispatch({
    changes,
    selection: EditorSelection.cursor(start + prefixAdded + insert.length),
    userEvent: "input.classroom.enter", scrollIntoView: true
  })
  return true
}


export function usePlainBody(view, classroom, isProtected) {
  if (classroom) return true
  if (view.composing || view.state.readOnly) return false
  const {state} = view
  const line = state.doc.lineAt(state.selection.main.head)
  if (classroomLiteral(state, line.from) || isProtected?.(line.number)) return true
  const prefix = classroomMarker(state, line, false)
  if (!prefix) return true
  const change = {from: line.from, to: line.from + prefix.length}
  const position = Math.max(line.from, state.selection.main.head - prefix.length)
  view.dispatch({changes: change, selection: {anchor: position}, userEvent: "input.hierarchy"})
  return true
}

export function useComment(view, isProtected) {
  if (view.composing || view.state.readOnly) return false
  const {state} = view
  const selection = state.selection.main
  const line = state.doc.lineAt(selection.head)
  if (classroomLiteral(state, line.from) || isProtected(state, line.number) ||
      selectionTouchesProtectedHeading(state, selection, isProtected)) return true
  const prefix = classroomMarker(state, line) ?? ""
  if (prefix.trimStart().startsWith(">")) return true
  const insert = "> "
  const caret = line.from + insert.length + Math.max(0, selection.head - line.from - prefix.length)
  view.dispatch({
    changes: {from: line.from, to: line.from + prefix.length, insert},
    selection: {anchor: caret}, userEvent: "input.hierarchy"
  })
  return true
}

export function continueOrdinal(view, nextNumberedPrefix, classroom = true) {
  if (view.composing || view.state.readOnly) return false
  const {state} = view
  const line = state.doc.lineAt(state.selection.main.head)
  if (classroomLiteral(state, line.from)) return true
  function entry(row) {
    const prefix = classroomMarker(state, row, classroom) ?? ""
    const trimmed = prefix.trim()
    const level = trimmed.startsWith("#") ? trimmed.length
      : trimmed.startsWith(">") ? "comment" : trimmed ? "list:" + prefix.search(/\S/) : "body"
    return {prefix, level, content: row.text.slice(prefix.length)}
  }
  const current = entry(line)
  for (let n = line.number - 1; n > 0; n--) {
    const prior = state.doc.line(n)
    if (!prior.text.trim() || prior.text.trim() === classroomPlainMarker || classroomLiteral(state, prior.from)) continue
    const previous = entry(prior)
    if (previous.level !== current.level) continue
    const next = nextNumberedPrefix(previous.content.trimStart())
    const listNumber = /^(\s*)(\d{1,9})([.)])([ \t]*)$/.exec(previous.prefix)
    if (!next && listNumber && current.prefix && !current.prefix.trimStart().startsWith("#")) {
      const number = Number(listNumber[2]) + 1
      if (number <= 999999999) {
        const insert = listNumber[1] + number + listNumber[3] + " "
        view.dispatch({changes:{from:line.from,to:line.from+current.prefix.length,insert},
          selection:{anchor:line.from+insert.length},userEvent:"input.hierarchy"})
      }
      return true
    }
    if (!next) return true
    const insert = next.next
    const start = line.from + current.prefix.length
    const old = nextNumberedPrefix(current.content)?.length ?? 0
    view.dispatch({changes:{from:start,to:start+old,insert},
      selection:{anchor:start+insert.length},userEvent:"input.hierarchy"})
    return true
  }
  return true
}
